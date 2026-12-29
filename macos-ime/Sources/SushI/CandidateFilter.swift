// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Foundation

/// One n-best path between two fixed lattice nodes.
struct PathCandidate {
  let nodes: [LatticeNode]
  let cost: Int
  /// Sum of the transition costs inside the candidate.
  let structureCost: Int
  let value: String
  let contentKey: String
  let contentValue: String

  var lid: UInt16 { nodes[0].lid }
  var rid: UInt16 { nodes[nodes.count - 1].rid }
  var functionalKey: String {
    nodes.map(\.key).joined().droppingUTF8Prefix(contentKey.utf8.count)
  }
  var functionalValue: String { value.droppingUTF8Prefix(contentValue.utf8.count) }

  /// Text shown to the user. Like Mozc's default character form, ASCII becomes
  /// full-width, except in user words, which stay exactly as registered.
  var text: String {
    nodes.map { $0.isUserWord ? $0.value : Kana.toFullwidthASCII($0.value) }.joined()
  }

  var learnedWord: LearnedWord {
    return LearnedWord(reading: contentKey, surface: contentValue)
  }

  init(nodes: [LatticeNode], cost: Int, structureCost: Int, dictionary: Dictionary) {
    self.nodes = nodes
    self.cost = cost
    self.structureCost = structureCost
    var contentKey = ""
    var contentValue = ""
    for node in nodes {
      if dictionary.hasPosFlag(node.lid, .functional) { break }
      contentKey += node.key
      contentValue += node.value
    }
    self.value = nodes.map(\.value).joined()
    if contentKey.isEmpty || contentValue.isEmpty {
      contentKey = nodes.map(\.key).joined()
      contentValue = value
    }
    self.contentKey = contentKey
    self.contentValue = contentValue
  }
}

extension String {
  fileprivate func droppingUTF8Prefix(_ count: Int) -> String {
    return String(decoding: utf8.dropFirst(count), as: UTF8.self)
  }
}

/// Port of Mozc's converter/candidate_filter.cc for normal conversion.
struct CandidateFilter {
  enum Result { case good, bad, stop }

  private struct CandidateID: Hashable {
    let value: String
    let lid: UInt16
    let rid: UInt16
  }

  private static let weakCompoundThreshold = 10
  private static let maxCandidates = 200
  private static let minCost = 100
  private static let costOffset = 6907
  private static let structureCostOffset = 3453
  private static let minStructureCostOffset = 1151
  private static let stopEnumerationSize = 30

  private let dictionary: Dictionary
  private var seen: Set<CandidateID> = []
  private var top: PathCandidate?

  init(dictionary: Dictionary) {
    self.dictionary = dictionary
  }

  mutating func filter(_ candidate: PathCandidate, topNodes: [LatticeNode]) -> Result {
    let result = check(candidate, topNodes: topNodes)
    if result == .good { seen.insert(id(candidate)) }
    return result
  }

  private func id(_ candidate: PathCandidate) -> CandidateID {
    return CandidateID(value: candidate.value, lid: candidate.lid, rid: candidate.rid)
  }

  private func has(_ id: UInt16, _ flag: Dictionary.PosFlag) -> Bool {
    return dictionary.hasPosFlag(id, flag)
  }

  private mutating func check(_ candidate: PathCandidate, topNodes: [LatticeNode]) -> Result {
    let nodes = candidate.nodes
    let isTop = top == nil || seen.isEmpty
    if isTop { top = candidate }
    let top = self.top!

    // Abbreviations and general symbols must stand alone.
    func isIsolated(_ node: LatticeNode) -> Bool {
      return has(node.lid, .isolatedWord) || has(node.lid, .generalSymbol)
    }
    if nodes.count > 1 && nodes.contains(where: isIsolated) { return .bad }
    if isIsolated(nodes[0])
      && (nodes[0].prev?.kind == .normal || nodes[0].next?.kind == .normal)
    {
      return .bad
    }

    if nodes.contains(where: \.isUserWord) { return .good }
    if seen.count + 1 >= Self.maxCandidates { return .stop }
    if seen.contains(id(candidate)) { return .bad }
    if hasInvalidVerbConnection(nodes) { return .bad }
    if nodes.count == 1 || candidate.value.unicodeScalars.count == 1 { return .good }

    // Prefix + content words that do not go together, e.g. "お危機します".
    let isNoisy = isNoisyWeakCompound(nodes)
    if isNoisy && !seen.isEmpty { return .bad }
    if isConnectedWeakCompound(nodes) && seen.count >= Self.weakCompoundThreshold {
      return .bad
    }

    if !isNoisy {
      if top.structureCost == 0 && candidate.lid == top.lid && candidate.rid == top.rid {
        return .good
      }
      // "好かっ|たり" vs "良かっ|たり"
      if !isTop && top.contentValue != top.value
        && ScriptType.of(top.functionalValue) == .hiragana
        && top.functionalValue == candidate.functionalValue
      {
        return .good
      }
    }

    // A katakana-to-English word may only start a candidate and must be
    // followed by functional words.
    func isEnglish(_ node: LatticeNode) -> Bool {
      return ScriptType.of(node.key) == .hiragana
        && ScriptType.isEnglishTransliteration(node.value)
    }
    let startsWithEnglish = isEnglish(nodes[0])
    for node in nodes.dropFirst() {
      if isEnglish(node) { return .bad }
      if startsWithEnglish && !has(node.lid, .functional) { return .bad }
    }

    let topCost = max(Self.minCost, top.cost)
    let topStructureCost = max(Self.minCost, top.structureCost)

    let isTopCompound = topNodes.count == 1 && topNodes[0].lid != topNodes[0].rid
    if isTopCompound && seen.count < 3 && candidate.cost < topCost + 2302
      && candidate.structureCost < 6907
    {
      return .good
    }

    // Personal names are kept however minor they are.
    let isName = has(candidate.lid, .lastName) || has(candidate.lid, .firstName)
    if !isName && topCost + Self.costOffset < candidate.cost
      && topStructureCost + Self.minStructureCostOffset < candidate.structureCost
    {
      return seen.count < Self.stopEnumerationSize ? .bad : .stop
    }
    if max(topStructureCost, Self.minStructureCostOffset) + Self.structureCostOffset
      < candidate.structureCost
    {
      return .bad
    }
    return hasMultipleNumbers(nodes) ? .bad : .good
  }

  /// "書い|ます", "買い|て"
  private func hasInvalidVerbConnection(_ nodes: [LatticeNode]) -> Bool {
    guard ScriptType.of(nodes[0].value) != .hiragana else { return false }
    func isInvalid(_ verb: UInt16, _ suffix: UInt16) -> Bool {
      if has(verb, .kagyoTaConnectionVerb) && has(suffix, .verbSuffix)
        && !has(suffix, .teSuffix)
      {
        return true
      }
      return has(verb, .wagyoRenyoConnectionVerb) && has(suffix, .teSuffix)
    }
    if nodes.count >= 2 && isInvalid(nodes[0].rid, nodes[1].lid) { return true }
    return nodes[0].lid != nodes[0].rid && isInvalid(nodes[0].lid, nodes[0].rid)
  }

  private func isNoisyWeakCompound(_ nodes: [LatticeNode]) -> Bool {
    guard nodes.count > 1, nodes[0].lid == nodes[0].rid else { return false }
    if has(nodes[0].lid, .weakCompoundFillerPrefix) { return true }
    if nodes[1].lid != nodes[1].rid
      && !(has(nodes[0].rid, .contentNoun)
        && has(nodes[1].lid, .acceptableParticleAtBeginOfSegment))
    {
      return true
    }
    return
      (has(nodes[0].lid, .weakCompoundNounPrefix)
      && !has(nodes[1].lid, .weakCompoundNounSuffix))
      || (has(nodes[0].lid, .weakCompoundVerbPrefix)
        && !has(nodes[1].lid, .weakCompoundVerbSuffix))
  }

  private func isConnectedWeakCompound(_ nodes: [LatticeNode]) -> Bool {
    guard nodes.count > 1, nodes[0].lid == nodes[0].rid, nodes[1].lid == nodes[1].rid
    else { return false }
    return
      (has(nodes[0].lid, .weakCompoundNounPrefix)
      && has(nodes[1].lid, .weakCompoundNounSuffix))
      || (has(nodes[0].lid, .weakCompoundVerbPrefix)
        && has(nodes[1].lid, .weakCompoundVerbSuffix))
  }

  private static let kanjiNumbers = Set("〇零一二三四五六七八九十百千万億兆京壱弐参拾".unicodeScalars)

  /// "2|十三重"
  private func hasMultipleNumbers(_ nodes: [LatticeNode]) -> Bool {
    var count = 0
    var prevLid: UInt16 = 0
    for node in nodes {
      if ScriptType.of(node.key) == .number { continue }
      if let first = node.value.unicodeScalars.first, prevLid != node.lid,
        ScriptType.of(first) == .number || Self.kanjiNumbers.contains(first)
      {
        count += 1
      }
      prevLid = node.lid
    }
    return count >= 2
  }
}
