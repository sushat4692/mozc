// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Foundation

/// Words read from a dictionary file exported by Mozc or Google Japanese Input:
/// reading, word, part of speech and comment, separated by tabs.
///
/// Follows client/user_dictionary/user_dictionary_importer.cc.
struct WordImport {
  enum ImportError: LocalizedError {
    case unknownEncoding
    case noWords

    var errorDescription: String? {
      switch self {
      case .unknownEncoding: return "文字コードを判別できないため、読み込めませんでした。"
      case .noWords:
        return "登録できる単語が見つかりませんでした。Mozc の「エクスポート」で保存したファイルを選んでください。"
      }
    }
  }

  private static let maxFieldBytes = 300  // user_dictionary_util.cc

  private(set) var entries: [WordEntry] = []
  /// 1-based numbers of lines that are neither words nor comments.
  private(set) var skippedLines: [Int] = []

  init(contentsOf url: URL, partsOfSpeech: PartOfSpeechList) throws {
    try self.init(data: Data(contentsOf: url), partsOfSpeech: partsOfSpeech)
  }

  init(data: Data, partsOfSpeech: PartOfSpeechList) throws {
    guard let text = Self.decode(data) else { throw ImportError.unknownEncoding }
    let known = Set(
      partsOfSpeech.names + ["", PartOfSpeechList.suggestionOnly, PartOfSpeechList.suppression])
    let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    for (index, line) in lines.enumerated() {
      if line.hasPrefix("#") || line.allSatisfy(\.isWhitespace) { continue }
      if let entry = Self.parse(line, known: known) {
        entries.append(entry)
      } else {
        skippedLines.append(index + 1)
      }
    }
    if entries.isEmpty { throw ImportError.noWords }
  }

  private static func parse(_ line: Substring, known: Set<String>) -> WordEntry? {
    let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
    guard columns.count >= 2 else { return nil }
    // Mozc may add a locale, as in "名詞:en".
    let name = columns.count > 2 ? foldWidth(columns[2]) : ""
    let entry = WordEntry(
      reading: normalizeReading(columns[0]), surface: columns[1],
      partOfSpeech: name.split(separator: ":").first.map(String.init) ?? "",
      comment: columns.count > 3 ? columns[3] : ""
    ).normalized
    guard entry.canBeSaved, known.contains(entry.partOfSpeech),
      [entry.reading, entry.surface, entry.comment].allSatisfy({
        $0.utf8.count <= maxFieldBytes
      })
    else { return nil }
    return entry
  }

  private static func decode(_ data: Data) -> String? {
    if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
      return String(data: data, encoding: .utf16)
    }
    if let text = String(data: data, encoding: .utf8) {
      return text.hasPrefix("\u{FEFF}") ? String(text.unicodeScalars.dropFirst()) : text
    }
    let shiftJIS = CFStringConvertEncodingToNSStringEncoding(
      CFStringEncoding(CFStringEncodings.dosJapanese.rawValue))
    return String(data: data, encoding: String.Encoding(rawValue: shiftJIS))
  }

  /// Full-width ASCII to half width and half-width katakana to full width.
  private static func foldWidth(_ text: String) -> String {
    var result = ""
    var run = String.UnicodeScalarView()
    for scalar in text.unicodeScalars {
      if (0xFF01...0xFF9F).contains(scalar.value) {
        run.append(scalar)
        continue
      }
      result += String(run).precomposedStringWithCompatibilityMapping
      run.removeAll()
      result.unicodeScalars.append(scalar)
    }
    result += String(run).precomposedStringWithCompatibilityMapping
    return result.precomposedStringWithCanonicalMapping
  }

  static func normalizeReading(_ text: String) -> String {
    var result = String.UnicodeScalarView()
    for scalar in foldWidth(text).unicodeScalars {
      let isKatakana = (0x30A1...0x30F6).contains(scalar.value)
      result.append(isKatakana ? Unicode.Scalar(scalar.value - 0x60)! : scalar)
    }
    return String(result)
  }
}
