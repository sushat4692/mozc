// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Foundation

/// Port of Mozc's converter/nbest_generator.cc: backward A* between two nodes,
/// using the forward Viterbi costs as the exact heuristic.
struct NBestGenerator {
  enum BoundaryMode {
    /// Grammatical boundaries must match the segment edges exactly.
    case strict
    /// The user chose the edges; only forbid boundaries inside the segment.
    case onlyMid
    /// Treat the whole range as one segment.
    case onlyEdge
  }

  private static let costDiff = 3453
  private static let maxTrials = 500

  private final class Element {
    let node: LatticeNode
    let next: Element?
    let fx: Int
    let gx: Int
    let structureGx: Int
    init(node: LatticeNode, next: Element?, fx: Int, gx: Int, structureGx: Int) {
      self.node = node
      self.next = next
      self.fx = fx
      self.gx = gx
      self.structureGx = structureGx
    }
  }

  let lattice: Lattice
  let dictionary: Dictionary
  let transition: (_ rid: UInt16, _ lid: UInt16) -> Int

  /// Candidates strictly between `begin` and `end`, best first.
  func candidates(
    begin: LatticeNode, end: LatticeNode, mode: BoundaryMode, limit: Int
  ) -> [PathCandidate] {
    var results: [PathCandidate] = []
    var filter = CandidateFilter(dictionary: dictionary)

    // The Viterbi path always comes first.
    var topNodes: [LatticeNode] = []
    var innerWcost = 0
    var cursor = begin.next
    while let node = cursor, node !== end {
      if let last = topNodes.last {
        if isBetweenAlphabetKeys(last, node) { return [] }
        innerWcost += node.wcost
      }
      topNodes.append(node)
      cursor = node.next
    }
    guard let first = topNodes.first, let last = topNodes.last else { return [] }
    let top = PathCandidate(
      nodes: topNodes, cost: end.cost - end.wcost - begin.cost,
      structureCost: last.cost - first.cost - innerWcost, dictionary: dictionary)
    switch filter.filter(top, topNodes: topNodes) {
    case .good: results.append(top)
    case .stop: return results
    case .bad: break
    }

    var agenda = MinHeap<Element> { $0.fx < $1.fx }
    for node in lattice.beginNodes[end.begin] {
      if node === end
        || (node.lid != end.lid && abs(node.cost - end.cost) <= Self.costDiff
          && node.prev !== end.prev)
      {
        agenda.push(Element(node: node, next: nil, fx: node.cost, gx: 0, structureGx: 0))
      }
    }

    var trials = 0
    while results.count < limit, let element = agenda.pop() {
      // Mozc restarts the trial count for every candidate it returns.
      trials += 1
      if trials > Self.maxTrials { break }
      let right = element.node

      if right.end == begin.end {
        var nodes: [LatticeNode] = []
        var link = element.next
        while let current = link, let next = current.next {
          nodes.append(current.node)
          link = next
        }
        guard !nodes.isEmpty else { continue }
        let candidate = PathCandidate(
          nodes: nodes, cost: element.gx, structureCost: element.structureGx,
          dictionary: dictionary)
        switch filter.filter(candidate, topNodes: topNodes) {
        case .good:
          results.append(candidate)
          trials = 0
        case .stop: return results
        case .bad: break
        }
        continue
      }

      let isRightEdge = right.begin == end.begin
      let isLeftEdge = right.begin == begin.end
      let isEdge = isRightEdge || isLeftEdge
      var bestLeft: Element?

      for left in lattice.endNodes[right.begin] {
        if left.begin < begin.end && begin.end < left.end { continue }
        if isLeftEdge {
          if left.cost - begin.cost > Self.costDiff { continue }
          if left.rid == begin.rid && left !== begin { continue }
        }
        guard let penalty = boundaryPenalty(left, right, isEdge: isEdge, mode: mode)
        else { continue }

        let connection = transition(left.rid, right.lid)
        var costStep = connection
        var structureStep = 0
        if isRightEdge {
          costStep += right.cost - end.cost
        } else if isLeftEdge {
          costStep += right.wcost + left.cost - begin.cost
        } else {
          costStep += right.wcost
          structureStep = connection
        }
        let gx = element.gx + costStep + penalty
        let next = Element(
          node: left, next: element, fx: left.cost + gx, gx: gx,
          structureGx: element.structureGx + structureStep + penalty / 2)
        if !isLeftEdge {
          agenda.push(next)
        } else if bestLeft == nil || next.fx < bestLeft!.fx {
          bestLeft = next
        }
      }
      if let bestLeft = bestLeft { agenda.push(bestLeft) }
    }
    return results
  }

  /// Extra cost of joining the nodes, or nil when they must not be joined.
  private func boundaryPenalty(
    _ left: LatticeNode, _ right: LatticeNode, isEdge: Bool, mode: BoundaryMode
  ) -> Int? {
    if !isEdge && isBetweenAlphabetKeys(left, right) { return nil }
    let isBoundary =
      left.kind == .bos || right.kind == .eos
      || (mode != .onlyEdge && dictionary.isBoundary(rid: left.rid, lid: right.lid))
    if mode == .onlyMid && isEdge {
      return isBoundary ? 0 : 3453  // log prob of 1/1000
    }
    return isEdge == isBoundary ? 0 : nil
  }

  private func isBetweenAlphabetKeys(_ left: LatticeNode, _ right: LatticeNode) -> Bool {
    return ScriptType.isASCIIAlphabet(left.key.utf8.last)
      && ScriptType.isASCIIAlphabet(right.key.utf8.first)
  }
}

/// Binary heap that pops equal elements in insertion order.
struct MinHeap<Element> {
  private var items: [(element: Element, order: Int)] = []
  private var nextOrder = 0
  private let precedes: (Element, Element) -> Bool

  init(_ precedes: @escaping (Element, Element) -> Bool) {
    self.precedes = precedes
  }

  private func less(_ a: Int, _ b: Int) -> Bool {
    if precedes(items[a].element, items[b].element) { return true }
    if precedes(items[b].element, items[a].element) { return false }
    return items[a].order < items[b].order
  }

  mutating func push(_ element: Element) {
    items.append((element, nextOrder))
    nextOrder += 1
    var index = items.count - 1
    while index > 0 {
      let parent = (index - 1) / 2
      guard less(index, parent) else { break }
      items.swapAt(index, parent)
      index = parent
    }
  }

  mutating func pop() -> Element? {
    guard !items.isEmpty else { return nil }
    items.swapAt(0, items.count - 1)
    let result = items.removeLast().element
    var index = 0
    while true {
      var best = index
      for child in [index * 2 + 1, index * 2 + 2]
      where child < items.count && less(child, best) {
        best = child
      }
      if best == index { break }
      items.swapAt(index, best)
      index = best
    }
    return result
  }
}
