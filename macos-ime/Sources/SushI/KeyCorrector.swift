// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Foundation

/// Swift port of Mozc's converter/key_corrector.cc.
///
/// Corrects common romaji/kana typing mistakes (んあ -> んな, にゃ -> んや,
/// m+voiced kana -> ん+kana, っっ -> っ, きゅX -> きゅう, etc.) and records the
/// byte alignment between the original and corrected keys.
final class KeyCorrector {
  let originalKey: String
  let correctedKey: String
  private let originalBytes: [UInt8]
  private let correctedBytes: [UInt8]
  private let alignment: [Int]      // original byte pos -> corrected byte pos
  private let revAlignment: [Int]   // corrected byte pos -> original byte pos
  private let available: Bool

  private static let invalidPos = -1

  init?(key: String, historySizeBytes: Int = 0) {
    let bytes = Array(key.utf8)
    if bytes.isEmpty || bytes.count >= 128 { return nil }
    self.originalKey = key
    self.originalBytes = bytes

    var corrected: [UInt8] = []
    var alignment: [Int] = []
    var revAlignment: [Int] = []
    var prefixPos = 0
    var keyPos = 0

    while prefixPos < bytes.count {
      let orgLen = corrected.count
      let mblen: Int
      if prefixPos < historySizeBytes {
        let (cp, len) = Self.decodeUtf8(bytes, prefixPos)
        Self.appendUtf8(cp, to: &corrected)
        mblen = len
      } else if let (consumed, output) = Self.rewriteDoubleNN(
        keyPos: keyPos, bytes: bytes, pos: prefixPos)
        ?? Self.rewriteNN(keyPos: keyPos, bytes: bytes, pos: prefixPos)
        ?? Self.rewriteYu(bytes: bytes, pos: prefixPos)
        ?? Self.rewriteNI(bytes: bytes, pos: prefixPos)
        ?? Self.rewriteSmallTSU(bytes: bytes, pos: prefixPos)
        ?? Self.rewriteM(keyPos: keyPos, bytes: bytes, pos: prefixPos)
      {
        corrected.append(contentsOf: output)
        mblen = consumed
      } else {
        let (cp, len) = Self.decodeUtf8(bytes, prefixPos)
        Self.appendUtf8(cp, to: &corrected)
        mblen = len
      }

      let correctedMblen = corrected.count - orgLen
      if mblen <= 0 {
        return nil
      }
      if mblen == correctedMblen {
        for i in 0..<mblen {
          alignment.append(orgLen + i)
          revAlignment.append(prefixPos + i)
        }
      } else {
        alignment.append(orgLen)
        for _ in 1..<mblen {
          alignment.append(Self.invalidPos)
        }
        revAlignment.append(prefixPos)
        for _ in 1..<correctedMblen {
          revAlignment.append(Self.invalidPos)
        }
      }
      prefixPos += mblen
      keyPos += 1
    }

    if alignment.count != bytes.count || revAlignment.count != corrected.count {
      return nil
    }
    self.correctedBytes = corrected
    self.correctedKey = String(decoding: corrected, as: UTF8.self)
    self.alignment = alignment
    self.revAlignment = revAlignment
    self.available = true
  }

  var isAvailable: Bool { available }

  func correctedPrefix(originalKeyBytePos: Int) -> String? {
    guard available, originalKeyBytePos >= 0 else { return nil }
    let correctedPos = positionInCorrected(originalKeyBytePos)
    guard correctedPos >= 0, correctedPos < correctedBytes.count else { return nil }
    let correctedSub = Array(correctedBytes[correctedPos...])
    let originalSub = Array(originalBytes[originalKeyBytePos...])
    if correctedSub == originalSub { return nil }
    return String(decoding: correctedSub, as: UTF8.self)
  }

  func originalOffset(originalKeyBytePos: Int, newKeyOffsetBytes: Int) -> Int? {
    guard available, originalKeyBytePos >= 0 else { return nil }
    let correctedPos = positionInCorrected(originalKeyBytePos)
    guard correctedPos >= 0 else { return nil }
    if revAlignment.count == correctedPos + newKeyOffsetBytes {
      let origPos = positionInOriginal(correctedPos)
      guard origPos >= 0 else { return nil }
      return originalBytes.count - origPos
    }
    let originalKeyPos2 = positionInOriginal(correctedPos + newKeyOffsetBytes)
    guard originalKeyPos2 >= 0, originalKeyPos2 >= originalKeyBytePos else { return nil }
    return originalKeyPos2 - originalKeyBytePos
  }

  private func positionInCorrected(_ originalPos: Int) -> Int {
    guard originalPos >= 0, originalPos < alignment.count else { return Self.invalidPos }
    return alignment[originalPos]
  }

  private func positionInOriginal(_ correctedPos: Int) -> Int {
    guard correctedPos >= 0, correctedPos < revAlignment.count else { return Self.invalidPos }
    return revAlignment[correctedPos]
  }

  static func correctedCostPenalty(_ key: String) -> Int {
    if key.contains("んん") || key.contains("っっ") {
      return 0
    }
    return 3000
  }

  // MARK: - Rewrite rules

  private static func decodeUtf8(_ bytes: [UInt8], _ pos: Int) -> (UInt32, Int) {
    guard pos < bytes.count else { return (0, 0) }
    let b0 = UInt32(bytes[pos])
    if b0 < 0x80 { return (b0, 1) }
    if b0 & 0xE0 == 0xC0, pos + 1 < bytes.count {
      let v = ((b0 & 0x1F) << 6) | (UInt32(bytes[pos + 1]) & 0x3F)
      return (v, 2)
    }
    if b0 & 0xF0 == 0xE0, pos + 2 < bytes.count {
      let v = ((b0 & 0x0F) << 12)
        | ((UInt32(bytes[pos + 1]) & 0x3F) << 6)
        | (UInt32(bytes[pos + 2]) & 0x3F)
      return (v, 3)
    }
    if b0 & 0xF8 == 0xF0, pos + 3 < bytes.count {
      let v = ((b0 & 0x07) << 18)
        | ((UInt32(bytes[pos + 1]) & 0x3F) << 12)
        | ((UInt32(bytes[pos + 2]) & 0x3F) << 6)
        | (UInt32(bytes[pos + 3]) & 0x3F)
      return (v, 4)
    }
    return (b0, 1)
  }

  private static func appendUtf8(_ cp: UInt32, to output: inout [UInt8]) {
    guard let scalar = Unicode.Scalar(cp) else { return }
    output.append(contentsOf: String(scalar).utf8)
  }

  private static func isHiragana(_ cp: UInt32) -> Bool {
    return cp >= 0x3041 && cp <= 0x309F
  }

  private static func rewriteNN(
    keyPos: Int, bytes: [UInt8], pos: Int
  ) -> (Int, [UInt8])? {
    if keyPos == 0 { return nil }
    let (cp, len) = decodeUtf8(bytes, pos)
    guard cp == 0x3093 else { return nil }
    let (next, nextLen) = decodeUtf8(bytes, pos + len)
    let outputCp: UInt32
    switch next {
    case 0x3042: outputCp = 0x306A  // あ -> な
    case 0x3044: outputCp = 0x306B  // い -> に
    case 0x3046: outputCp = 0x306C  // う -> ぬ
    case 0x3048: outputCp = 0x306D  // え -> ね
    case 0x304A: outputCp = 0x306E  // お -> の
    default: return nil
    }
    var out: [UInt8] = []
    appendUtf8(cp, to: &out)
    appendUtf8(outputCp, to: &out)
    return (len + nextLen, out)
  }

  private static func rewriteDoubleNN(
    keyPos: Int, bytes: [UInt8], pos: Int
  ) -> (Int, [UInt8])? {
    let (first, firstLen) = decodeUtf8(bytes, pos)
    guard first != 0x3093, isHiragana(first) else { return nil }
    let (second, secondLen) = decodeUtf8(bytes, pos + firstLen)
    guard second == 0x3093 else { return nil }
    let (third, thirdLen) = decodeUtf8(bytes, pos + firstLen + secondLen)
    guard third == 0x3093 else { return nil }
    let after = pos + firstLen + secondLen + thirdLen
    guard after < bytes.count else { return nil }
    let (next, _) = decodeUtf8(bytes, after)
    if next == 0x3093 { return nil }
    var out: [UInt8] = []
    appendUtf8(first, to: &out)
    if next == 0x3042 || next == 0x3044 || next == 0x3046 || next == 0x3048
      || next == 0x304A
    {
      // drop one ん and leave ん[vowel] for RewriteNN
      return (firstLen + secondLen, out)
    } else {
      appendUtf8(0x3093, to: &out)
      return (firstLen + secondLen + thirdLen, out)
    }
  }

  private static func rewriteNI(bytes: [UInt8], pos: Int) -> (Int, [UInt8])? {
    let (cp, len) = decodeUtf8(bytes, pos)
    guard cp == 0x306B else { return nil }
    let (next, nextLen) = decodeUtf8(bytes, pos + len)
    let outputCp: UInt32
    switch next {
    case 0x3083: outputCp = 0x3084
    case 0x3085: outputCp = 0x3086
    case 0x3087: outputCp = 0x3088
    default: return nil
    }
    var out: [UInt8] = []
    appendUtf8(0x3093, to: &out)
    appendUtf8(outputCp, to: &out)
    return (len + nextLen, out)
  }

  private static func rewriteM(
    keyPos: Int, bytes: [UInt8], pos: Int
  ) -> (Int, [UInt8])? {
    if keyPos == 0 { return nil }
    let (cp, len) = decodeUtf8(bytes, pos)
    guard cp == 0x006D || cp == 0xFF4D else { return nil }  // m / ｍ
    let (next, nextLen) = decodeUtf8(bytes, pos + len)
    // はひふへほ are 0x306F,72,75,78,7B (multiple of 3); other rows are voiced/semi
    guard next >= 0x306F && next <= 0x307D && next % 3 != 0 else { return nil }
    var out: [UInt8] = []
    appendUtf8(0x3093, to: &out)
    appendUtf8(next, to: &out)
    return (len + nextLen, out)
  }

  private static func rewriteSmallTSU(bytes: [UInt8], pos: Int) -> (Int, [UInt8])? {
    let (first, firstLen) = decodeUtf8(bytes, pos)
    guard first != 0x3063, isHiragana(first) else { return nil }
    let (second, secondLen) = decodeUtf8(bytes, pos + firstLen)
    guard second == 0x3063 else { return nil }
    let (third, thirdLen) = decodeUtf8(bytes, pos + firstLen + secondLen)
    guard third == 0x3063 else { return nil }
    let (last, lastLen) = decodeUtf8(bytes, pos + firstLen + secondLen + thirdLen)
    guard last != 0x3063, isHiragana(last) else { return nil }
    var out: [UInt8] = []
    appendUtf8(first, to: &out)
    appendUtf8(0x3063, to: &out)
    appendUtf8(last, to: &out)
    return (firstLen + secondLen + thirdLen + lastLen, out)
  }

  private static func rewriteYu(bytes: [UInt8], pos: Int) -> (Int, [UInt8])? {
    let (first, firstLen) = decodeUtf8(bytes, pos)
    guard first == 0x304D || first == 0x3057 || first == 0x3061
      || first == 0x306B || first == 0x3072 || first == 0x308A
    else { return nil }
    let (second, secondLen) = decodeUtf8(bytes, pos + firstLen)
    guard second == 0x3085 else { return nil }
    let (third, thirdLen) = decodeUtf8(bytes, pos + firstLen + secondLen)
    guard thirdLen > 0, third != 0x3046 else { return nil }
    var out: [UInt8] = []
    appendUtf8(first, to: &out)
    appendUtf8(second, to: &out)
    appendUtf8(0x3046, to: &out)
    return (firstLen + secondLen, out)
  }
}
