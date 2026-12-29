// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Foundation

/// Symbols by reading, such as "…" for "・・・" or "→" for "やじるし".
/// Port of Mozc's rewriter/symbol_rewriter.cc and
/// gen_symbol_rewriter_dictionary_main.cc.
struct SymbolTable {
  private struct Symbol {
    let value: String
    let description: String
    let note: String?
    let rank: Int
  }

  private static let insertPosition = 3
  private static let promotionSize = 15
  /// Always listed last.
  private static let rareKinds = ["ヒエログリフ", "濁点付き仮名", "鼻濁音", "アイヌ語カナ"]
  /// Mozc hides these unless the client says it can render them.
  private static let hiddenKind = "変体仮名"

  private var symbols: [String: [Symbol]] = [:]

  /// - Parameters:
  ///   - url: symbol.tsv: part of speech, symbol, readings, description, ...
  ///   - orderURL: ordering_rule.txt: characters in the preferred order.
  init(url: URL, orderURL: URL) {
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
    var ranks: [String: Int] = [:]
    let order = (try? String(contentsOf: orderURL, encoding: .utf8)) ?? ""
    for line in order.split(whereSeparator: \.isNewline).map(String.init)
    where (line == "#" || !line.hasPrefix("#")) && ranks[line] == nil {
      ranks[line] = ranks.count
    }
    var seen: Set<String> = []
    for line in text.split(whereSeparator: \.isNewline).dropFirst() {
      let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
      guard columns.count >= 3, !columns[1].isEmpty, !columns[2].isEmpty,
        seen.insert(columns[1]).inserted
      else { continue }
      let description = columns.count > 3 ? columns[3] : ""
      if description.contains(Self.hiddenKind) { continue }
      let first = String(columns[1].unicodeScalars.first!)
      let detail = columns.count > 4 && !columns[4].isEmpty ? "(\(columns[4]))" : ""
      let symbol = Symbol(
        value: columns[1], description: description,
        note: description.isEmpty ? nil : description + detail,
        rank: ranks[first] ?? ranks.count + Self.legacyCode(first))
      let readings = columns[2].split(separator: " ").map { Self.normalize(String($0)) }
      for reading in Set(readings) { symbols[reading, default: []].append(symbol) }
    }
    symbols = symbols.mapValues { list in
      list.enumerated().sorted {
        ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset)
      }.map(\.element)
    }
  }

  /// Mozc orders the remaining characters with a JIS table that is not in the
  /// repository. Shift_JIS codes have the same order; others come last.
  private static func legacyCode(_ character: String) -> Int {
    guard let data = character.data(using: .shiftJIS) else { return 0x10000 }
    return data.reduce(0) { $0 << 8 | Int($1) }
  }

  private static func normalize(_ reading: String) -> String {
    return Kana.toHalfwidthASCII(reading).lowercased()
  }

  func contains(_ reading: String) -> Bool {
    return symbols[Self.normalize(reading)] != nil
  }

  /// Adds symbols to the candidates of a bunsetsu: common ones after the first
  /// few words, the rest at the end.
  func insert<Candidate>(
    into candidates: inout [Candidate], reading: String, text: (Candidate) -> String,
    make: (_ symbol: String, _ note: String?) -> Candidate
  ) {
    guard let found = symbols[Self.normalize(reading)] else { return }
    var position = min(Self.insertPosition, candidates.count)
    while position < candidates.count {
      let value = text(candidates[position])
      let type = ScriptType.of(value)
      guard
        type == .hiragana || type == .katakana
          || (type == .kanji && value.unicodeScalars.count == 1)
      else { break }
      position += 1
    }
    var promoted = 0
    while promoted < found.count {
      let symbol = found[promoted]
      if Self.rareKinds.contains(where: symbol.description.contains) { break }
      promoted += 1
      if promoted < Self.promotionSize || found.count - promoted < 5 { continue }
      // Keep symbols of the same kind together.
      if promoted < found.count && !symbol.description.isEmpty
        && symbol.description == found[promoted].description
      {
        continue
      }
      break
    }
    candidates.insert(contentsOf: found[..<promoted].map { make($0.value, $0.note) }, at: position)
    candidates += found[promoted...].map { make($0.value, $0.note) }
  }
}
