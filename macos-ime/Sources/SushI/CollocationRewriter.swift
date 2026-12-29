// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Foundation

/// Port of Mozc's rewriter/collocation_rewriter.cc: when candidates of two
/// neighboring bunsetsu form a known phrase, both move to the top.
struct CollocationRewriter {
  private enum Side { case left, right }

  private static let candidateLimit = 12
  private static let maxCostDiff = 3453
  private static let particles = ["が", "を", "に", "へ", "と", "から", "より", "で"]

  private let phrases: Set<String>
  /// `content_value<TAB>content_key` pairs from collocation_suppression.txt.
  private let suppressed: Set<String>

  init(url: URL, suppressionURL: URL? = nil) {
    let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    phrases = Set(text.split(whereSeparator: \.isNewline).map(String.init))
    var suppressed: Set<String> = []
    if let suppressionURL = suppressionURL,
      let suppressionText = try? String(contentsOf: suppressionURL, encoding: .utf8)
    {
      for line in suppressionText.split(whereSeparator: \.isNewline) {
        let text = String(line)
        if text.isEmpty || text.hasPrefix("#") { continue }
        let columns = text.split(
          separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard columns.count >= 2, !columns[0].isEmpty, !columns[1].isEmpty else { continue }
        suppressed.insert(columns[0] + "\t" + columns[1])
      }
    }
    self.suppressed = suppressed
  }

  private func isSuppressed(_ candidate: PathCandidate) -> Bool {
    return suppressed.contains(candidate.contentValue + "\t" + candidate.contentKey)
  }

  func rewrite(_ segments: inout [[PathCandidate]], dictionary: Dictionary) {
    guard !phrases.isEmpty, !segments.contains(where: \.isEmpty) else { return }
    func isAdverb(_ candidate: PathCandidate) -> Bool {
      return
        (dictionary.hasPosFlag(candidate.lid, .adverb)
        && dictionary.hasPosFlag(candidate.rid, .adverb))
        || dictionary.hasPosFlag(candidate.rid, .adverbSegmentSuffix)
    }

    var changed = Array(repeating: false, count: segments.count)
    /// Rewrites both segments, or only the right one from the fixed left one.
    func rewritePair(_ left: Int, _ right: Int) -> Bool {
      guard rewriteBoth(&segments, left, right, dictionary) else { return false }
      changed[left] = true
      changed[right] = true
      return true
    }
    func rewriteRight(_ left: Int, _ right: Int) -> Bool {
      guard rewriteFromLeft(&segments, left, right, dictionary) else { return false }
      changed[left] = true
      changed[right] = true
      return true
    }

    for i in segments.indices {
      let rewroteNext = i + 1 < segments.count && rewritePair(i, i + 1)
      if !changed[i] && !rewroteNext && i > 0 { _ = rewriteRight(i - 1, i) }
      // Look across an adverb.
      if i >= 2 && isAdverb(segments[i - 1][0]) && segments[i][0].value != "・" && !changed[i] {
        if changed[i - 2] || !rewritePair(i - 2, i) { _ = rewriteRight(i - 2, i) }
      }
    }
  }

  private func isEligible(
    _ candidate: PathCandidate, top: PathCandidate, _ dictionary: Dictionary
  ) -> Bool {
    return candidate.cost <= top.cost + Self.maxCostDiff
      && !dictionary.hasPosFlag(candidate.lid, .lastName)
      && !dictionary.hasPosFlag(candidate.lid, .firstName)
  }

  private func rewriteFromLeft(
    _ segments: inout [[PathCandidate]], _ left: Int, _ right: Int, _ dictionary: Dictionary
  ) -> Bool {
    let previous = Self.normalize(segments[left][0].value, removingNumbers: true)
    guard !previous.isEmpty else { return false }
    let top = segments[right][0]
    for (index, candidate) in segments[right].prefix(Self.candidateLimit).enumerated()
    where isEligible(candidate, top: top, dictionary) && !isSuppressed(candidate) {
      let tokens = Self.lookupTokens(candidate, top: top, side: .right) ?? []
      if tokens.contains(where: { !$0.isEmpty && phrases.contains(previous + $0) }) {
        segments[right].moveToFront(index)
        return true
      }
    }
    return false
  }

  private func rewriteBoth(
    _ segments: inout [[PathCandidate]], _ left: Int, _ right: Int, _ dictionary: Dictionary
  ) -> Bool {
    let leftTop = segments[left][0]
    let rightTop = segments[right][0]
    let rightTokens = segments[right].prefix(Self.candidateLimit).map { candidate in
      isEligible(candidate, top: rightTop, dictionary) && !isSuppressed(candidate)
        ? Self.lookupTokens(candidate, top: rightTop, side: .right) ?? [] : []
    }
    for (i, candidate) in segments[left].prefix(Self.candidateLimit).enumerated()
    where isEligible(candidate, top: leftTop, dictionary) && !isSuppressed(candidate) {
      for token in Self.lookupTokens(candidate, top: leftTop, side: .left) ?? []
      where !token.isEmpty {
        for (j, nexts) in rightTokens.enumerated()
        where nexts.contains(where: { !$0.isEmpty && phrases.contains(token + $0) }) {
          segments[left].moveToFront(i)
          segments[right].moveToFront(j)
          return true
        }
      }
    }
    return false
  }

  // MARK: - Lookup tokens

  /// CollocationUtil::GetNormalizedScript
  private static func normalize(_ text: String, removingNumbers: Bool) -> String {
    var result = String.UnicodeScalarView()
    for scalar in text.unicodeScalars {
      switch scalar {
      case "%", "％": result.append("%")
      case "〜", "～": result.append("〜")
      case "〆": result.append(scalar)
      default:
        if ScriptType.of(scalar) != .unknown && !(removingNumbers && isNumber(scalar)) {
          result.append(scalar)
        }
      }
    }
    return String(result)
  }

  private static func isNumber(_ scalar: Unicode.Scalar) -> Bool {
    return ScriptType.of(scalar) == .number || "〇一二三四五六七八九十百千万億兆京".unicodeScalars.contains(scalar)
  }

  /// "本を読む" -> ("本", "読む")
  private static func parseCompound(
    _ value: String, _ particle: String
  ) -> (first: String, second: String)? {
    guard let range = value.range(of: String(particle.prefix(1))),
      value[range.lowerBound...].hasPrefix(particle)
    else { return nil }
    let first = String(value[..<range.lowerBound])
    let second = String(value[range.lowerBound...].dropFirst(particle.count))
    guard ScriptType.of(first) == .kanji,
      second.unicodeScalars.contains(where: { ScriptType.of($0) == .kanji })
    else { return nil }
    return (first, second)
  }

  /// GenerateLookupTokens: strings to look up for `candidate`, or nil when it
  /// must not replace `top`.
  private static func lookupTokens(
    _ candidate: PathCandidate, top: PathCandidate, side: Side
  ) -> [String]? {
    let content = candidate.contentValue
    let value = candidate.value
    let aux = candidate.functionalValue
    let topContent = top.contentValue
    let topValue = top.value
    let topAux = top.functionalValue
    let removingNumbers = side == .left
    var tokens: [String] = []
    func add(_ text: String) {
      tokens.append(normalize(text, removingNumbers: removingNumbers))
    }
    func hasNumber(_ text: String) -> Bool { text.unicodeScalars.contains(where: isNumber) }

    if side == .right && value != topValue && topContent.count >= 2 && content.count == 1 {
      return nil
    }
    if side == .left {
      add(value)
    } else {
      tokens.append(content)
    }
    if hasNumber(value) != hasNumber(topValue) { return nil }
    if side == .left && topAux.isEmpty && topValue != value
      && ScriptType.of(topValue) == .katakana
    {
      return nil
    }
    if ["お", "御", "ご"].contains(topContent) { return tokens }

    let normalizedAux = normalize(aux, removingNumbers: removingNumbers)
    if !normalizedAux.isEmpty && ScriptType.of(normalizedAux) != .hiragana
      && (side == .right
        || normalizedAux != normalize(topAux, removingNumbers: removingNumbers))
    {
      return nil
    }

    for particle in particles where parseCompound(topValue, particle) != nil {
      guard let compound = parseCompound(value, particle) else { continue }
      tokens += side == .left ? [compound.second, compound.first + particle] : [compound.first]
      break
    }

    for suffix in ["いる", "せる"] {
      if topAux.isEmpty && aux == suffix && topValue.hasSuffix(suffix) {
        if side == .right { add(value) }
        return tokens
      }
      if aux.isEmpty && topAux == suffix && value.hasSuffix(suffix) {
        if side == .right { add(String(value.dropLast(2))) }
        return tokens
      }
    }
    let contentType = ScriptType.of(content)
    if aux == "する" {
      guard [.katakana, .hiragana, .kanji, .alphabet].contains(contentType) else { return nil }
      if side == .right { add(String(value.dropLast())) }
      return tokens
    }
    if aux.isEmpty && value.hasSuffix("る") {
      if side == .right { add(String(value.dropLast())) }
      return tokens
    }
    if value.hasSuffix("す") && ScriptType.of(String(value.dropLast())) == .kanji {
      if side == .right { add(value + "る") }
      return tokens
    }
    if content.hasSuffix("し") && aux == "た" && topContent.hasSuffix("し") && topAux == "た" {
      let stem = String(content.dropLast())
      if side == .right && ScriptType.of(stem) == .kanji { add(stem) }
      return tokens
    }

    if aux.count != topAux.count { return nil }
    let topContentType = ScriptType.of(topContent)
    if topContentType == .hiragana && contentType == .katakana { return nil }
    if side == .right && topContentType == .katakana && value != topValue { return nil }
    if topContent.count == 1 && topContentType == .hiragana { return nil }
    if topContent.count == 1 && content.count == 1 && topAux.count >= 2 && aux.count >= 2
      && topContentType == .kanji && contentType == .kanji && topContent != content
    {
      return nil
    }
    return tokens
  }
}

extension Array {
  fileprivate mutating func moveToFront(_ index: Int) {
    insert(remove(at: index), at: 0)
  }
}
