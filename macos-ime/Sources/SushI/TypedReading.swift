// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Foundation

/// The kana typed so far with an editing cursor. Each chunk remembers the keys
/// that produced it, which F9 and F10 need to restore the original alphabet.
///
/// All positions are Unicode scalar offsets.
struct TypedReading {
  private var chunks: [(kana: String, keys: String)] = []
  private(set) var cursor = 0

  var kana: String { chunks.map(\.kana).joined() }
  var isEmpty: Bool { chunks.isEmpty }
  var count: Int { chunks.reduce(0) { $0 + $1.kana.unicodeScalars.count } }
  var isCursorAtEnd: Bool { cursor == count }

  /// The kana on each side of the cursor.
  var split: (before: String, after: String) {
    let scalars = kana.unicodeScalars
    let index = scalars.index(scalars.startIndex, offsetBy: cursor)
    return (String(scalars[..<index]), String(scalars[index...]))
  }

  mutating func removeAll() {
    chunks = []
    cursor = 0
  }

  mutating func moveCursor(by delta: Int) {
    cursor = min(max(cursor + delta, 0), count)
  }

  mutating func moveCursorToStart() { cursor = 0 }
  mutating func moveCursorToEnd() { cursor = count }

  mutating func insert(kana: String, keys: String, romaji: RomajiConverter) {
    guard !kana.isEmpty else { return }
    chunks.insert((kana, keys), at: splitChunk(at: cursor, romaji: romaji))
    cursor += kana.unicodeScalars.count
  }

  mutating func deleteBackward(romaji: RomajiConverter) {
    guard cursor > 0 else { return }
    cursor -= 1
    deleteForward(romaji: romaji)
  }

  mutating func deleteForward(romaji: RomajiConverter) {
    guard cursor < count else { return }
    let start = splitChunk(at: cursor, romaji: romaji)
    let end = splitChunk(at: cursor + 1, romaji: romaji)
    chunks.removeSubrange(start..<end)
  }

  /// The keys typed for `range`. When it cuts through a chunk such as
  /// "んな" (nna), the usual spelling is used.
  func keys(in range: Range<Int>, romaji: RomajiConverter) -> String {
    var copy = self
    let start = copy.splitChunk(at: range.lowerBound, romaji: romaji)
    let end = copy.splitChunk(at: range.upperBound, romaji: romaji)
    return copy.chunks[start..<end].map(\.keys).joined()
  }

  /// Makes `position` a chunk boundary and returns the index of the chunk that
  /// starts there. The keys of a divided chunk are looked up.
  private mutating func splitChunk(at position: Int, romaji: RomajiConverter) -> Int {
    var start = 0
    for (index, chunk) in chunks.enumerated() {
      if start == position { return index }
      let scalars = chunk.kana.unicodeScalars
      let end = start + scalars.count
      if position < end {
        let middle = scalars.index(scalars.startIndex, offsetBy: position - start)
        let parts = [String(scalars[..<middle]), String(scalars[middle...])]
        chunks.replaceSubrange(
          index...index, with: parts.map { (kana: $0, keys: romaji.keys(for: $0)) })
        return index + 1
      }
      start = end
    }
    return chunks.count
  }
}
