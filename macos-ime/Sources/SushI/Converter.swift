// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Foundation

struct ConversionCandidate {
  let text: String
  /// Nil when choosing the candidate should not be learned.
  let hint: LearnedWord?
  /// Tells apart candidates that look alike, for example "高の異体字".
  var note: String? = nil
}

/// A bunsetsu and its conversion candidates.
struct ConversionSegment {
  let reading: String
  let options: [ConversionCandidate]

  var candidates: [String] { options.map(\.text) }
}

/// A full-reading conversion path from the lattice.
struct ConversionPath {
  let text: String
  let nodes: [LatticeNode]
  let cost: Int
}

private final class FullPathState {
  let node: LatticeNode
  let previous: FullPathState?
  let cost: Int

  init(node: LatticeNode, previous: FullPathState?, cost: Int) {
    self.node = node
    self.previous = previous
    self.cost = cost
  }
}

/// Kana-kanji converter ported from Mozc's ImmutableConverter: builds a word
/// lattice, finds the best path, splits it into bunsetsu with the segmenter
/// rules and lists filtered n-best candidates for each of them.
final class Converter {
  let dictionary: Dictionary?
  let userDictionary: UserDictionary?
  private let collocations: CollocationRewriter?
  private let symbols: SymbolTable?
  private let kanji: KanjiTable?
  let learning: LearningStore?

  private static let maxKeyScalars = 24
  private static let maxCandidates = 200
  private static let maxCost = 32767
  private static let numberCost = 3000
  private static let particleOmissionBonus = 1000
  private static let unknownId: UInt16 = 1841  // 名詞,サ変接続
  private static let numberId: UInt16 = 2044  // 名詞,数,アラビア数字

  init(
    dictionary: Dictionary?, userDictionary: UserDictionary? = nil,
    collocations: CollocationRewriter? = nil, symbols: SymbolTable? = nil,
    kanji: KanjiTable? = nil, learning: LearningStore? = nil
  ) {
    self.symbols = symbols
    self.kanji = kanji
    self.learning = learning
    self.collocations = collocations
    self.dictionary = dictionary
    self.userDictionary = userDictionary
  }

  /// Converts `reading` into bunsetsu segments.
  ///
  /// `fixedLengths` are the lengths (in Unicode scalars) of the leading
  /// segments whose boundaries the user chose. The rest is split automatically.
  /// `previous` is the content word committed just before.
  func convert(
    _ reading: String, fixedLengths: [Int] = [], after previous: String? = nil
  ) -> [ConversionSegment] {
    let scalars = Array(reading.unicodeScalars)
    guard !scalars.isEmpty else { return [] }
    guard let dictionary = dictionary else {
      return [ConversionSegment(reading: reading, options: kanaCandidates(reading))]
    }

    // Scalar offsets where user-specified segments end.
    var fixedEnds: [Int] = []
    for length in fixedLengths where length > 0 {
      let end = (fixedEnds.last ?? 0) + length
      if end > scalars.count { break }
      fixedEnds.append(end)
    }
    let lattice = makeLattice(scalars, dictionary: dictionary, fixedEnds: fixedEnds)
    let generator = NBestGenerator(
      lattice: lattice, dictionary: dictionary, transition: transitionCost)

    var readings: [String] = []
    var paths: [[PathCandidate]] = []
    var left = lattice.bos
    var current = lattice.bos.next
    let fixedLimit = fixedEnds.last ?? 0
    while let node = current, node.kind != .eos, let next = node.next {
      let isFixed = node.begin < fixedLimit
      let isEnd =
        next.kind == .eos
        || (isFixed
          ? fixedEnds.contains(node.end)
          : dictionary.isBoundary(rid: node.rid, lid: next.lid))
      if isEnd {
        paths.append(
          generator.candidates(
            begin: left, end: next, mode: isFixed ? .onlyMid : .strict,
            limit: Self.maxCandidates))
        readings.append(Self.string(scalars[left.end..<node.end]))
        left = node
      }
      current = next
    }
    // Text such as "->" is one symbol, not several bunsetsu.
    if paths.count > 1 && fixedLengths.isEmpty && symbols?.contains(reading) == true {
      return convert(reading, fixedLengths: [scalars.count], after: previous)
    }
    if fixedLengths.isEmpty { joinSymbols(&readings, &paths) }
    collocations?.rewrite(&paths, dictionary: dictionary)
    applyLearning(&paths, after: previous)
    let isWholeInput = paths.count == 1
    return zip(readings, paths).map {
      ConversionSegment(
        reading: $0, options: finalize($1, reading: $0, isWholeInput: isWholeInput, after: previous))
    }
  }

  /// Makes one bunsetsu of repeated symbols, which the segmenter separates, so
  /// that the "・・・" of "そうですね・・・" can become "…".
  private func joinSymbols(_ readings: inout [String], _ paths: inout [[PathCandidate]]) {
    guard let symbols = symbols, let dictionary = dictionary else { return }
    var begin = 0
    while begin < readings.count {
      let run = readings[begin...].prefix(while: ScriptType.isSymbols)
      for end in stride(from: run.endIndex, to: begin + 1, by: -1) {
        let joined = readings[begin..<end].joined()
        let tops = paths[begin..<end].compactMap(\.first)
        guard symbols.contains(joined), tops.count == end - begin else { continue }
        readings.replaceSubrange(begin..<end, with: [joined])
        paths.replaceSubrange(
          begin..<end,
          with: [
            [
              PathCandidate(
                nodes: tops.flatMap(\.nodes), cost: tops.map(\.cost).reduce(0, +),
                structureCost: tops.map(\.structureCost).reduce(0, +), dictionary: dictionary)
            ]
          ])
        break
      }
      begin += 1
    }
  }

  /// Enumerates whole-reading paths from the lattice, best first, for a
  /// reranker such as Mitsume. Unlike `convertWhole`, every path covers the
  /// complete reading, and duplicate surfaces are removed.
  func conversionPaths(_ reading: String, limit: Int = 16) -> [ConversionPath] {
    let scalars = Array(reading.unicodeScalars)
    guard !scalars.isEmpty, let dictionary = dictionary else { return [] }
    let lattice = makeLattice(scalars, dictionary: dictionary, fixedEnds: [])
    let keep = max(1, limit)
    let bosState = FullPathState(node: lattice.bos, previous: nil, cost: 0)
    var statesByNode: [ObjectIdentifier: [FullPathState]] = [:]
    var seenTexts: Set<String> = []

    func insert(_ state: FullPathState, into node: LatticeNode) {
      let key = ObjectIdentifier(node)
      var states = statesByNode[key] ?? []
      // Keep the list sorted and bounded per node. Future transition costs
      // depend only on the node's rid, so the best K prefixes per node are
      // enough to produce the best K full paths.
      if states.count >= keep, let last = states.last, state.cost >= last.cost { return }
      var index = states.count
      while index > 0 && states[index - 1].cost > state.cost { index -= 1 }
      states.insert(state, at: index)
      if states.count > keep { states.removeLast() }
      statesByNode[key] = states
    }

    let count = scalars.count
    for position in 0...count {
      let leftNodes = lattice.endNodes[position]
      guard !leftNodes.isEmpty else { continue }
      let leftStates: [[FullPathState]] = leftNodes.map { left in
        if left.kind == .bos { return [bosState] }
        return statesByNode[ObjectIdentifier(left)] ?? []
      }
      guard leftStates.contains(where: { !$0.isEmpty }) else { continue }
      let rightNodes = lattice.beginNodes[position]
      for right in rightNodes {
        for (leftIndex, left) in leftNodes.enumerated() {
          let states = leftStates[leftIndex]
          if states.isEmpty { continue }
          let transitionCost = transitionCost(rid: left.rid, lid: right.lid)
          for state in states {
            let cost = state.cost + transitionCost + right.wcost
            insert(FullPathState(node: right, previous: state, cost: cost), into: right)
          }
        }
      }
    }

    let eosStates = statesByNode[ObjectIdentifier(lattice.eos)] ?? []
    var result: [ConversionPath] = []
    for state in eosStates {
      var nodes: [LatticeNode] = []
      var cursor: FullPathState? = state.previous
      while let current = cursor {
        if current.node.kind == .bos { break }
        if current.node.kind != .eos { nodes.append(current.node) }
        cursor = current.previous
      }
      nodes.reverse()
      guard !nodes.isEmpty else { continue }
      let candidate = PathCandidate(
        nodes: nodes, cost: state.cost, structureCost: 0, dictionary: dictionary)
      let text = candidate.text
      guard !text.isEmpty, seenTexts.insert(text).inserted else { continue }
      result.append(ConversionPath(text: text, nodes: nodes, cost: state.cost))
      if result.count >= keep { break }
    }
    return result
  }

  /// Splits a complete conversion path into bunsetsu-sized pieces, using the
  /// same segmenter boundaries as `convert`.
  func segmentBreakdown(of path: ConversionPath) -> [(length: Int, text: String)] {
    guard let dictionary = dictionary, !path.nodes.isEmpty else { return [] }
    var result: [(length: Int, text: String)] = []
    var groupStart = 0
    func append(_ end: Int) {
      let nodes = Array(path.nodes[groupStart..<end])
      guard let start = nodes.first, let finish = nodes.last else { return }
      let text = PathCandidate(
        nodes: nodes, cost: 0, structureCost: 0, dictionary: dictionary).text
      result.append((length: finish.end - start.begin, text: text))
    }
    for index in 1..<path.nodes.count {
      let previous = path.nodes[index - 1]
      let current = path.nodes[index]
      if dictionary.isBoundary(rid: previous.rid, lid: current.lid) {
        append(index)
        groupStart = index
      }
    }
    append(path.nodes.count)
    return result
  }

  /// Converts `reading` as a whole, for suggestions while typing.
  func convertWhole(_ reading: String, limit: Int) -> [(text: String, cost: Int)] {
    let scalars = Array(reading.unicodeScalars)
    guard !scalars.isEmpty, let dictionary = dictionary else { return [] }
    let lattice = makeLattice(scalars, dictionary: dictionary, fixedEnds: [])
    let generator = NBestGenerator(
      lattice: lattice, dictionary: dictionary, transition: transitionCost)
    return generator.candidates(
      begin: lattice.bos, end: lattice.eos, mode: .onlyEdge, limit: limit
    ).map { ($0.text, $0.cost) }
  }

  private static func string(_ scalars: ArraySlice<Unicode.Scalar>) -> String {
    var result = String.UnicodeScalarView()
    result.append(contentsOf: scalars)
    return String(result)
  }

  /// Moves the preferred candidate of each bunsetsu to the top. Only the
  /// content word may differ from the current one.
  private func applyLearning(_ segments: inout [[PathCandidate]], after previous: String?) {
    guard let learning = learning else { return }
    var previous = previous
    for index in segments.indices {
      guard let top = segments[index].first else {
        previous = nil
        continue
      }
      var best: (index: Int, score: Double) = (0, 0)
      for (candidateIndex, candidate) in segments[index].enumerated()
      where candidate.functionalKey == top.functionalKey
        && candidate.functionalValue == top.functionalValue
      {
        let score = learning.preference(
          reading: candidate.contentKey, surface: candidate.contentValue, after: previous)
        if score > best.score { best = (candidateIndex, score) }
      }
      if best.index > 0 {
        segments[index].insert(segments[index].remove(at: best.index), at: 0)
      }
      previous = segments[index][0].contentValue
    }
  }

  private func widthVariants(_ text: String) -> [String] {
    return learning?.widthVariants(text) ?? Kana.widthVariants(text)
  }

  private func kanaCandidates(_ reading: String) -> [ConversionCandidate] {
    let text = Kana.toFullwidthASCII(reading)
    let katakana = Kana.toKatakana(text)
    return (widthVariants(text) + (text == katakana ? [] : [katakana])).map {
      let word = LearnedWord(reading: reading, surface: $0, isCustom: true)
      return ConversionCandidate(text: $0, hint: word)
    }
  }

  /// Deduplicates by displayed text and adds Mozc's kana fallbacks
  /// (ImmutableConverter::InsertDummyCandidates).
  private func finalize(
    _ paths: [PathCandidate], reading: String, isWholeInput: Bool,
    after previous: String?
  ) -> [ConversionCandidate] {
    var result = paths.flatMap { candidates(for: $0) }
    if let top = paths.first, !top.functionalKey.isEmpty,
      ScriptType.of(top.contentKey) == .hiragana
    {
      let katakana = Kana.toKatakana(top.contentKey)
      let word = LearnedWord(reading: top.contentKey, surface: katakana, isCustom: true)
      result.append(
        ConversionCandidate(
          text: Kana.toFullwidthASCII(katakana + top.functionalValue),
          hint: word))
    }
    result += kanaCandidates(reading)
    if ScriptType.of(reading) == .alphabet {
      result += EnglishVariants.of(Kana.toHalfwidthASCII(reading)).map {
        ConversionCandidate(text: $0, hint: nil)
      }
    }
    result += (kanji?.lookup(reading) ?? []).map {
      ConversionCandidate(text: $0, hint: LearnedWord(reading: reading, surface: $0))
    }
    var seen: Set<String> = []
    result = result.filter { !$0.text.isEmpty && seen.insert($0.text).inserted }

    // A symbol chosen for a word like "ほし" is not learned: it must not replace
    // the word in sentences.
    symbols?.insert(into: &result, reading: reading, text: \.text) {
      ConversionCandidate(text: $0, hint: nil, note: $1)
    }
    let key = Kana.toHalfwidthASCII(reading)
    seen = []
    result = result.filter {
      userDictionary?.isSuppressed(reading: key, surface: $0.text) != true
        && seen.insert($0.text).inserted
    }
    let isSymbols = ScriptType.isSymbols(key)
    result = result.map {
      var candidate = $0
      if candidate.note == nil { candidate.note = kanji?.note(for: candidate.text) }
      guard isSymbols else { return candidate }
      return ConversionCandidate(
        text: candidate.text,
        hint: LearnedWord(reading: key, surface: candidate.text, isCustom: true),
        note: candidate.note)
    }
    // Replacing every "・" of a sentence because of one choice would be too much.
    if isWholeInput || (isSymbols && key.unicodeScalars.count > 1) {
      moveLearnedFirst(&result, reading: key, after: previous)
    }
    return result
  }

  /// The texts to show for a path of the lattice.
  private func candidates(for path: PathCandidate) -> [ConversionCandidate] {
    let word = path.learnedWord
    let suffix = Kana.toFullwidthASCII(path.functionalValue)
    var result: [ConversionCandidate]
    if ScriptType.of(word.reading) == .hiragana
      && ScriptType.isEnglishTransliteration(word.surface)
    {
      // English for kana is spelled as in the dictionary, in half width.
      result = [ConversionCandidate(text: word.surface + suffix, hint: word)]
      let isAcronym =
        dictionary?.hasPosFlag(path.lid, .uniqueNoun) == true
        && word.surface == word.surface.uppercased()
      for variant in isAcronym ? [] : EnglishVariants.of(word.surface) {
        result.append(
          ConversionCandidate(
            text: variant + suffix,
            hint: LearnedWord(reading: word.reading, surface: variant, isCustom: true)))
      }
      result.append(
        ConversionCandidate(text: Kana.toFullwidthASCII(word.surface) + suffix, hint: word))
      return result
    }
    let isUserText = path.nodes.contains(where: \.isUserWord)
    result = (isUserText ? [path.text] : widthVariants(path.text)).map {
      ConversionCandidate(text: $0, hint: word)
    }
    if let variant = kanji?.variant(of: word) {
      result.append(
        ConversionCandidate(
          text: variant.surface + suffix,
          hint: LearnedWord(reading: word.reading, surface: variant.surface, isCustom: true),
          note: variant.note))
    }
    return result
  }

  /// Moves the candidate the user prefers for exactly this input to the top. It
  /// may be a symbol or kanji that is not in the dictionary.
  private func moveLearnedFirst(
    _ candidates: inout [ConversionCandidate], reading: String, after previous: String?
  ) {
    guard let learning = learning else { return }
    let scores = candidates.map { candidate -> Double in
      guard candidate.hint?.reading == reading, candidate.hint?.surface == candidate.text else {
        return 0
      }
      return learning.preference(reading: reading, surface: candidate.text, after: previous)
    }
    if let best = scores.max(), best > 0, let index = scores.firstIndex(of: best), index > 0 {
      candidates.insert(candidates.remove(at: index), at: 0)
    }
  }

  func transitionCost(rid: UInt16, lid: UInt16) -> Int {
    guard let dictionary = dictionary else { return 0 }
    let cost = dictionary.transitionCost(rid: rid, lid: lid)
    if dictionary.isContentWordWithConjugation(lid: lid)
      && dictionary.isContentNounOrPronoun(rid: rid)
    {
      return max(0, cost - Self.particleOmissionBonus)
    }
    return cost
  }

  // MARK: - Lattice construction

  private func makeLattice(
    _ typed: [Unicode.Scalar], dictionary: Dictionary, fixedEnds: [Int]
  ) -> Lattice {
    userDictionary?.reloadIfNeeded()
    // Dictionary readings use half-width ASCII.
    let scalars = typed.map { Kana.toHalfwidthASCII(String($0)).unicodeScalars.first! }
    let count = scalars.count
    var utf8: [UInt8] = []
    var offsets = [0]  // scalar offset -> byte offset
    var scalarAtByte = [0: 0]
    for (index, scalar) in scalars.enumerated() {
      utf8.append(contentsOf: String(scalar).utf8)
      offsets.append(utf8.count)
      scalarAtByte[utf8.count] = index + 1
    }
    func key(_ begin: Int, _ end: Int) -> String {
      return String(decoding: utf8[offsets[begin]..<offsets[end]], as: UTF8.self)
    }

    let lattice = Lattice(length: count)
    func add(
      _ begin: Int, _ end: Int, _ value: String, _ lid: UInt16, _ rid: UInt16, _ cost: Int,
      isUserWord: Bool = false
    ) {
      // Words never cross a boundary chosen by the user.
      if fixedEnds.contains(where: { begin < $0 && $0 < end }) { return }
      let reading = key(begin, end)
      if userDictionary?.isSuppressed(reading: reading, surface: value) == true { return }
      var wcost = cost
      if begin == 0 { wcost += dictionary.prefixPenalty(lid: lid) }
      if end == count { wcost += dictionary.suffixPenalty(rid: rid) }
      lattice.insert(
        LatticeNode(
          begin: begin, end: end, key: reading, value: value, lid: lid, rid: rid,
          wcost: wcost, isUserWord: isUserWord))
    }

    // Like Mozc, trust the reading once the user has resized segments.
    let corrector = fixedEnds.isEmpty ? KeyCorrector(key: key(0, count)) : nil

    for begin in 0..<count where !lattice.endNodes[begin].isEmpty {
      let maxEnd = min(count, begin + Self.maxKeyScalars)
      for end in (begin + 1)...maxEnd {
        for entry in dictionary.lookup(key: Array(utf8[offsets[begin]..<offsets[end]])) {
          add(begin, end, entry.surface, entry.lid, entry.rid, entry.cost)
        }
        for token in userDictionary?.lookup(reading: key(begin, end)) ?? [] {
          add(begin, end, token.surface, token.posID, token.posID, token.cost, isUserWord: true)
        }
      }

      if let corrector = corrector,
        let prefix = corrector.correctedPrefix(originalKeyBytePos: offsets[begin])
      {
        var corrected: [UInt8] = []
        for scalar in prefix.unicodeScalars.prefix(Self.maxKeyScalars) {
          corrected.append(contentsOf: String(scalar).utf8)
          guard
            let length = corrector.originalOffset(
              originalKeyBytePos: offsets[begin], newKeyOffsetBytes: corrected.count),
            length > 0, let end = scalarAtByte[offsets[begin] + length]
          else { continue }
          let entries = dictionary.lookup(key: corrected)
          if entries.isEmpty { continue }
          let penalty = KeyCorrector.correctedCostPenalty(key(begin, end))
          for entry in entries {
            add(begin, end, entry.surface, entry.lid, entry.rid, entry.cost + penalty)
          }
        }
      }

      addCharacterTypeNodes(scalars, at: begin) { add($0, $1, $2, $3, $4, $5, isUserWord: $6) }
      if learning != nil {
        for end in (begin + 1)...maxEnd {
          applyLearnedWords(
            lattice, begin: begin, end: end, reading: key(begin, end), fixedEnds: fixedEnds)
        }
      }
    }
    lattice.viterbi(transition: transitionCost)
    return lattice
  }

  private func isContent(_ node: LatticeNode) -> Bool {
    return dictionary?.hasPosFlag(node.lid, .functional) != true
  }

  /// Makes corrected words cheaper than every other word with the same reading.
  /// The discount is relative to the cheapest one, so that a rare word does not
  /// distort the rest of the sentence.
  private func applyLearnedWords(
    _ lattice: Lattice, begin: Int, end: Int, reading: String, fixedEnds: [Int]
  ) {
    guard let learned = learning?.correctedWords(reading: reading), !learned.isEmpty,
      !fixedEnds.contains(where: { begin < $0 && $0 < end })
    else { return }
    let rivals = lattice.beginNodes[begin].filter { $0.end == end && isContent($0) }
    let base = min(rivals.map(\.wcost).min() ?? Int.max, 5000)
    for (word, bonus) in learned {
      let nodes = rivals.filter { $0.value == word.surface }
      for node in nodes {
        node.wcost = min(node.wcost, base - bonus)
      }
      if nodes.isEmpty && word.isCustom
        && userDictionary?.isSuppressed(reading: reading, surface: word.surface) != true
      {
        lattice.insert(
          LatticeNode(
            begin: begin, end: end, key: reading, value: word.surface, lid: Self.unknownId,
            rid: Self.unknownId, wcost: base - bonus))
      }
    }
  }

  /// ImmutableConverter::AddCharacterTypeBasedNodes
  private func addCharacterTypeNodes(
    _ scalars: [Unicode.Scalar], at begin: Int,
    add: (Int, Int, String, UInt16, UInt16, Int, Bool) -> Void
  ) {
    let type = ScriptType.of(scalars[begin])
    let single = String(scalars[begin])
    if type == .number {
      add(begin, begin + 1, single, Self.numberId, Self.numberId, Self.numberCost, false)
      return
    }
    add(begin, begin + 1, single, Self.unknownId, Self.unknownId, Self.maxCost, false)
    guard type == .alphabet || type == .katakana else { return }
    let isHalfWidth = { (scalar: Unicode.Scalar) in
      scalar.value < 0x80 || (0xFF61...0xFF9F).contains(scalar.value)
    }
    var end = begin + 1
    while end < scalars.count, ScriptType.of(scalars[end]) == type,
      isHalfWidth(scalars[end]) == isHalfWidth(scalars[begin])
    {
      end += 1
    }
    if end > begin + 1 {
      add(
        begin, end, Self.string(scalars[begin..<end]), Self.unknownId, Self.unknownId,
        Self.maxCost / 2, false)
    }
  }
}
