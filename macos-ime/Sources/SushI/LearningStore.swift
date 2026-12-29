// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Foundation

/// A word the user committed. Only readings in kana or symbols are ever learned,
/// so numbers and alphabetic text are not stored.
struct LearnedWord: Hashable {
  let reading: String
  let surface: String
  /// The word may be missing from the dictionary and has to be added to the
  /// lattice, e.g. katakana made from the reading.
  var isCustom = false

  static func == (a: LearnedWord, b: LearnedWord) -> Bool {
    return a.reading == b.reading && a.surface == b.surface
  }
  func hash(into hasher: inout Hasher) {
    hasher.combine(reading)
    hasher.combine(surface)
  }
}

/// Learns which words the user prefers, and after which word.
///
/// Scores count commits and halve every 60 days. A corrected choice always
/// overtakes the alternatives, so one correction is enough.
///
/// Only corrected words change conversion by themselves: accepting the first
/// candidate says nothing about other sentences, and boosting everything that
/// was ever accepted ruins them. Corrected words get a lower cost in the
/// lattice, which also moves bunsetsu boundaries. Word pairs pick between
/// homophones, and are learned from every commit.
///
/// File: ~/Library/Application Support/SushI/learning.tsv (mode 0600). It
/// holds words, preceding words, scores and dates, never whole sentences.
final class LearningStore {
  private struct Entry {
    var score: Double
    var lastUsed: Date
    var isCustom: Bool
    /// The user chose this word over the first candidate.
    var isCorrected: Bool
  }
  private struct PairKey: Hashable {
    let previous: String
    let reading: String
  }
  private enum CharacterGroup: String, CaseIterable {
    case alphabet, number, symbol
  }

  private static let halfLife: TimeInterval = 60 * 86400
  private static let maxAge: TimeInterval = 180 * 86400
  private static let maxEntries = 20000
  private static let maxReadingLength = 20
  private static let saveDelay: TimeInterval = 3

  static var defaultFileURL: URL {
    return UserDictionary.defaultFileURL.deletingLastPathComponent()
      .appendingPathComponent("learning.tsv")
  }

  private let fileURL: URL
  private let now: () -> Date
  private let queue = DispatchQueue(label: "im.sush.SushI.learning")
  private var words: [String: [String: Entry]] = [:]
  private var pairs: [PairKey: [String: Entry]] = [:]
  private var halfwidthGroups: Set<CharacterGroup> = []
  private var pendingSave: DispatchWorkItem?

  /// While paused nothing is recorded; what was learned stays in use.
  var isPaused: Bool {
    get { return paused }
    set {
      guard newValue != paused else { return }
      paused = newValue
      save()
    }
  }
  /// Set directly while loading, which must not write the half-read file back.
  private var paused = false

  init(fileURL: URL, now: @escaping () -> Date = Date.init) {
    self.fileURL = fileURL
    self.now = now
    load()
  }

  // MARK: - Recording

  /// - Parameters:
  ///   - previous: the content word before this one, if known.
  ///   - isCorrection: the user replaced the first candidate or moved the
  ///     boundary.
  func record(_ word: LearnedWord, after previous: String?, isCorrection: Bool) {
    guard !isPaused, Self.isLearnable(word) else { return }
    update(&words[word.reading, default: [:]], with: word, isCorrection: isCorrection)
    if let previous = previous, Self.isStorable(previous) {
      update(
        &pairs[PairKey(previous: previous, reading: word.reading), default: [:]],
        with: word, isCorrection: isCorrection)
    }
    scheduleSave()
  }

  /// Remembers whether ASCII characters in `text` were committed in half width.
  func recordWidth(of text: String) {
    let groups = Self.groups(in: text)
    guard !isPaused, !groups.isEmpty else { return }
    let before = halfwidthGroups
    if Kana.toHalfwidthASCII(text) == text {
      halfwidthGroups.formUnion(groups)
    } else {
      halfwidthGroups.subtract(groups)
    }
    if halfwidthGroups != before { scheduleSave() }
  }

  func removeAll() {
    words = [:]
    pairs = [:]
    halfwidthGroups = []
    save()
  }

  private func update(
    _ entries: inout [String: Entry], with word: LearnedWord, isCorrection: Bool
  ) {
    var score = entries[word.surface].map(currentScore) ?? 0
    if isCorrection {
      let rival = entries.filter { $0.key != word.surface }.map { currentScore($0.value) }.max()
      score = max(score, rival ?? 0) + 2
    }
    entries[word.surface] = Entry(
      score: min(score + 1, 100), lastUsed: now(),
      isCustom: word.isCustom || entries[word.surface]?.isCustom == true,
      isCorrected: isCorrection || entries[word.surface]?.isCorrected == true)
  }

  /// Words typed in kana or symbols only, and nothing long enough to be a sentence.
  static func isLearnable(_ word: LearnedWord) -> Bool {
    return (1...maxReadingLength).contains(word.reading.unicodeScalars.count)
      && (ScriptType.isSymbols(word.reading)
        || word.reading.unicodeScalars.allSatisfy {
          ScriptType.of($0) == .hiragana || $0 == "ー"
        })
      && isStorable(word.surface)
  }

  private static func isStorable(_ text: String) -> Bool {
    return !text.isEmpty
      && text.unicodeScalars.allSatisfy {
        $0.value >= 0x20 && ScriptType.of($0) != .number
      }
  }

  // MARK: - Lookup

  private func currentScore(_ entry: Entry) -> Double {
    let age = max(0, now().timeIntervalSince(entry.lastUsed))
    return entry.score * pow(0.5, age / Self.halfLife)
  }

  private func bonus(_ entry: Entry) -> Int {
    return Int(min(2500, 700 * log(1 + currentScore(entry))))
  }

  var isEmpty: Bool { words.isEmpty }

  /// Words the user chose over others, with their cost discount.
  func correctedWords(reading: String) -> [(word: LearnedWord, bonus: Int)] {
    // One-character readings match everywhere, so they are left alone.
    guard let entries = words[reading], reading.unicodeScalars.count > 1 else { return [] }
    return entries.filter(\.value.isCorrected).map { surface, entry in
      (
        LearnedWord(reading: reading, surface: surface, isCustom: entry.isCustom), bonus(entry)
      )
    }
  }

  /// Cost discount for suggesting a word, whether it was corrected or not.
  func bonus(reading: String, surface: String) -> Int {
    return words[reading]?[surface].map(bonus) ?? 0
  }

  /// How strongly `surface` is preferred for `reading`. Any score with a
  /// matching preceding word beats scores without one.
  func preference(reading: String, surface: String, after previous: String?) -> Double {
    if let previous = previous,
      let entry = pairs[PairKey(previous: previous, reading: reading)]?[surface]
    {
      return 1000 + currentScore(entry)
    }
    guard let entry = words[reading]?[surface], entry.isCorrected else { return 0 }
    return currentScore(entry)
  }

  /// Learned words that the dictionary may not know.
  func customWords(prefix: String) -> [LearnedWord] {
    return words.filter { $0.key.hasPrefix(prefix) }.flatMap { reading, entries in
      entries.filter(\.value.isCustom).map {
        LearnedWord(reading: reading, surface: $0.key, isCustom: true)
      }
    }.sorted { ($0.reading, $0.surface) < ($1.reading, $1.surface) }
  }

  /// `Kana.widthVariants` with the preferred width first.
  func widthVariants(_ text: String) -> [String] {
    let variants = Kana.widthVariants(text)
    guard variants.count > 1, Self.groups(in: text).isSubset(of: halfwidthGroups) else {
      return variants
    }
    return variants.reversed()
  }

  private static func groups(in text: String) -> Set<CharacterGroup> {
    var result: Set<CharacterGroup> = []
    for scalar in Kana.toHalfwidthASCII(text).unicodeScalars
    where (0x21...0x7E).contains(scalar.value) {
      switch ScriptType.of(scalar) {
      case .alphabet: result.insert(.alphabet)
      case .number: result.insert(.number)
      default: result.insert(.symbol)
      }
    }
    return result
  }

  // MARK: - File

  private func load() {
    guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return }
    let oldest = now().addingTimeInterval(-Self.maxAge)
    func entry(_ columns: ArraySlice<String>) -> Entry? {
      let values = Array(columns)
      guard values.count == 4, let score = Double(values[0]), score.isFinite,
        let time = TimeInterval(values[1]), time.isFinite
      else { return nil }
      let lastUsed = Date(timeIntervalSince1970: time)
      return lastUsed < oldest
        ? nil
        : Entry(
          score: score, lastUsed: lastUsed, isCustom: values[2] == "1",
          isCorrected: values[3] == "1")
    }
    for line in text.split(separator: "\n") {
      let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
      switch columns[0] {
      case "word" where columns.count == 7:
        words[columns[1], default: [:]][columns[2]] = entry(columns[3...])
      case "pair" where columns.count == 8:
        pairs[PairKey(previous: columns[1], reading: columns[2]), default: [:]][columns[3]] =
          entry(columns[4...])
      case "halfwidth" where columns.count == 2:
        if let group = CharacterGroup(rawValue: columns[1]) { halfwidthGroups.insert(group) }
      case "paused":
        paused = true
      default:
        break
      }
    }
  }

  private func scheduleSave() {
    guard pendingSave == nil else { return }
    let work = DispatchWorkItem { [weak self] in self?.save() }
    pendingSave = work
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.saveDelay, execute: work)
  }

  /// Writes pending changes now, for when the process may go away.
  func saveIfNeeded() {
    if pendingSave != nil { save() }
  }

  /// Waits for writes in progress.
  func waitForWrites() {
    queue.sync {}
  }

  private func save() {
    pendingSave?.cancel()
    pendingSave = nil
    prune()
    let (words, pairs, groups, isPaused) = (self.words, self.pairs, halfwidthGroups, self.isPaused)
    let url = fileURL
    queue.async {
      func columns(_ entry: Entry) -> String {
        return String(
          format: "%.3f\t%.0f\t%d\t%d", entry.score, entry.lastUsed.timeIntervalSince1970,
          entry.isCustom ? 1 : 0, entry.isCorrected ? 1 : 0)
      }
      var lines = isPaused ? ["paused"] : []
      lines += groups.map { "halfwidth\t\($0.rawValue)" }
      for (reading, entries) in words {
        for (surface, entry) in entries {
          lines.append("word\t\(reading)\t\(surface)\t\(columns(entry))")
        }
      }
      for (key, entries) in pairs {
        for (surface, entry) in entries {
          lines.append("pair\t\(key.previous)\t\(key.reading)\t\(surface)\t\(columns(entry))")
        }
      }
      Self.write(lines.sorted().map { $0 + "\n" }.joined(), to: url)
    }
  }

  /// Replaces the file atomically; it is never readable by other users.
  private static func write(_ text: String, to url: URL) {
    let fm = FileManager.default
    if text.isEmpty {
      try? fm.removeItem(at: url)
      return
    }
    try? fm.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let temporary = url.appendingPathExtension("tmp")
    try? fm.removeItem(at: temporary)
    guard
      fm.createFile(
        atPath: temporary.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600])
    else { return }
    if rename(temporary.path, url.path) != 0 { try? fm.removeItem(at: temporary) }
  }

  /// Drops entries unused for 180 days, and the oldest ones over the limit.
  private func prune() {
    var oldest = now().addingTimeInterval(-Self.maxAge)
    let dates = (words.values.flatMap(\.values) + pairs.values.flatMap(\.values)).map(\.lastUsed)
    if dates.count > Self.maxEntries {
      // Leave some room so that this does not happen on every save.
      let kept = Self.maxEntries * 9 / 10
      oldest = max(oldest, dates.sorted(by: >)[kept - 1])
    }
    words = words.mapValues { $0.filter { $0.value.lastUsed >= oldest } }.filter { !$0.value.isEmpty }
    pairs = pairs.mapValues { $0.filter { $0.value.lastUsed >= oldest } }.filter { !$0.value.isEmpty }
  }
}
