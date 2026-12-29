// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Foundation

// Costs and POS ids are the ones Converter uses for unknown words.
private let unknownID: UInt16 = 1841
private let numberID: UInt16 = 2044
private let unknownCost = 32767
/// Letters typed on purpose, as in "ぷらんbで", are ordinary nouns.
private let lettersCost = 9000

/// Finds what the user meant to type when one key went wrong: a neighboring key
/// was hit, a key was missed or hit in addition, or two keys were swapped.
///
/// Every text that is one such mistake away is scored like a conversion, by the
/// cost of its best path through the word lattice. Only the words around the
/// changed key differ from the original text, so everything to the left and right
/// is computed once and shared.
final class TypoCorrector {
  struct Correction {
    let keys: String
    let reading: String
    /// How much more natural the correction is, as a cost difference.
    let margin: Int
    /// Letters were left between kana, so the original is almost surely wrong.
    /// False if the correction only drops them: "ぷらんbで" may be intended.
    let isCertain: Bool
  }

  fileprivate struct Word {
    let length: Int
    let lid: UInt16
    let rid: UInt16
    let cost: Int
  }

  static let minMargin = 3500
  private static let minCertainMargin = 3000
  private static let maxKeys = 80
  fileprivate static let maxWordLength = 16
  private static let missedKeyPenalty = 500
  private static let missedKeys = Array("aiueoknstrhmygdzbjwp-")

  private static let neighbors: [Character: [Character]] = {
    let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"].map(Array.init)
    var result: [Character: [Character]] = [:]
    for (y, row) in rows.enumerated() {
      for (x, key) in row.enumerated() {
        // Each row is shifted to the right of the one above.
        for (dy, dx) in [(0, -1), (0, 1), (-1, 0), (-1, 1), (1, -1), (1, 0)]
        where rows.indices.contains(y + dy) && rows[y + dy].indices.contains(x + dx) {
          result[key, default: []].append(rows[y + dy][x + dx])
        }
      }
    }
    return result
  }()

  fileprivate let dictionary: Dictionary
  private let userDictionary: UserDictionary?
  private let learning: LearningStore?
  fileprivate let transition: (_ rid: UInt16, _ lid: UInt16) -> Int
  private let romaji: RomajiConverter

  init(converter: Converter, dictionary: Dictionary, romaji: RomajiConverter) {
    self.dictionary = dictionary
    self.romaji = romaji
    userDictionary = converter.userDictionary
    learning = converter.learning
    transition = converter.transitionCost
  }

  /// - Parameters:
  ///   - keys: what was typed.
  ///   - reading: the kana it became. Nothing is corrected if the two do not
  ///     belong together.
  func correct(keys typedKeys: String, reading: String) -> Correction? {
    let keys = Array(typedKeys)
    guard (3...Self.maxKeys).contains(keys.count) else { return nil }

    // The romaji state before each key.
    var states: [(kana: [Unicode.Scalar], pending: String)] = [([], "")]
    for key in keys {
      let step = romaji.step(from: states.last!.pending, key: key)
      states.append((states.last!.kana + step.kana, step.pending))
    }
    let original = states.last!.kana + romaji.finish(states.last!.pending)
    let half = { (text: String) in Array(Kana.toHalfwidthASCII(text).unicodeScalars) }
    guard half(Self.string(original)) == half(reading) else { return nil }

    let scorer = Scorer(original, self)
    guard scorer.cost < Int.max / 4 else { return nil }
    var seen: Set<String> = [Self.string(original)]
    var best: (keys: [Character], kana: [Unicode.Scalar], cost: Int)?

    /// Types `replacement` instead of `count` keys at `index`.
    func attempt(_ index: Int, _ count: Int, _ replacement: [Character], penalty: Int) {
      var kana = states[index].kana
      var pending = states[index].pending
      for key in replacement {
        let step = romaji.step(from: pending, key: key)
        kana += step.kana
        pending = step.pending
      }
      var next = index + count
      // Once the state is the same again, so is the rest.
      while next < keys.count && pending != states[next].pending {
        let step = romaji.step(from: pending, key: keys[next])
        kana += step.kana
        pending = step.pending
        next += 1
      }
      if next < keys.count || pending == states[next].pending {
        kana += original[states[next].kana.count...]
      } else {
        kana += romaji.finish(pending)
      }
      guard !kana.isEmpty, !kana.contains(where: { ScriptType.of($0) == .alphabet }),
        seen.insert(Self.string(kana)).inserted
      else { return }
      let cost = scorer.cost(of: kana) + penalty
      if cost < best?.cost ?? Int.max {
        best = (Array(keys[..<index]) + replacement + keys[(index + count)...], kana, cost)
      }
    }

    let isLetter = keys.map { $0.isASCII && $0.isLetter }
    for index in keys.indices {
      if isLetter[index] {
        attempt(index, 1, [], penalty: 0)
        for key in Self.neighbors[Character(keys[index].lowercased())] ?? [] {
          attempt(index, 1, [key], penalty: 0)
        }
        if index + 1 < keys.count && isLetter[index + 1] && keys[index] != keys[index + 1] {
          attempt(index, 2, [keys[index + 1], keys[index]], penalty: 0)
        }
      }
      if isLetter[index] || (index > 0 && isLetter[index - 1]) {
        for key in Self.missedKeys {
          attempt(index, 0, [key], penalty: Self.missedKeyPenalty)
        }
      }
    }
    if isLetter.last == true {
      for key in Self.missedKeys {
        attempt(keys.count, 0, [key], penalty: Self.missedKeyPenalty)
      }
    }

    guard let best = best else { return nil }
    let margin = scorer.cost - best.cost
    let isCertain =
      margin >= Self.minCertainMargin && Self.hasStrayLetters(original)
      && best.kana != original.filter { ScriptType.of($0) != .alphabet }
    guard isCertain || margin >= Self.minMargin else { return nil }
    return Correction(
      keys: String(best.keys), reading: Kana.toFullwidthSymbols(Self.string(best.kana)),
      margin: margin, isCertain: isCertain)
  }

  /// Lowercase letters between kana, as in "しrない". Letters at the start or the
  /// end may be intended ("kしゃ", "びたみんc").
  private static func hasStrayLetters(_ kana: [Unicode.Scalar]) -> Bool {
    let letters = kana.indices.filter { ScriptType.of(kana[$0]) == .alphabet }
    guard let first = letters.first, let last = letters.last else { return false }
    return first > 0 && last < kana.count - 1
      && letters.allSatisfy { kana[$0].properties.isLowercase }
  }

  fileprivate static func string(_ scalars: [Unicode.Scalar]) -> String {
    var result = String.UnicodeScalarView()
    result.append(contentsOf: scalars)
    return String(result)
  }

  // MARK: - Scoring

  /// Costs of the best path for one text and for texts that differ from it in one
  /// place.
  private final class Scorer {
    private let corrector: TypoCorrector
    private let base: [Unicode.Scalar]
    /// How far a dictionary word starting at each position could reach.
    private var reach: [Int] = []
    /// The cheapest way to end (or go on) at each position, by POS id.
    private var ends: [[UInt16: Int]]
    private var begins: [[UInt16: Int]]
    private var enterCache: [Int: Int] = [:]
    private var leaveCache: [Int: Int] = [:]
    private var wordCache: [String: [Word]] = [:]
    private(set) var cost = Int.max

    init(_ base: [Unicode.Scalar], _ corrector: TypoCorrector) {
      self.base = base
      self.corrector = corrector
      let count = base.count
      ends = Array(repeating: [:], count: count + 1)
      begins = Array(repeating: [:], count: count + 1)
      ends[0][0] = 0
      begins[count][0] = 0
      let words = (0..<count).map { begin -> [Word] in
        var limit = begin
        let found = self.words(in: base, at: begin, reach: &limit)
        reach.append(limit)
        return found
      }
      for begin in 0..<count {
        for word in words[begin] {
          let cost = enter(begin, word.lid) + word.cost
          Self.improve(&ends[begin + word.length], word.rid, cost)
        }
      }
      for begin in stride(from: count - 1, through: 0, by: -1) {
        for word in words[begin] {
          let cost = word.cost + leave(begin + word.length, word.rid)
          Self.improve(&begins[begin], word.lid, cost)
        }
      }
      cost = leave(0, 0)
    }

    private static func improve(_ costs: inout [UInt16: Int], _ id: UInt16, _ cost: Int) {
      if cost < costs[id] ?? Int.max { costs[id] = cost }
    }

    /// From the start of the text to a word with `lid` at `position`.
    private func enter(_ position: Int, _ lid: UInt16) -> Int {
      let key = position << 16 | Int(lid)
      if let cached = enterCache[key] { return cached }
      let cost = best(ends[position], lid)
      enterCache[key] = cost
      return cost
    }

    private func best(_ costs: [UInt16: Int], _ lid: UInt16) -> Int {
      var result = Int.max / 2
      for (rid, cost) in costs {
        result = min(result, cost + corrector.transition(rid, lid))
      }
      return result
    }

    /// From a word with `rid` that ends at `position` to the end of the text.
    private func leave(_ position: Int, _ rid: UInt16) -> Int {
      let key = position << 16 | Int(rid)
      if let cached = leaveCache[key] { return cached }
      var result = Int.max / 2
      for (lid, cost) in begins[position] {
        result = min(result, cost + corrector.transition(rid, lid))
      }
      leaveCache[key] = result
      return result
    }

    func cost(of text: [Unicode.Scalar]) -> Int {
      // text = base[..<same] + changed + base[(tail + shift)...]
      let shared = min(base.count, text.count)
      var same = 0
      while same < shared && base[same] == text[same] { same += 1 }
      var suffix = 0
      while suffix < shared - same
        && base[base.count - 1 - suffix] == text[text.count - 1 - suffix]
      { suffix += 1 }
      let tail = text.count - suffix
      let shift = base.count - text.count

      var result = Int.max / 2
      var newEnds: [Int: [UInt16: Int]] = [:]
      func add(_ word: Word, at begin: Int, _ incoming: Int) {
        let end = begin + word.length
        let cost = incoming + word.cost
        if end >= tail {
          result = min(result, cost + leave(end + shift, word.rid))
        } else {
          Self.improve(&newEnds[end, default: [:]], word.rid, cost)
        }
      }
      if same == tail {
        for (rid, cost) in ends[same] { result = min(result, cost + leave(same + shift, rid)) }
      }
      for begin in max(0, same - TypoCorrector.maxWordLength)..<max(same, 0)
      where reach[begin] >= same {
        var limit = 0
        for word in words(in: text, at: begin, reach: &limit) where begin + word.length > same {
          add(word, at: begin, enter(begin, word.lid))
        }
      }
      for begin in same..<max(same, tail) {
        let incoming = newEnds[begin] ?? [:]
        if begin > same && incoming.isEmpty { continue }
        var limit = 0
        for word in words(in: text, at: begin, reach: &limit) {
          var cost = best(incoming, word.lid)
          if begin == same { cost = min(cost, enter(begin, word.lid)) }
          add(word, at: begin, cost)
        }
      }
      return result
    }

    /// Words starting at `begin`. `reach` becomes the end of the longest part of
    /// the text that some word starts with.
    private func words(
      in text: [Unicode.Scalar], at begin: Int, reach: inout Int
    ) -> [Word] {
      let limit = min(text.count, begin + TypoCorrector.maxWordLength)
      var result: [Word] = []
      func add(_ length: Int, _ lid: UInt16, _ rid: UInt16, _ cost: Int) {
        var cost = cost
        if begin == 0 { cost += corrector.dictionary.prefixPenalty(lid: lid) }
        if begin + length == text.count { cost += corrector.dictionary.suffixPenalty(rid: rid) }
        result.append(Word(length: length, lid: lid, rid: rid, cost: cost))
      }
      let type = ScriptType.of(text[begin])
      if type == .alphabet {
        var end = begin + 1
        while end < text.count && ScriptType.of(text[end]) == .alphabet { end += 1 }
        add(end - begin, unknownID, unknownID, lettersCost)
      }
      add(
        1, type == .number ? numberID : unknownID, type == .number ? numberID : unknownID,
        type == .number ? 3000 : unknownCost)

      let key = TypoCorrector.string(Array(text[begin..<limit]))
      let found: [Word]
      if let cached = wordCache[key] {
        found = cached
      } else {
        found = corrector.lookup(Array(text[begin..<limit]))
        wordCache[key] = found
      }
      reach = begin
      for word in found {
        // A word without a cost only marks how far the dictionary goes.
        reach = max(reach, begin + word.length)
        if word.cost != Int.max { add(word.length, word.lid, word.rid, word.cost) }
      }
      return result
    }
  }

  fileprivate func lookup(_ text: [Unicode.Scalar]) -> [Word] {
    var result: [Word] = []
    var key: [UInt8] = []
    var isInDictionary = true
    for (index, scalar) in text.enumerated() {
      key.append(contentsOf: String(scalar).utf8)
      var cheapest = 5000
      if isInDictionary {
        let found = dictionary.costs(key: key)
        isInDictionary = found.isPrefix
        if found.isPrefix {
          result.append(Word(length: index + 1, lid: 0, rid: 0, cost: Int.max))
        }
        for entry in found.entries {
          cheapest = min(cheapest, entry.cost)
          result.append(
            Word(length: index + 1, lid: entry.lid, rid: entry.rid, cost: entry.cost))
        }
      }
      guard userDictionary?.isEmpty == false || learning?.isEmpty == false else {
        if !isInDictionary { break }
        continue
      }
      let reading = String(decoding: key, as: UTF8.self)
      for token in userDictionary?.lookup(reading: reading) ?? [] {
        result.append(
          Word(length: index + 1, lid: token.posID, rid: token.posID, cost: token.cost))
      }
      if let bonus = learning?.correctedWords(reading: reading).map(\.bonus).max() {
        result.append(
          Word(
            length: index + 1, lid: unknownID, rid: unknownID, cost: cheapest - bonus))
      }
    }
    return result
  }
}
