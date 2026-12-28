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

/// The kana typed so far together with the keys that produced it, which F9 and
/// F10 need to restore the original alphabet.
struct TypedReading {
  private var chunks: [(kana: String, keys: String)] = []

  var kana: String { chunks.map(\.kana).joined() }
  var isEmpty: Bool { chunks.isEmpty }

  mutating func append(kana: String, keys: String) {
    if !kana.isEmpty { chunks.append((kana, keys)) }
  }

  mutating func removeAll() {
    chunks = []
  }

  /// Removes the last kana. The keys of the rest of its chunk are looked up.
  mutating func removeLast(romaji: RomajiConverter) {
    guard var last = chunks.popLast() else { return }
    last.kana.removeLast()
    append(kana: last.kana, keys: romaji.keys(for: last.kana))
  }

  /// The keys typed for a range given in Unicode scalars. When the range cuts
  /// through a chunk such as "んな" (nna), the usual spelling is used.
  func keys(in range: Range<Int>, romaji: RomajiConverter) -> String {
    var result = ""
    var start = 0
    for chunk in chunks {
      let scalars = Array(chunk.kana.unicodeScalars)
      let end = start + scalars.count
      let overlap = range.clamped(to: start..<end)
      if overlap == start..<end {
        result += chunk.keys
      } else if !overlap.isEmpty {
        var part = String.UnicodeScalarView()
        part.append(contentsOf: scalars[(overlap.lowerBound - start)..<(overlap.upperBound - start)])
        result += romaji.keys(for: String(part))
      }
      start = end
    }
    return result
  }
}
