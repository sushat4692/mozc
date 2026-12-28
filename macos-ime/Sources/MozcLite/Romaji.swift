import Foundation

/// Deterministic romaji -> hiragana state machine backed by mozc's
/// `src/data/preedit/romanji-hiragana.tsv`.
///
/// The third TSV column (e.g. `kk<TAB>っ<TAB>k`) is the input that stays
/// pending after emitting the rule's result.
final class RomajiConverter {
  private struct Rule {
    let value: String
    let pending: String
  }

  private let table: [String: Rule]
  private let prefixes: Set<String>
  private let spellings: [String: String]
  private(set) var pending: String = ""
  /// `pending` with the letter case as typed.
  private var pendingKeys: String = ""

  init(tsvURL: URL) {
    var table: [String: Rule] = [:]
    if let text = try? String(contentsOf: tsvURL, encoding: .utf8) {
      for rawLine in text.split(whereSeparator: \.isNewline) {
        let line = String(rawLine)
        if line.isEmpty || line.hasPrefix("#") { continue }
        let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard cols.count >= 2 else { continue }
        let keptPending = cols.count >= 3 ? String(cols[2]) : ""
        table[String(cols[0])] = Rule(value: String(cols[1]), pending: keptPending)
      }
    }
    // Mozc adds this rule in code (composer/table.cc), not in the TSV.
    if table["/"] == nil { table["/"] = Rule(value: "・", pending: "") }
    self.table = table
    // Shortest spelling of each kana, alphabetically first among equals.
    var spellings: [String: String] = [:]
    for (keys, rule) in table where rule.pending.isEmpty {
      if let current = spellings[rule.value],
        (current.count, current) <= (keys.count, keys)
      {
        continue
      }
      spellings[rule.value] = keys
    }
    self.spellings = spellings
    var prefixes: Set<String> = []
    for key in table.keys {
      let chars = Array(key)
      if chars.count > 1 {
        for n in 1..<chars.count {
          prefixes.insert(String(chars[0..<n]))
        }
      }
    }
    self.prefixes = prefixes
  }

  var isEmpty: Bool { pending.isEmpty }

  /// Kana that the pending romaji can still become, e.g. "k" -> か, き, ...
  var continuations: [String] {
    guard !pending.isEmpty else { return [] }
    return Set(table.filter { $0.key.hasPrefix(pending) }.map(\.value.value)).sorted()
  }

  /// Usual romaji spelling, used when the typed keys are not known.
  func keys(for kana: String) -> String {
    return kana.unicodeScalars.map { spellings[String($0)] ?? String($0) }.joined()
  }

  /// Feed one typed character. Returns the newly committed hiragana and the
  /// keys it was typed with.
  func feed(_ rawChar: Character) -> (kana: String, keys: String) {
    // Keys in the TSV are lowercase ASCII symbols.
    let ch = rawChar.isASCII ? Character(rawChar.lowercased()) : rawChar
    pending.append(ch)
    pendingKeys.append(rawChar)
    return (resolve(flush: false), takeResolvedKeys())
  }

  /// Resolve any pending input (used for space / enter / focus loss).
  func flush() -> (kana: String, keys: String) {
    return (resolve(flush: true), takeResolvedKeys())
  }

  /// What stays pending is always the end of what was typed.
  private func takeResolvedKeys() -> String {
    let resolved = pendingKeys.dropLast(pending.count)
    pendingKeys.removeFirst(resolved.count)
    return String(resolved)
  }

  private func resolve(flush: Bool) -> String {
    var output = ""
    while !pending.isEmpty {
      // "nn" is special: it is ん when followed by a consonant or at the end,
      // but the second n starts the next syllable before a vowel/y (e.g.
      // "konnichiwa" -> こんにちわ, "kanna" -> かんな).
      if pending == "nn" {
        if flush {
          output += "ん"
          pending = ""
          continue
        }
        break
      }
      if pending.count > 2 && pending.hasPrefix("nn") {
        let chars = Array(pending)
        let third = chars[2]
        output += "ん"
        if "aiueoy".contains(third) {
          pending = "n" + String(chars.dropFirst(2))
        } else {
          pending = String(chars.dropFirst(2))
        }
        continue
      }
      if let rule = table[pending] {
        // e.g. "n" is both ん and a prefix of "na", "ni", ...
        if !flush && prefixes.contains(pending) && rule.pending.isEmpty {
          break
        }
        output += rule.value
        pending = rule.pending
        continue
      }
      if !flush && prefixes.contains(pending) {
        break  // wait for more input
      }

      // Pending is not a valid prefix. Flush the longest exact prefix first.
      let chars = Array(pending)
      var flushed = false
      if chars.count > 1 {
        for cut in stride(from: chars.count - 1, through: 1, by: -1) {
          let head = String(chars[0..<cut])
          if let rule = table[head] {
            output += rule.value
            pending = rule.pending + String(chars[cut...])
            flushed = true
            break
          }
        }
      }
      if flushed { continue }

      // No valid prefix at all: emit the first character literally.
      let first = String(chars[0])
      output += first
      pending = String(chars.dropFirst())
    }
    return output
  }

  /// What one key does after `pending`, without changing the current input.
  func step(from pending: String, key: Character) -> (kana: [Unicode.Scalar], pending: String) {
    return resolved(pending + String(key).lowercased(), flush: false)
  }

  /// The kana that `pending` becomes at the end of the input.
  func finish(_ pending: String) -> [Unicode.Scalar] {
    return resolved(pending, flush: true).kana
  }

  private var stepCache: [String: (kana: [Unicode.Scalar], pending: String)] = [:]

  private func resolved(
    _ text: String, flush: Bool
  ) -> (kana: [Unicode.Scalar], pending: String) {
    let cacheKey = flush ? text + "\n" : text
    if let cached = stepCache[cacheKey] { return cached }
    let saved = pending
    pending = text
    let result = (kana: Array(resolve(flush: flush).unicodeScalars), pending: pending)
    pending = saved
    if stepCache.count > 5000 { stepCache.removeAll() }
    stepCache[cacheKey] = result
    return result
  }

  func backspace() {
    if !pending.isEmpty {
      pending.removeLast()
      pendingKeys.removeLast()
    }
  }
}

enum Kana {
  /// Convert katakana to hiragana by unicode scalar offset.
  static func toHiragana(_ input: String) -> String {
    var result = ""
    result.unicodeScalars.reserveCapacity(input.unicodeScalars.count)
    for scalar in input.unicodeScalars {
      if scalar.value >= 0x30A1 && scalar.value <= 0x30F6,
        let converted = Unicode.Scalar(scalar.value - 0x60)
      {
        result.unicodeScalars.append(converted)
      } else {
        result.unicodeScalars.append(scalar)
      }
    }
    return result
  }

  /// Convert ASCII printable characters (except space) to full-width forms,
  /// matching Mozc's default conversion character form.
  static func toFullwidthASCII(_ input: String) -> String {
    var result = ""
    result.unicodeScalars.reserveCapacity(input.unicodeScalars.count)
    for scalar in input.unicodeScalars {
      if scalar.value >= 0x21 && scalar.value <= 0x7E,
        let converted = Unicode.Scalar(scalar.value + 0xFEE0)
      {
        result.unicodeScalars.append(converted)
      } else {
        result.unicodeScalars.append(scalar)
      }
    }
    return result
  }

  /// Undo `toFullwidthASCII`.
  static func toHalfwidthASCII(_ input: String) -> String {
    var result = String.UnicodeScalarView()
    for scalar in input.unicodeScalars {
      let isFullwidth = (0xFF01...0xFF5E).contains(scalar.value)
      result.append(isFullwidth ? Unicode.Scalar(scalar.value - 0xFEE0)! : scalar)
    }
    return String(result)
  }

  /// Full-width forms for ASCII punctuation only; letters and digits stay.
  static func toFullwidthSymbols(_ input: String) -> String {
    return input.map {
      $0.isASCII && !$0.isLetter && !$0.isNumber ? toFullwidthASCII(String($0)) : String($0)
    }.joined()
  }

  /// `text` followed by its half-width variant if it has one.
  static func widthVariants(_ text: String) -> [String] {
    let half = toHalfwidthASCII(text)
    return half == text ? [text] : [text, half]
  }

  /// Convert hiragana to katakana by unicode scalar offset.
  static func toKatakana(_ input: String) -> String {
    var result = ""
    result.unicodeScalars.reserveCapacity(input.unicodeScalars.count)
    for scalar in input.unicodeScalars {
      if scalar.value >= 0x3041 && scalar.value <= 0x3096,
        let converted = Unicode.Scalar(scalar.value + 0x60)
      {
        result.unicodeScalars.append(converted)
      } else {
        result.unicodeScalars.append(scalar)
      }
    }
    return result
  }
}
