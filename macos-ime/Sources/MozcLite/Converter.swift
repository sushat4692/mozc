import Foundation

/// A bunsetsu and its conversion candidates.
struct ConversionSegment {
  let reading: String
  let candidates: [String]
}

/// Kana-kanji converter ported from Mozc's ImmutableConverter: builds a word
/// lattice, finds the best path, splits it into bunsetsu with the segmenter
/// rules and lists filtered n-best candidates for each of them.
final class Converter {
  let dictionary: Dictionary?
  let userDictionary: UserDictionary?
  private let collocations: CollocationRewriter?

  private static let maxKeyScalars = 24
  private static let maxCandidates = 200
  private static let maxCost = 32767
  private static let numberCost = 3000
  private static let particleOmissionBonus = 1000
  private static let unknownId: UInt16 = 1841  // 名詞,サ変接続
  private static let numberId: UInt16 = 2044  // 名詞,数,アラビア数字

  init(
    dictionary: Dictionary?, userDictionary: UserDictionary? = nil,
    collocations: CollocationRewriter? = nil
  ) {
    self.collocations = collocations
    self.dictionary = dictionary
    self.userDictionary = userDictionary
  }

  /// Converts `reading` into bunsetsu segments.
  ///
  /// `fixedLengths` are the lengths (in Unicode scalars) of the leading
  /// segments whose boundaries the user chose. The rest is split automatically.
  func convert(_ reading: String, fixedLengths: [Int] = []) -> [ConversionSegment] {
    let scalars = Array(reading.unicodeScalars)
    guard !scalars.isEmpty else { return [] }
    guard let dictionary = dictionary else {
      return [ConversionSegment(reading: reading, candidates: kanaCandidates(reading))]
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
    collocations?.rewrite(&paths, dictionary: dictionary)
    return zip(readings, paths).map {
      ConversionSegment(reading: $0, candidates: finalize($1, reading: $0))
    }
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

  private func kanaCandidates(_ reading: String) -> [String] {
    let text = Kana.toFullwidthASCII(reading)
    let katakana = Kana.toKatakana(text)
    return Kana.widthVariants(text) + (text == katakana ? [] : [katakana])
  }

  /// Deduplicates by displayed text and adds Mozc's kana fallbacks
  /// (ImmutableConverter::InsertDummyCandidates).
  private func finalize(_ paths: [PathCandidate], reading: String) -> [String] {
    var seen: Set<String> = []
    var result = paths.flatMap {
      $0.nodes.contains(where: \.isUserWord) ? [$0.text] : Kana.widthVariants($0.text)
    }
    if let top = paths.first, !top.functionalKey.isEmpty,
      ScriptType.of(top.contentKey) == .hiragana
    {
      result.append(
        Kana.toFullwidthASCII(Kana.toKatakana(top.contentKey) + top.functionalValue))
    }
    result += kanaCandidates(reading)
    return result.filter { !$0.isEmpty && seen.insert($0).inserted }
  }

  private func transitionCost(rid: UInt16, lid: UInt16) -> Int {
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
    }
    lattice.viterbi(transition: transitionCost)
    return lattice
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
