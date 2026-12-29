// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Foundation

/// Explains the difference between homophones, such as 会う and 合う.
/// Port of Mozc's usage_rewriter.cc. It is only consulted when the explanation
/// is about to be shown, never during conversion.
final class UsageDictionary {
  struct Usage: Equatable {
    /// The word in its dictionary form.
    let title: String
    let meaning: String
  }

  private let url: URL
  private let inflectionURL: URL
  /// Only used on the main thread.
  private var loaded: [LearnedWord: Usage]?
  private var usages: [LearnedWord: Usage] {
    if let loaded = loaded { return loaded }
    let usages = load()
    loaded = usages
    return usages
  }

  /// - Parameters:
  ///   - url: usage_dict.txt: reading, word, conjugation, meaning.
  ///   - inflectionURL: cforms.def: conjugation, form, surface suffix, reading
  ///     suffix.
  init(url: URL, inflectionURL: URL) {
    self.url = url
    self.inflectionURL = inflectionURL
  }

  /// Reads the file in the background the first time, so that typing goes on.
  func whenLoaded(_ action: @escaping () -> Void) {
    if loaded != nil { return action() }
    DispatchQueue.global(qos: .userInitiated).async {
      let usages = self.load()
      DispatchQueue.main.async {
        self.loaded = usages
        action()
      }
    }
  }

  private func load() -> [LearnedWord: Usage] {
    func lines(_ url: URL) -> [Substring] {
      let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
      // Only used until this function returns.
      return text.split(separator: "\n").filter { !$0.hasPrefix("#") }
    }
    var inflections: [String: [(form: String, surface: String, reading: String)]] = [:]
    for line in lines(inflectionURL) {
      let columns = line.split(whereSeparator: { $0 == "\t" || $0 == " " }).map(String.init)
      guard columns.count >= 4 else { continue }
      inflections[columns[0], default: []].append(
        (
          columns[1], columns[2] == "*" ? "" : columns[2], columns[3] == "*" ? "" : columns[3]
        ))
    }
    var result: [LearnedWord: Usage] = [:]
    for line in lines(url) {
      let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
      guard columns.count >= 4 else { continue }
      let meaning = columns[3].replacingOccurrences(of: "\\n", with: "\n")
      let usage = Usage(title: columns[1], meaning: meaning)
      result[LearnedWord(reading: columns[0], surface: columns[1])] = usage
      // Some entries write "サ変・-スル" with another hyphen.
      let forms = inflections[columns[2].replacingOccurrences(of: "・-", with: "・−")] ?? []
      guard let base = forms.first(where: { $0.form == "基本形" }),
        columns[0].hasSuffix(base.reading), columns[1].hasSuffix(base.surface)
      else { continue }
      let reading = columns[0].dropLast(base.reading.count)
      let surface = columns[1].dropLast(base.surface.count)
      for form in forms {
        let word = LearnedWord(reading: reading + form.reading, surface: surface + form.surface)
        if result[word] == nil { result[word] = usage }
      }
    }
    return result
  }

  func lookup(_ word: LearnedWord) -> Usage? {
    if let usage = usages[word] { return usage }
    // "会いました": try the kanji and the first hiragana.
    let surface = Array(word.surface)
    let kanjiCount = surface.prefix { ScriptType.of(String($0)) == .kanji }.count
    guard (1...2).contains(kanjiCount), surface.count > kanjiCount + 1,
      surface[kanjiCount...].allSatisfy({ ScriptType.of(String($0)) == .hiragana })
    else { return nil }
    // The reading ends with the same hiragana.
    let extra = surface.count - kanjiCount - 1
    guard word.reading.hasSuffix(String(surface.suffix(extra))) else { return nil }
    return usages[
      LearnedWord(
        reading: String(word.reading.dropLast(extra)),
        surface: String(surface.dropLast(extra)))]
  }

  /// Explanations for the visible candidates. There are none unless at least
  /// two different words can be compared.
  func comparison(of words: [LearnedWord?]) -> [(index: Int, usage: Usage)] {
    var result: [(index: Int, usage: Usage)] = []
    for (index, word) in words.enumerated() {
      guard let word = word, let usage = lookup(word),
        !result.contains(where: { $0.usage == usage })
      else { continue }
      result.append((index, usage))
    }
    return result.count >= 2 ? result : []
  }
}
