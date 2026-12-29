// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Foundation

/// A form of a user dictionary word that can appear in a sentence.
struct UserToken {
  let surface: String
  let posID: UInt16
  let cost: Int
}

/// Parts of speech for user words, compiled by `sushi-dict` from Mozc's
/// user_pos.def and cforms.def. Names are the ones Mozc shows and exports.
struct UserPartsOfSpeech {
  private struct Form {
    let surfaceSuffix: String
    let readingSuffix: String
    let posID: UInt16
    let cost: Int
  }
  private var forms: [String: [Form]] = [:]

  /// Lines are: name, surface suffix, reading suffix, POS id, cost. The first
  /// form of each name is the dictionary form.
  init(url: URL) {
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
    for line in text.split(separator: "\n") {
      let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
      guard columns.count == 5, let posID = UInt16(columns[3]), let cost = Int(columns[4])
      else { continue }
      forms[columns[0], default: []].append(
        Form(surfaceSuffix: columns[1], readingSuffix: columns[2], posID: posID, cost: cost))
    }
  }

  /// Every conjugated form, or nil when the part of speech is unknown.
  func inflect(
    reading: String, surface: String, name: String
  ) -> [(reading: String, token: UserToken)]? {
    guard let forms = forms[name], let base = forms.first else { return nil }
    var readingStem = reading
    var surfaceStem = surface
    if reading.hasSuffix(base.readingSuffix) && surface.hasSuffix(base.surfaceSuffix) {
      readingStem.removeLast(base.readingSuffix.count)
      surfaceStem.removeLast(base.surfaceSuffix.count)
    }
    return forms.map {
      (
        readingStem + $0.readingSuffix,
        UserToken(surface: surfaceStem + $0.surfaceSuffix, posID: $0.posID, cost: $0.cost)
      )
    }
  }
}

/// Simple TSV-based user dictionary.
///
/// File: ~/Library/Application Support/SushI/user_dictionary.tsv
/// Format: reading<TAB>surface[<TAB>part of speech[<TAB>comment]], the same as
/// Mozc's export. Lines starting with `#` are ignored.
final class UserDictionary {
  private struct Word: Hashable {
    let reading: String
    let surface: String
    /// What the word is looked up by.
    let key: String

    init(reading: String, surface: String) {
      self.reading = reading
      self.surface = surface
      key = UserDictionary.lookupKey(reading)
    }
    static func == (a: Word, b: Word) -> Bool {
      return a.key == b.key && a.surface == b.surface
    }
    func hash(into hasher: inout Hasher) {
      hasher.combine(key)
      hasher.combine(surface)
    }
  }

  /// Typing "." gives "。", so both find a word registered as "s.". The same
  /// goes for the other keys that produce Japanese punctuation.
  private static let punctuationKeys: [Unicode.Scalar: Unicode.Scalar] = [
    "。": ".", "、": ",", "・": "/", "ー": "-", "「": "[", "」": "]", "〜": "~",
  ]

  /// Keeps the number of characters.
  private static func lookupKey(_ reading: String) -> String {
    var result = String.UnicodeScalarView()
    for scalar in Kana.toHalfwidthASCII(reading).unicodeScalars {
      result.append(punctuationKeys[scalar] ?? scalar)
    }
    return String(result)
  }

  /// Words without a part of speech are nouns that win over everything else.
  private static let plainPosID: UInt16 = 1841  // 名詞,サ変接続
  private static let plainCost = -1000
  private static let suppression = "抑制単語"
  private static let suggestionOnly = "サジェストのみ"

  let fileURL: URL
  private let partsOfSpeech: UserPartsOfSpeech?
  private var tokens: [String: [UserToken]] = [:]
  /// Sorted by reading, for prefix search.
  private var words: [Word] = []
  private var knownWords: Set<Word> = []
  private var suppressed: Set<Word> = []
  private var lastModification: Date?

  static var defaultFileURL: URL {
    let base =
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
    return base.appendingPathComponent("SushI", isDirectory: true)
      .appendingPathComponent("user_dictionary.tsv")
  }

  init(fileURL: URL, partsOfSpeech: UserPartsOfSpeech? = nil) {
    self.fileURL = fileURL
    self.partsOfSpeech = partsOfSpeech
    ensureFileExists()
    reload()
  }

  func ensureFileExists() {
    let fm = FileManager.default
    let dir = fileURL.deletingLastPathComponent()
    if !fm.fileExists(atPath: dir.path) {
      try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    if !fm.fileExists(atPath: fileURL.path) {
      let header = """
        # 読み\t単語\t品詞（省略可）
        # 例: もずく\tSushI
        # 例: ぐぐる\tググる\t動詞ラ行五段

        """
      try? header.write(to: fileURL, atomically: true, encoding: .utf8)
    }
  }

  private func modificationDate() -> Date? {
    return (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.modificationDate])
      as? Date
  }

  func reloadIfNeeded() {
    if modificationDate() != lastModification { reload() }
  }

  func reload() {
    lastModification = modificationDate()
    tokens = [:]
    knownWords = []
    suppressed = []
    defer { words = knownWords.sorted { ($0.key, $0.surface) < ($1.key, $1.surface) } }
    guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return }
    for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
      let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
      guard columns.count >= 2 else { continue }
      let word = Word(reading: Kana.toHiragana(columns[0]), surface: columns[1])
      guard !word.reading.isEmpty, !word.surface.isEmpty else { continue }
      load(word, partOfSpeech: columns.count >= 3 ? columns[2] : "")
    }
  }

  private func load(_ word: Word, partOfSpeech: String) {
    if partOfSpeech == Self.suppression {
      suppressed.insert(word)
      return
    }
    knownWords.insert(word)
    if partOfSpeech == Self.suggestionOnly { return }
    let forms =
      partsOfSpeech?.inflect(reading: word.reading, surface: word.surface, name: partOfSpeech)
      ?? [
        (
          word.reading,
          UserToken(surface: word.surface, posID: Self.plainPosID, cost: Self.plainCost)
        )
      ]
    for form in forms {
      let key = Self.lookupKey(form.reading)
      let isKnown = tokens[key]?.contains {
        $0.surface == form.token.surface && $0.posID == form.token.posID
      }
      if isKnown != true { tokens[key, default: []].append(form.token) }
    }
  }

  func lookup(reading: String) -> [UserToken] {
    return tokens.isEmpty ? [] : tokens[Self.lookupKey(reading)] ?? []
  }

  var isEmpty: Bool { tokens.isEmpty }

  func isSuppressed(reading: String, surface: String) -> Bool {
    return !suppressed.isEmpty && suppressed.contains(Word(reading: reading, surface: surface))
  }

  func predict(prefix: String) -> [(reading: String, surface: String)] {
    let prefix = Self.lookupKey(prefix)
    var low = 0
    var high = words.count
    while low < high {
      let middle = (low + high) / 2
      if words[middle].key < prefix { low = middle + 1 } else { high = middle }
    }
    return words[low...].prefix { $0.key.hasPrefix(prefix) }
      .sorted { ($0.reading.count, $0.reading) < ($1.reading.count, $1.reading) }
      .map { ($0.reading, $0.surface) }
  }

  func add(reading rawReading: String, surface: String) {
    let word = Word(reading: Kana.toHiragana(rawReading), surface: surface)
    guard !word.reading.isEmpty, !surface.isEmpty, !knownWords.contains(word) else { return }
    ensureFileExists()
    if let handle = try? FileHandle(forWritingTo: fileURL) {
      defer { try? handle.close() }
      _ = try? handle.seekToEnd()
      try? handle.write(contentsOf: Data("\(word.reading)\t\(surface)\n".utf8))
    }
    reload()
  }
}
