// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Foundation

/// Kanji by reading, and variants of kanji.
/// Ports of Mozc's single_kanji_rewriter.cc and ivs_variants_rewriter.cc.
struct KanjiTable {
  struct Variant {
    let surface: String
    let note: String
  }

  private var kanji: [String: String] = [:]
  private var notes: [String: String] = [:]
  private var variants: [LearnedWord: Variant] = [:]

  /// - Parameters:
  ///   - url: single_kanji.tsv: reading, kanji without separators.
  ///   - ruleURL: variant_rule.txt: a line with the kind of variant, followed by
  ///     lines with a variant and the original.
  ///   - variantsURL: ivs_variants.tsv: reading, word, variant, description.
  init(url: URL, ruleURL: URL, variantsURL: URL) {
    for columns in Self.lines(url) where columns.count >= 2 {
      kanji[columns[0]] = columns[1]
    }
    var kind = ""
    for columns in Self.lines(ruleURL) {
      if columns.count >= 2 {
        notes[columns[0]] = "\(columns[1])の\(kind)"
      } else {
        kind = columns[0]
      }
    }
    for columns in Self.lines(variantsURL) where columns.count >= 3 {
      let detail = columns.count > 3 ? columns[3] : ""
      variants[LearnedWord(reading: columns[0], surface: columns[1])] = Variant(
        surface: columns[2], note: detail.isEmpty ? "異体字" : "異体字 \(detail)")
    }
  }

  private static func lines(_ url: URL) -> [[String]] {
    let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    return text.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("#") }
      .map { $0.split(separator: "\t").map(String.init) }.filter { !$0.isEmpty }
  }

  /// All kanji with the given reading.
  func lookup(_ reading: String) -> [String] {
    return kanji[reading]?.map { String($0) } ?? []
  }

  /// For example "高の異体字" for "髙".
  func note(for text: String) -> String? {
    return notes[text]
  }

  /// The same word with a glyph that needs a variation selector.
  func variant(of word: LearnedWord) -> Variant? {
    return variants[word]
  }
}

/// Port of Mozc's english_variants_rewriter.cc.
enum EnglishVariants {
  /// Other ways to capitalize `word`; empty when it is not one English word.
  static func of(_ word: String) -> [String] {
    guard !word.contains(" "), ScriptType.isEnglishTransliteration(word) else { return [] }
    let lower = word.lowercased()
    let upper = word.uppercased()
    if lower == upper { return [] }
    let capitalized = lower.prefix(1).uppercased() + lower.dropFirst()
    // Something like "iMac" is spelled that way on purpose.
    if ![lower, upper, capitalized].contains(word) { return [lower] }
    var result: [String] = []
    for variant in [lower, capitalized, upper] where variant != word && !result.contains(variant) {
      result.append(variant)
    }
    return result
  }
}
