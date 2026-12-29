// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Foundation

/// Read-only, mmap-backed dictionary compiled by `sushi-dict` from
/// mozc's `src/data/dictionary_oss/dictionary*.txt`.
///
/// Binary layout (all integers little-endian):
///   header (56 bytes)
///     0  magic "MZD4"
///     4  version u32 (= 4)
///     8  groupCount u32
///     12 entryCount u32
///     16 groupsOffset u32
///     20 entriesOffset u32
///     24 stringsOffset u32
///     28 stringsSize u32
///     32 matrixSize u32
///     36 matrixOffset u32
///     40 boundaryCount u32
///     44 boundaryOffset u32
///     48 segmenterSize u32
///     52 segmenterOffset u32
///   groups:  groupCount * 12 bytes
///     keyOffset u32, keyLen u16, entryCount u16, entryOffset u32
///   entries: entryCount * 12 bytes
///     surfaceOffset u32, surfaceLen u16, cost u16, lid u16, rid u16
///   strings: UTF-8 blob (readings and surfaces)
///   matrix:  matrixSize * matrixSize u16 connection costs (rid * size + lid)
struct DictEntry {
  let surface: String
  let cost: Int
  let lid: UInt16
  let rid: UInt16
}

final class Dictionary {
  /// Keeps the mapping behind `data` alive.
  private let mapping: NSData
  private let data: UnsafeRawBufferPointer
  private let groupCount: Int
  private let entriesOffset: Int
  private let stringsOffset: Int
  private let matrixSize: Int
  private let matrixOffset: Int
  private let matrixAvailable: Bool
  private let boundaryCount: Int
  private let boundaryOffset: Int
  private let segmenterSize: Int
  private let segmenterOffset: Int

  init?(url: URL) {
    guard let mapping = try? NSData(contentsOf: url, options: [.mappedIfSafe]) else {
      return nil
    }
    let data = UnsafeRawBufferPointer(start: mapping.bytes, count: mapping.length)
    guard data.count >= 56 else { return nil }
    guard data[0] == 0x4D, data[1] == 0x5A, data[2] == 0x44, data[3] == 0x34 else {
      return nil  // "MZD4"
    }
    self.mapping = mapping
    self.data = data
    func readU32(_ offset: Int) -> Int {
      Int(data[offset])
        | (Int(data[offset + 1]) << 8)
        | (Int(data[offset + 2]) << 16)
        | (Int(data[offset + 3]) << 24)
    }
    self.groupCount = readU32(8)
    self.entriesOffset = readU32(20)
    self.stringsOffset = readU32(24)
    let matrixSize = readU32(32)
    let matrixOffset = readU32(36)
    self.matrixSize = matrixSize
    self.matrixOffset = matrixOffset
    self.matrixAvailable =
      matrixSize > 0
      && matrixOffset >= 0
      && matrixOffset + matrixSize * matrixSize * 2 <= data.count
    let boundaryCount = readU32(40)
    let boundaryOffset = readU32(44)
    self.boundaryCount = boundaryCount
    self.boundaryOffset = boundaryOffset
    self.segmenterSize = readU32(48)
    self.segmenterOffset = readU32(52)
  }

  private func readU64(_ offset: Int) -> UInt64 {
    var value: UInt64 = 0
    for i in 0..<8 {
      value |= UInt64(data[offset + i]) << UInt64(i * 8)
    }
    return value
  }

  /// Connection cost from the previous word's right id to the next word's
  /// left id. Falls back to 0 when the matrix is unavailable.
  func transitionCost(rid: UInt16, lid: UInt16) -> Int {
    guard matrixAvailable,
      Int(rid) < matrixSize, Int(lid) < matrixSize
    else { return 0 }
    let offset = matrixOffset + (Int(rid) * matrixSize + Int(lid)) * 2
    return readU16(offset)
  }

  private func readU32(_ offset: Int) -> Int {
    Int(data[offset])
      | (Int(data[offset + 1]) << 8)
      | (Int(data[offset + 2]) << 16)
      | (Int(data[offset + 3]) << 24)
  }

  private func readU16(_ offset: Int) -> Int {
    Int(data[offset]) | (Int(data[offset + 1]) << 8)
  }

  private var groupsOffset: Int { 56 }

  /// Prefix penalty for a left ID.
  func prefixPenalty(lid: UInt16) -> Int {
    let index = Int(lid) * 2
    guard boundaryCount > 0, index + 1 < boundaryCount * 2,
      boundaryOffset + (index + 1) * 2 <= data.count
    else { return 0 }
    return readU16(boundaryOffset + index * 2)
  }

  /// Suffix penalty for a right ID.
  func suffixPenalty(rid: UInt16) -> Int {
    let index = Int(rid) * 2 + 1
    guard boundaryCount > 0, index < boundaryCount * 2,
      boundaryOffset + (index + 1) * 2 <= data.count
    else { return 0 }
    return readU16(boundaryOffset + index * 2)
  }

  enum PosFlag: Int {
    case functional = 0
    case unknown = 1
    case firstName = 2
    case lastName = 3
    case number = 4
    case kanjiNumber = 5
    case weakCompoundNounPrefix = 6
    case weakCompoundVerbPrefix = 7
    case weakCompoundFillerPrefix = 8
    case weakCompoundNounSuffix = 9
    case weakCompoundVerbSuffix = 10
    case acceptableParticleAtBeginOfSegment = 11
    case japanesePunctuations = 12
    case openBracket = 13
    case closeBracket = 14
    case generalSymbol = 15
    case zipcode = 16
    case isolatedWord = 17
    case suggestOnlyWord = 18
    case contentWordWithConjugation = 19
    case suffixWord = 20
    case counterSuffixWord = 21
    case uniqueNoun = 22
    case generalNoun = 23
    case pronoun = 24
    case contentNoun = 25
    case nounPrefix = 26
    case eosSymbol = 27
    case adverb = 28
    case adverbSegmentSuffix = 29
    case parallelMarker = 30
    case teSuffix = 31
    case verbSuffix = 32
    case kagyoTaConnectionVerb = 33
    case wagyoRenyoConnectionVerb = 34
  }

  private func posFlags(_ id: UInt16) -> UInt64 {
    let flagsBase = boundaryOffset + boundaryCount * 4
    let offset = flagsBase + Int(id) * 8
    guard boundaryCount > 0, Int(id) < boundaryCount,
      offset + 8 <= data.count
    else { return 0 }
    return readU64(offset)
  }

  func hasPosFlag(_ id: UInt16, _ flag: PosFlag) -> Bool {
    return (posFlags(id) & (UInt64(1) << UInt64(flag.rawValue))) != 0
  }

  /// POSMatcher::IsContentWordWithConjugation (particle omission bonus).
  func isContentWordWithConjugation(lid: UInt16) -> Bool {
    return hasPosFlag(lid, .contentWordWithConjugation)
  }

  /// POSMatcher::IsContentNoun || IsPronoun (particle omission bonus).
  func isContentNounOrPronoun(rid: UInt16) -> Bool {
    return hasPosFlag(rid, .contentNoun) || hasPosFlag(rid, .pronoun)
  }

  /// Segmenter::IsBoundary(rid, lid)
  func isBoundary(rid: UInt16, lid: UInt16) -> Bool {
    guard segmenterSize > 0, Int(rid) < segmenterSize, Int(lid) < segmenterSize else {
      return true
    }
    if rid == 0 || lid == 0 { return true }
    let index = Int(rid) * segmenterSize + Int(lid)
    let byteOffset = segmenterOffset + (index >> 3)
    guard byteOffset < data.count else { return true }
    return (data[byteOffset] & UInt8(1 << UInt8(index & 7))) != 0
  }

  private func compareKey(groupIndex: Int, key: [UInt8]) -> Int {
    let base = groupsOffset + groupIndex * 12
    let keyOffset = stringsOffset + readU32(base)
    let keyLen = readU16(base + 4)
    let shared = min(keyLen, key.count)
    for i in 0..<shared {
      let lhs = data[keyOffset + i]
      let rhs = key[i]
      if lhs != rhs {
        return lhs < rhs ? -1 : 1
      }
    }
    if keyLen == key.count { return 0 }
    return keyLen < key.count ? -1 : 1
  }

  /// `key` must be UTF-8 bytes of a hiragana reading.
  func lookup(key: [UInt8]) -> [DictEntry] {
    guard !key.isEmpty, groupCount > 0 else { return [] }
    var low = 0
    var high = groupCount - 1
    while low <= high {
      let mid = (low + high) >> 1
      let cmp = compareKey(groupIndex: mid, key: key)
      if cmp == 0 {
        return entries(at: mid)
      } else if cmp < 0 {
        low = mid + 1
      } else {
        high = mid - 1
      }
    }
    return []
  }

  /// Like `lookup`, without the surfaces. `isPrefix` tells whether any reading
  /// starts with `key`.
  func costs(
    key: [UInt8]
  ) -> (entries: [(cost: Int, lid: UInt16, rid: UInt16)], isPrefix: Bool) {
    var low = 0
    var high = groupCount
    while low < high {
      let mid = (low + high) >> 1
      if compareKey(groupIndex: mid, key: key) < 0 { low = mid + 1 } else { high = mid }
    }
    guard low < groupCount, keyBytes(low).starts(with: key) else { return ([], false) }
    guard compareKey(groupIndex: low, key: key) == 0 else { return ([], true) }
    let base = groupsOffset + low * 12
    let first = readU32(base + 8)
    let entries = (first..<(first + readU16(base + 6))).map { entry in
      let offset = entriesOffset + entry * 12
      return (
        cost: Int(readU16(offset + 6)), lid: UInt16(readU16(offset + 8)),
        rid: UInt16(readU16(offset + 10))
      )
    }
    return (entries, true)
  }

  /// The `limit` cheapest entries whose reading starts with `prefix`.
  ///
  /// `score` receives the entry's cost and POS ids and the number of characters
  /// in its reading; entries for which it returns nil are skipped.
  func predict(
    prefix: [UInt8], limit: Int,
    score: (_ cost: Int, _ lid: UInt16, _ rid: UInt16, _ keyLength: Int) -> Int?
  ) -> [(reading: String, surface: String, score: Int)] {
    guard !prefix.isEmpty else { return [] }
    var low = 0
    var high = groupCount
    while low < high {
      let mid = (low + high) >> 1
      if compareKey(groupIndex: mid, key: prefix) < 0 { low = mid + 1 } else { high = mid }
    }

    var found: [(score: Int, group: Int, entry: Int)] = []
    for group in low..<groupCount {
      let key = keyBytes(group)
      guard key.starts(with: prefix) else { break }
      let keyLength = key.reduce(0) { $0 + ($1 & 0xC0 == 0x80 ? 0 : 1) }
      let base = groupsOffset + group * 12
      let first = readU32(base + 8)
      for entry in first..<(first + readU16(base + 6)) {
        let offset = entriesOffset + entry * 12
        if let value = score(
          readU16(offset + 6), UInt16(readU16(offset + 8)), UInt16(readU16(offset + 10)),
          keyLength)
        {
          found.append((value, group, entry))
        }
      }
    }
    found.sort { ($0.score, $0.entry) < ($1.score, $1.entry) }
    return found.prefix(limit).map {
      (
        String(decoding: keyBytes($0.group), as: UTF8.self),
        surface(atEntry: entriesOffset + $0.entry * 12), $0.score
      )
    }
  }

  private func keyBytes(_ groupIndex: Int) -> Slice<UnsafeRawBufferPointer> {
    let base = groupsOffset + groupIndex * 12
    let start = stringsOffset + readU32(base)
    return data[start..<(start + readU16(base + 4))]
  }

  private func surface(atEntry offset: Int) -> String {
    let start = stringsOffset + readU32(offset)
    return String(decoding: data[start..<(start + readU16(offset + 4))], as: UTF8.self)
  }

  private func entries(at groupIndex: Int) -> [DictEntry] {
    let base = groupsOffset + groupIndex * 12
    let entryCount = readU16(base + 6)
    let entryOffset = readU32(base + 8)
    var result: [DictEntry] = []
    result.reserveCapacity(entryCount)
    for i in 0..<entryCount {
      let entryBase = entriesOffset + (entryOffset + i) * 12
      let surfaceOffset = stringsOffset + readU32(entryBase)
      let surfaceLen = readU16(entryBase + 4)
      guard surfaceLen > 0, surfaceOffset + surfaceLen <= data.count else { continue }
      let surface = String(
        decoding: data[surfaceOffset..<(surfaceOffset + surfaceLen)], as: UTF8.self)
      result.append(
        DictEntry(
          surface: surface,
          cost: readU16(entryBase + 6),
          lid: UInt16(readU16(entryBase + 8)),
          rid: UInt16(readU16(entryBase + 10))
        ))
    }
    return result
  }
}
