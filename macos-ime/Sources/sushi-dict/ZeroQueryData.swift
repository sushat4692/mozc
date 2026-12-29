// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Foundation

/// Compiles Mozc's zero-query data (rules, emoji, emoticons, symbols and
/// number suffixes) into two small TSV files, equivalent to Mozc's
/// prediction/gen_zero_query_data.py and gen_zero_query_number_data.py.
enum ZeroQueryDataBuilder {
  private static let zeroQueryTypes = ["default"]

  static func generate(dataDir: URL, outputDir: URL) {
    let rules = readRuleFile(dataDir.appendingPathComponent("zero_query/zero_query.def"))
    let emoji = readEmojiFile(dataDir.appendingPathComponent("emoji/emoji_data.tsv"))
    let emoticons = readEmoticonFile(dataDir.appendingPathComponent("emoticon/categorized.tsv"))
    let symbols = readSymbolFile(dataDir.appendingPathComponent("symbol/symbol.tsv"))
    let merged = merge(rules: rules, emoji: emoji, emoticons: emoticons, symbols: symbols)
    writeRows(merged, to: outputDir.appendingPathComponent("zero_query.tsv"))

    let numbers = readNumberFile(
      dataDir.appendingPathComponent("zero_query/zero_query_number.def"))
    writeRows(numbers, to: outputDir.appendingPathComponent("zero_query_number.tsv"))
    fputs(
      "zero query: \(merged.count) keys, \(numbers.count) number keys\n", stderr)
  }

  private static func readRows(_ url: URL) -> [String] {
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    return text.split(whereSeparator: \.isNewline).map { String($0) }
  }

  /// key<TAB>value1,value2,... (comments and empty lines ignored)
  private static func readRuleFile(_ url: URL) -> [(String, [String])] {
    var result: [(String, [String])] = []
    for line in readRows(url) where !line.isEmpty && !line.hasPrefix("#") {
      let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
      guard cols.count >= 2 else { continue }
      result.append((cols[0], cols[1].split(separator: ",", omittingEmptySubsequences: false).map(String.init)))
    }
    return result
  }

  private static func readNumberFile(_ url: URL) -> [(String, [String])] {
    return readRuleFile(url)
  }

  private static func normalize(_ text: String) -> String {
    return text.precomposedStringWithCompatibilityMapping
      .replacingOccurrences(of: "~", with: "〜")
  }

  private static func splitSpaces(_ text: String) -> [String] {
    return text.split(whereSeparator: { $0 == " " || $0 == "\u{3000}" })
      .map(String.init).filter { !$0.isEmpty }
  }

  private static func removeTrailingNumber(_ text: String) -> String {
    guard let range = text.range(of: "^([^0-9]+)[0-9]+$", options: .regularExpression) else {
      return text
    }
    let matched = String(text[range])
    return matched.replacingOccurrences(
      of: "^([^0-9]+)[0-9]+$", with: "$1", options: .regularExpression)
  }

  private static func readingsFromDescription(_ description: String) -> [String] {
    guard !description.isEmpty else { return [] }
    let normalized = normalize(description)
    let pattern = "(?:\\(|\\)|/|・)+"
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
    let ns = normalized as NSString
    let parts = regex.matches(in: normalized, range: NSRange(location: 0, length: ns.length))
    var result: [String] = []
    var start = 0
    for match in parts {
      let part = ns.substring(with: NSRange(location: start, length: match.range.location - start))
      result.append(removeTrailingNumber(part))
      start = match.range.location + match.range.length
    }
    result.append(removeTrailingNumber(ns.substring(from: start)))
    return result
  }

  private static func readEmojiFile(_ url: URL) -> [String: [String]] {
    var result: [String: [String]] = [:]
    for line in readRows(url) where !line.isEmpty && !line.hasPrefix("#") {
      let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
      guard cols.count >= 7 else { continue }
      let codepoints = cols[0]
      let emoji = cols[1]
      guard !codepoints.isEmpty, !emoji.isEmpty else { continue }
      var readings = splitSpaces(normalize(cols[2]))
      readings += readingsFromDescription(cols[4])
      for description in splitSpaces(normalize(cols[5])) {
        readings += readingsFromDescription(description)
      }
      for reading in Set(readings) where !reading.isEmpty {
        result[reading, default: []].append(emoji)
      }
    }
    for key in result.keys {
      result[key]?.sort()
    }
    return result
  }

  private static func readEmoticonFile(_ url: URL) -> [String: [String]] {
    var result: [String: [String]] = [:]
    for line in readRows(url) where !line.isEmpty && !line.hasPrefix("#") {
      let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
      guard cols.count >= 3 else { continue }
      let emoticon = cols[0]
      let readings = cols[2].trimmingCharacters(in: .whitespacesAndNewlines)
      guard !emoticon.isEmpty else { continue }
      for reading in splitSpaces(readings) where !reading.isEmpty {
        result[reading, default: []].append(emoticon)
      }
    }
    return result
  }

  private static func readSymbolFile(_ url: URL) -> [String: [String]] {
    var result: [String: [String]] = [:]
    var isFirstLine = true
    for line in readRows(url) where !line.isEmpty && !line.hasPrefix("#") {
      if isFirstLine {
        isFirstLine = false
        continue  // header line
      }
      let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
      guard cols.count >= 3 else { continue }
      let symbol = cols[1]
      guard symbol.unicodeScalars.count == 1,
        let value = symbol.unicodeScalars.first?.value,
        value >= 0x2600 && value <= 0x2767
      else { continue }
      for reading in splitSpaces(cols[2].trimmingCharacters(in: .whitespacesAndNewlines))
      where !reading.isEmpty {
        result[reading, default: []].append(symbol)
      }
      if cols.count >= 4 && !cols[3].isEmpty {
        result[cols[3], default: []].append(symbol)
      }
      if cols.count >= 5 && !cols[4].isEmpty {
        result[cols[4], default: []].append(symbol)
      }
    }
    return result
  }

  private static func isAsciiOnly(_ text: String) -> Bool {
    return text.unicodeScalars.allSatisfy { $0.value < 128 }
  }

  private static func merge(
    rules: [(String, [String])], emoji: [String: [String]],
    emoticons: [String: [String]], symbols: [String: [String]]
  ) -> [(String, [String])] {
    var merged: [String: [String]] = [:]
    var order: [String] = []
    func append(_ key: String, _ values: [String]) {
      guard !values.isEmpty else { return }
      if merged[key] == nil { order.append(key) }
      merged[key, default: []].append(contentsOf: values)
    }
    for (key, values) in rules {
      append(key, values.filter { !$0.isEmpty })
    }
    for key in emoji.keys.sorted() {
      guard !isAsciiOnly(key), let values = emoji[key], values.count <= 3 else { continue }
      append(key, values)
    }
    for key in emoticons.keys.sorted() {
      guard !isAsciiOnly(key), let values = emoticons[key] else { continue }
      append(key, Array(values.prefix(3)))
    }
    for key in symbols.keys.sorted() {
      guard !isAsciiOnly(key), let values = symbols[key], values.count <= 3 else { continue }
      append(key, values)
    }
    return order.map { ($0, merged[$0]!) }
  }

  private static func writeRows(_ rows: [(String, [String])], to url: URL) {
    var output = "# key\tvalue\n"
    for (key, values) in rows {
      for value in values {
        output += "\(key)\t\(value)\n"
      }
    }
    do {
      try output.write(to: url, atomically: true, encoding: .utf8)
    } catch {
      fputs("failed to write \(url.path): \(error)\n", stderr)
    }
  }
}
