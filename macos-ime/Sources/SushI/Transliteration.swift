// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Foundation

/// Conversions bound to F6-F10, as in Mozc's default (MS-IME) key map.
enum Transliteration {
  case hiragana, katakana, halfWidth, fullASCII, halfASCII

  init?(keyCode: UInt16) {
    switch keyCode {
    case 97: self = .hiragana  // F6
    case 98: self = .katakana  // F7
    case 100: self = .halfWidth  // F8
    case 101: self = .fullASCII  // F9
    case 109: self = .halfASCII  // F10
    default: return nil
    }
  }

  /// - Parameter current: the text shown now. Repeating F9 or F10 cycles through
  ///   the text as typed, "TEXT", "text" and "Text".
  func apply(reading: String, typed: String, current: String) -> String {
    switch self {
    case .hiragana:
      return Kana.toFullwidthASCII(reading)
    case .katakana:
      return Kana.toFullwidthASCII(Kana.toKatakana(reading))
    case .halfWidth:
      // After F9 this narrows the alphabet instead of returning to katakana.
      if let form = Self.asciiForms(typed).first(where: {
        $0 == current || Kana.toFullwidthASCII($0) == current
      }) {
        return form
      }
      return Kana.toKatakana(reading)
        .applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? reading
    case .fullASCII:
      return Self.next(Self.asciiForms(typed).map(Kana.toFullwidthASCII), after: current)
    case .halfASCII:
      return Self.next(Self.asciiForms(typed), after: current)
    }
  }

  private static func asciiForms(_ typed: String) -> [String] {
    let capitalized = typed.prefix(1).uppercased() + typed.dropFirst().lowercased()
    var forms: [String] = []
    for form in [typed, typed.uppercased(), typed.lowercased(), capitalized]
    where !forms.contains(form) {
      forms.append(form)
    }
    return forms
  }

  private static func next(_ forms: [String], after current: String) -> String {
    guard let index = forms.firstIndex(of: current) else { return forms[0] }
    return forms[(index + 1) % forms.count]
  }
}
