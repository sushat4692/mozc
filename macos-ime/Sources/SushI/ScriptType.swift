// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Foundation

/// Port of Util::GetScriptType (src/base/util.cc).
enum ScriptType {
  case unknown, number, alphabet, kanji, hiragana, katakana, emoji

  static func of(_ scalar: Unicode.Scalar) -> ScriptType {
    switch scalar.value {
    case 0x30...0x39, 0xFF10...0xFF19:
      return .number
    case 0x41...0x5A, 0x61...0x7A, 0xFF21...0xFF3A, 0xFF41...0xFF5A:
      return .alphabet
    case 0x3005, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
      0x20000...0x2A6DF, 0x2A700...0x2B73F, 0x2B740...0x2B81F, 0x2F800...0x2FA1F:
      return .kanji
    case 0x3041...0x309F, 0x1B001:
      return .hiragana
    case 0x30A1...0x30FF, 0x31F0...0x31FF, 0xFF65...0xFF9F, 0x1B000:
      return .katakana
    case 0x2300...0x23F3, 0x2700...0x27BF, 0x1F000...0x1F0FF, 0x1F100...0x1F5FF,
      0x1F600...0x1F64F, 0x1F680...0x1F77F, 0x26CE:
      return .emoji
    default:
      return .unknown
    }
  }

  /// Script type shared by the whole string, or `.unknown` when it is mixed.
  static func of(_ text: String) -> ScriptType {
    var kanaOnly = false  // Seen only marks that fit both kana scripts so far.
    var current: ScriptType?
    for scalar in text.unicodeScalars {
      let value = scalar.value
      // Prolonged sound mark, middle dot and voiced marks belong to both kana.
      if value == 0x30FC || value == 0x30FB || (0x3099...0x309C).contains(value) {
        if let current = current {
          if current != .hiragana && current != .katakana { return .unknown }
        } else {
          kanaOnly = true
        }
        continue
      }
      // Periods are numbers unless they come first.
      if (value == 0xFF0E || value == 0x2E) && current == .number { continue }
      let type = ScriptType.of(scalar)
      if kanaOnly && type != .hiragana && type != .katakana { return .unknown }
      if let current = current, current != type { return .unknown }
      current = type
    }
    return current ?? .unknown
  }

  /// Whether `text` has only punctuation and other symbols, such as "・・・".
  static func isSymbols(_ text: String) -> Bool {
    return !text.isEmpty
      && text.unicodeScalars.allSatisfy {
        $0 == "・" || $0 == "ー" || (of($0) == .unknown && !$0.properties.isWhitespace)
      }
  }

  /// Port of Util::IsEnglishTransliteration.
  static func isEnglishTransliteration(_ text: String) -> Bool {
    return text.utf8.allSatisfy {
      $0 == 0x20 || $0 == 0x21 || $0 == 0x27 || $0 == 0x2D
        || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0)
    }
  }

  static func isASCIIAlphabet(_ byte: UInt8?) -> Bool {
    guard let byte = byte else { return false }
    return (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
  }
}
