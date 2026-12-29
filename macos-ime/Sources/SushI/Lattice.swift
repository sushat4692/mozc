// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Foundation

/// A word in the lattice. Positions are Unicode scalar offsets in the reading.
final class LatticeNode {
  enum Kind { case bos, eos, normal }

  let kind: Kind
  let begin: Int
  let end: Int
  let key: String
  let value: String
  let lid: UInt16
  let rid: UInt16
  let isUserWord: Bool
  var wcost: Int
  /// Best path cost from BOS up to and including this node.
  var cost = 0
  unowned(unsafe) var prev: LatticeNode?
  /// Set only for nodes on the best path.
  unowned(unsafe) var next: LatticeNode?

  init(
    kind: Kind = .normal, begin: Int, end: Int, key: String = "", value: String = "",
    lid: UInt16 = 0, rid: UInt16 = 0, wcost: Int = 0, isUserWord: Bool = false
  ) {
    self.kind = kind
    self.begin = begin
    self.end = end
    self.key = key
    self.value = value
    self.lid = lid
    self.rid = rid
    self.wcost = wcost
    self.isUserWord = isUserWord
  }
}

/// Owns every node; nodes reference each other without retaining.
final class Lattice {
  let length: Int
  let bos: LatticeNode
  let eos: LatticeNode
  private(set) var beginNodes: [[LatticeNode]]
  private(set) var endNodes: [[LatticeNode]]

  init(length: Int) {
    self.length = length
    bos = LatticeNode(kind: .bos, begin: 0, end: 0)
    eos = LatticeNode(kind: .eos, begin: length, end: length)
    beginNodes = Array(repeating: [], count: length + 1)
    endNodes = Array(repeating: [], count: length + 1)
    endNodes[0].append(bos)
    beginNodes[length].append(eos)
  }

  func insert(_ node: LatticeNode) {
    beginNodes[node.begin].append(node)
    endNodes[node.end].append(node)
  }

  /// Forward Viterbi. Afterwards every node has `cost` and `prev`, and the best
  /// path is linked through `next`.
  func viterbi(transition: (_ rid: UInt16, _ lid: UInt16) -> Int) {
    for position in 0...length {
      // Only the cheapest left node of each right id can win.
      var bestByRid: [UInt16: LatticeNode] = [:]
      var order: [UInt16] = []
      for left in endNodes[position] {
        if let current = bestByRid[left.rid] {
          if left.cost < current.cost { bestByRid[left.rid] = left }
        } else {
          bestByRid[left.rid] = left
          order.append(left.rid)
        }
      }
      let lefts = order.map { bestByRid[$0]! }
      var bestByLid: [UInt16: (node: LatticeNode, cost: Int)] = [:]
      for right in beginNodes[position] {
        let best: (node: LatticeNode, cost: Int)
        if let cached = bestByLid[right.lid] {
          best = cached
        } else {
          guard let first = lefts.first else { continue }
          var candidate = (node: first, cost: first.cost + transition(first.rid, right.lid))
          for left in lefts.dropFirst() {
            let cost = left.cost + transition(left.rid, right.lid)
            if cost < candidate.cost { candidate = (left, cost) }
          }
          bestByLid[right.lid] = candidate
          best = candidate
        }
        right.prev = best.node
        right.cost = best.cost + right.wcost
      }
    }
    var node = eos
    while let prev = node.prev {
      prev.next = node
      node = prev
    }
  }
}
