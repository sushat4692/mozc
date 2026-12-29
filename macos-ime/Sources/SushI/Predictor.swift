// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Foundation

/// A candidate for some reading, which may be longer than what was typed.
struct Prediction {
  let reading: String
  let surface: String
  /// Nil when choosing the candidate should not be learned.
  var hint: LearnedWord?
  var note: String?
  /// How many of the following bunsetsu the surface stands for as well.
  var covered = 0
  /// What the surface is really read as, if that differs from `reading`.
  var correctedReading: String?
  /// The text was probably mistyped and this is what was meant.
  var isTypoSuggestion = false

  init(reading: String, surface: String, hint: LearnedWord?, note: String? = nil) {
    self.note = note
    self.reading = reading
    self.surface = surface
    self.hint = hint
  }

  /// A predicted word or phrase, learned as a unit.
  init(reading: String, surface: String) {
    let word = LearnedWord(reading: reading, surface: surface, isCustom: true)
    self.init(reading: reading, surface: surface, hint: word)
  }
}

/// Suggestions while typing, following Mozc's DictionaryPredictor for desktop:
/// a conversion of the text typed so far plus dictionary words that start with
/// it, ranked by how likely the word is and how many key strokes it saves.
final class Predictor {
  private static let suggestionLimit = 3
  private static let predictionLimit = 45
  private static let minSuggestionLength = 3
  /// data/dictionary_oss/suggestion_filter.txt
  private static let blockedWords: Set<String> = ["ただしイケメンに限る"]

  private let converter: Converter
  private let singleKanji: SingleKanjiDecoder?
  private let english: EnglishDecoder?

  init(
    converter: Converter, singleKanji: SingleKanjiDecoder? = nil,
    english: EnglishDecoder? = nil
  ) {
    self.converter = converter
    self.singleKanji = singleKanji
    self.english = english
  }

  /// - Parameters:
  ///   - reading: hiragana typed so far.
  ///   - pending: romaji not converted yet, such as the "k" of "あk".
  ///   - continuations: kana that `pending` can become ("か", "き", ...).
  ///   - isExplicit: true when the user asked for predictions with a key; more
  ///     candidates are returned and short readings are allowed.
  func predict(
    reading: String, pending: String, continuations: [String], isExplicit: Bool,
    rawKeys: String = ""
  ) -> [Prediction] {
    var scored: [(prediction: Prediction, score: Int)] = []

    // Convert the whole text, unless that would drop unfinished romaji.
    let whole = pending.isEmpty ? reading : (pending.allSatisfy { $0 == "n" } ? reading + "ん" : "")
    for result in converter.convertWhole(whole, limit: isExplicit ? 10 : 1) {
      // This can be a whole sentence, which must not be stored.
      scored.append(
        (Prediction(reading: whole, surface: result.text, hint: nil), result.cost))
    }

    let length = reading.unicodeScalars.count
    if length >= (isExplicit ? 1 : Self.minSuggestionLength) {
      let prefixes = pending.isEmpty ? [reading] : continuations.map { reading + $0 }
      scored += words(prefixes: prefixes, typedLength: length)
    }

    // Mozc's EnglishDecoder: dictionary words looked up by ASCII keys.
    if let english = english, !rawKeys.isEmpty {
      for entry in english.decode(key: rawKeys, limit: Self.predictionLimit) {
        scored.append(
          (Prediction(reading: rawKeys, surface: entry.surface, hint: nil), entry.score))
      }
    }

    // Mozc's SingleKanjiDecoder: single kanji for the typed reading. Mozc runs
    // it in mixed conversion; offer it in explicit predictions so that the
    // three inline suggestions do not change.
    if isExplicit, let singleKanji = singleKanji {
      for entry in singleKanji.decode(reading: reading).prefix(12) {
        let hint = LearnedWord(reading: reading, surface: entry.surface)
        scored.append(
          (
            Prediction(reading: reading, surface: entry.surface, hint: hint),
            12000 + entry.cost
          ))
      }
    }

    // Long phrases are too aggressive for an unrequested suggestion.
    if !isExplicit && scored.count >= 10 {
      scored.removeAll {
        let keyLength = $0.prediction.reading.unicodeScalars.count
        return keyLength >= 8 && $0.score >= 5000 && Double(length) <= 0.4 * Double(keyLength)
      }
    }

    var seen: Set<String> = [reading]
    return scored.enumerated()
      .sorted { ($0.element.score, $0.offset) < ($1.element.score, $1.offset) }
      .map(\.element.prediction)
      .filter { !Self.blockedWords.contains($0.surface) && seen.insert($0.surface).inserted }
      .prefix(isExplicit ? Self.predictionLimit : Self.suggestionLimit)
      .map { $0 }
  }

  private func words(
    prefixes: [String], typedLength: Int
  ) -> [(prediction: Prediction, score: Int)] {
    func bonus(_ keyLength: Int) -> Int {
      return Int(500 * log(1 + Double(max(0, keyLength - typedLength))))
    }
    var results: [(prediction: Prediction, score: Int)] = []
    for prefix in prefixes {
      for word in converter.userDictionary?.predict(prefix: prefix) ?? [] {
        results.append(
          (
            Prediction(reading: word.reading, surface: word.surface),
            -bonus(word.reading.unicodeScalars.count)
          ))
      }
      guard let dictionary = converter.dictionary else { continue }
      let entries = dictionary.predict(prefix: Array(prefix.utf8), limit: Self.predictionLimit) {
        cost, lid, rid, keyLength in
        dictionary.transitionCost(rid: 0, lid: lid) + cost
          + dictionary.suffixPenalty(rid: rid) - bonus(keyLength)
      }
      for entry in entries
      where converter.userDictionary?.isSuppressed(
        reading: entry.reading, surface: entry.surface) != true
      {
        let text = Kana.toFullwidthASCII(entry.surface)
        let bonus =
          converter.learning?.bonus(reading: entry.reading, surface: entry.surface) ?? 0
        for surface in converter.learning?.widthVariants(text) ?? Kana.widthVariants(text) {
          results.append(
            (Prediction(reading: entry.reading, surface: surface), entry.score - bonus))
        }
      }
      for word in converter.learning?.customWords(prefix: prefix) ?? [] {
        let bonus = converter.learning?.bonus(reading: word.reading, surface: word.surface) ?? 0
        results.append((Prediction(reading: word.reading, surface: word.surface), 5000 - bonus))
      }
    }
    return results
  }
}
