// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Foundation

/// A line of the user dictionary.
struct WordEntry: Identifiable {
  var id = UUID()
  var reading = ""
  var surface = ""
  var partOfSpeech = ""
  var comment = ""

  func hasSameContent(as other: WordEntry) -> Bool {
    return reading == other.reading && surface == other.surface
      && partOfSpeech == other.partOfSpeech && comment == other.comment
  }
}

enum WordListError: LocalizedError {
  case unreadable(String)
  case duplicate

  var errorDescription: String? {
    switch self {
    case .unreadable(let reason):
      return "ユーザー辞書を読み込めないため、変更を保存しませんでした。\n\(reason)"
    case .duplicate:
      return "同じ読みと単語が、すでに登録されています。"
    }
  }
}

/// Edits user_dictionary.tsv, which the input method and text editors also
/// write. Every change therefore starts from the current file, and lines that
/// are not words (comments, blank lines) are kept.
struct WordList {
  private enum Line {
    case word(WordEntry)
    case other(String)
  }

  /// Symbolic links are resolved so that saving does not replace them.
  let fileURL: URL
  private var text = ""
  private var lines: [Line] = []

  var entries: [WordEntry] {
    return lines.compactMap { if case .word(let entry) = $0 { return entry } else { return nil } }
  }

  init(fileURL: URL) {
    self.fileURL = fileURL.resolvingSymlinksInPath()
  }

  /// Entries keep their ids when the file has not changed.
  mutating func reload() throws {
    var current = ""
    if FileManager.default.fileExists(atPath: fileURL.path) {
      do {
        current = try String(contentsOf: fileURL, encoding: .utf8)
      } catch {
        throw WordListError.unreadable(error.localizedDescription)
      }
    }
    if current != text { parse(current) }
  }

  mutating func add(_ entry: WordEntry) throws {
    try reload()
    try checkDuplicate(entry, in: lines)
    try save(lines + [.word(entry)])
  }

  /// Those of `entries` that are not in the list yet, without repetitions.
  func newEntries(in entries: [WordEntry]) -> [WordEntry] {
    func key(_ entry: WordEntry) -> [String] {
      return [WordImport.normalizeReading(entry.reading), entry.surface, entry.partOfSpeech]
    }
    var seen = Set(self.entries.map(key))
    return entries.filter { seen.insert(key($0)).inserted }
  }

  /// Adds the words that are not registered yet.
  mutating func add(contentsOf entries: [WordEntry]) throws {
    try reload()
    try save(lines + newEntries(in: entries).map { .word($0) })
  }

  /// Replaces `old`. If it has been removed elsewhere, `new` is added.
  mutating func replace(_ old: WordEntry, with new: WordEntry) throws {
    try reload()
    var changed = lines
    let index = changed.firstIndex { Self.matches($0, old) }
    if let index = index { changed.remove(at: index) }
    try checkDuplicate(new, in: changed)
    changed.insert(.word(new), at: index ?? changed.count)
    try save(changed)
  }

  mutating func remove(_ entries: [WordEntry]) throws {
    try reload()
    var changed = lines
    for entry in entries {
      if let index = changed.firstIndex(where: { Self.matches($0, entry) }) {
        changed.remove(at: index)
      }
    }
    try save(changed)
  }

  private static func matches(_ line: Line, _ entry: WordEntry) -> Bool {
    if case .word(let word) = line { return word.hasSameContent(as: entry) }
    return false
  }

  private func checkDuplicate(_ entry: WordEntry, in lines: [Line]) throws {
    let isDuplicate = lines.contains {
      guard case .word(let word) = $0 else { return false }
      return word.reading == entry.reading && word.surface == entry.surface
        && word.partOfSpeech == entry.partOfSpeech
    }
    if isDuplicate { throw WordListError.duplicate }
  }

  private mutating func parse(_ newText: String) {
    text = newText
    var parts = newText.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
      .map(String.init)
    if parts.last == "" { parts.removeLast() }
    lines = parts.map { line in
      let columns = line.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false)
        .map(String.init)
      guard !line.hasPrefix("#"), columns.count >= 2, !columns[0].isEmpty, !columns[1].isEmpty
      else { return .other(line) }
      return .word(
        WordEntry(
          reading: columns[0], surface: columns[1],
          partOfSpeech: columns.count > 2 ? columns[2] : "",
          comment: columns.count > 3 ? columns[3] : ""))
    }
  }

  private mutating func save(_ newLines: [Line]) throws {
    let newText = newLines.map { line -> String in
      switch line {
      case .other(let text): return text + "\n"
      case .word(let entry):
        var columns = [entry.reading, entry.surface, entry.partOfSpeech, entry.comment]
        while columns.count > 2 && columns.last == "" { columns.removeLast() }
        return columns.joined(separator: "\t") + "\n"
      }
    }.joined()
    try FileManager.default.createDirectory(
      at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try newText.write(to: fileURL, atomically: true, encoding: .utf8)
    text = newText
    lines = newLines
  }
}

/// Names of the parts of speech and the ending of their dictionary form.
struct PartOfSpeechList {
  /// Handled by the input method itself.
  static let suggestionOnly = "サジェストのみ"
  static let suppression = "抑制単語"

  private(set) var names: [String] = []
  private var endings: [String: (surface: String, reading: String)] = [:]

  /// Reads user_pos.tsv. The first line of each name is the dictionary form.
  init(url: URL?) {
    let text = url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    for line in text.split(separator: "\n") {
      let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
      guard columns.count == 5, endings[columns[0]] == nil else { continue }
      endings[columns[0]] = (columns[1], columns[2])
      if columns[0] != Self.suggestionOnly && columns[0] != Self.suppression {
        names.append(columns[0])
      }
    }
  }

  func isConjugated(_ name: String) -> Bool {
    return endings[name].map { !$0.reading.isEmpty } ?? false
  }

  /// What is wrong with `entry`, if anything. It can be saved regardless.
  func warning(for entry: WordEntry) -> String? {
    let hasKanji = entry.reading.range(of: "\\p{Han}", options: .regularExpression) != nil
    if hasKanji { return "読みに漢字が入っています。ひらがなで入力してください。" }
    if let ending = endings[entry.partOfSpeech], !entry.reading.isEmpty, !entry.surface.isEmpty,
      !entry.reading.hasSuffix(ending.reading) || !entry.surface.hasSuffix(ending.surface)
    {
      let rule =
        ending.reading == ending.surface
        ? "読みも単語も「\(ending.reading)」" : "読みは「\(ending.reading)」、単語は「\(ending.surface)」"
      return "「\(entry.partOfSpeech)」は、\(rule)で終わる形で登録してください。"
    }
    return nil
  }
}

extension WordEntry {
  /// Without characters that have a meaning in the file.
  var normalized: WordEntry {
    func clean(_ text: String) -> String {
      return text.components(separatedBy: CharacterSet(charactersIn: "\t").union(.newlines))
        .joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
    return WordEntry(
      id: id, reading: clean(reading), surface: clean(surface), partOfSpeech: partOfSpeech,
      comment: clean(comment))
  }

  /// A reading that starts with "#" would turn the line into a comment.
  var canBeSaved: Bool {
    let entry = normalized
    return !entry.reading.isEmpty && !entry.surface.isEmpty && !entry.reading.hasPrefix("#")
  }
}
