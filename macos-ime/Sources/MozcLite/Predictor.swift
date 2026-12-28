import Foundation

struct Prediction: Equatable {
  let reading: String
  let surface: String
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

  init(converter: Converter) {
    self.converter = converter
  }

  /// - Parameters:
  ///   - reading: hiragana typed so far.
  ///   - pending: romaji not converted yet, such as the "k" of "あk".
  ///   - continuations: kana that `pending` can become ("か", "き", ...).
  ///   - isExplicit: true when the user asked for predictions with a key; more
  ///     candidates are returned and short readings are allowed.
  func predict(
    reading: String, pending: String, continuations: [String], isExplicit: Bool
  ) -> [Prediction] {
    var scored: [(prediction: Prediction, score: Int)] = []

    // Convert the whole text, unless that would drop unfinished romaji.
    let whole = pending.isEmpty ? reading : (pending.allSatisfy { $0 == "n" } ? reading + "ん" : "")
    for result in converter.convertWhole(whole, limit: isExplicit ? 10 : 1) {
      scored.append((Prediction(reading: whole, surface: result.text), result.cost))
    }

    let length = reading.unicodeScalars.count
    if length >= (isExplicit ? 1 : Self.minSuggestionLength) {
      let prefixes = pending.isEmpty ? [reading] : continuations.map { reading + $0 }
      scored += words(prefixes: prefixes, typedLength: length)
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
        for surface in Kana.widthVariants(Kana.toFullwidthASCII(entry.surface)) {
          results.append((Prediction(reading: entry.reading, surface: surface), entry.score))
        }
      }
    }
    return results
  }
}
