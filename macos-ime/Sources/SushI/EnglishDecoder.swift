// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Foundation

/// Port of Mozc's prediction/english_decoder.cc.
///
/// Looks up dictionary words whose reading is an ASCII key, keeping the case
/// style of what was typed (lower, UPPER or Capitalized) and the width of the
/// input mode. Mozc uses this in Latin input mode; SushI has no Latin
/// composition mode, so it is applied to the typed keys of a composition when
/// they are ASCII.
struct EnglishDecoder {
  private let dictionary: Dictionary

  init(dictionary: Dictionary) {
    self.dictionary = dictionary
  }

  /// - Parameters:
  ///   - key: raw typed ASCII text.
  ///   - limit: maximum candidates.
  ///   - fullWidth: convert the result to full-width forms.
  func decode(key: String, limit: Int, fullWidth: Bool = false) -> [(surface: String, score: Int)] {
    guard !key.isEmpty, key.unicodeScalars.allSatisfy({ $0.isASCII }) else { return [] }
    let isUpper = key.unicodeScalars.allSatisfy { $0.value >= 0x41 && $0.value <= 0x5A }
    let isCapitalized: Bool = {
      guard let first = key.unicodeScalars.first else { return true }
      guard first.value >= 0x41 && first.value <= 0x5A else { return false }
      return key.unicodeScalars.dropFirst().allSatisfy {
        !($0.value >= 0x41 && $0.value <= 0x5A)
      }
    }()
    let lowered = key.lowercased()
    let lookupKey = (isUpper || isCapitalized) ? lowered : key
    // Mozc's dictionary stores English keys in lower case and only transforms
    // the result, but the OSS dictionary keeps the original capitalization
    // ("Web", "FAQ"). Try Mozc's order first, then the surviving spellings.
    let capitalized = key.prefix(1).uppercased() + key.dropFirst().lowercased()
    var tried: Set<String> = []
    var entries: [(reading: String, surface: String, score: Int)] = []
    for candidate in [lookupKey, key, lowered, capitalized] where tried.insert(candidate).inserted {
      entries = dictionary.predict(prefix: Array(candidate.utf8), limit: limit) {
        cost, lid, rid, _ in
        dictionary.transitionCost(rid: 0, lid: lid) + cost + dictionary.suffixPenalty(rid: rid)
      }
      if !entries.isEmpty { break }
    }
    return entries.map { entry in
      var value = entry.surface
      if isUpper {
        value = value.uppercased()
      } else if isCapitalized {
        value = value.prefix(1).uppercased() + value.dropFirst().lowercased()
      }
      if fullWidth {
        value = Kana.toFullwidthASCII(value)
      }
      return (value, entry.score)
    }
  }
}
