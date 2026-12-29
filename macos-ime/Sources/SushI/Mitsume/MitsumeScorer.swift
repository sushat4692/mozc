// Copyright 2026 the SushI authors
// Portions derived from mitsume-engine (Apache-2.0).
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Accelerate
import Darwin
import Foundation

/// Candidate scoring used by the input controller (fakeable in tests).
protocol MitsumeScoring: AnyObject {
  func scores(context: String, candidates: [String]) throws -> [Float]
}

/// Forward-only CharLM scoring for mitsume-v1-nano.
///
/// A candidate is scored as sum(log P(candidate chars + EOS | prefix)), where
/// prefix is `<BOS> + context (up to max_context) + <SEP>`. The prefix K/V is
/// computed once per context and reused for every candidate.
final class MitsumeScorer: MitsumeScoring {
  private struct LayerCache {
    var keys: [Float]
    var values: [Float]
  }

  private struct PrefixCache {
    let length: Int
    let lastNorm: [Float]
    let layers: [LayerCache]
  }

  let model: MitsumeModel
  private let ropeCos: [Float]
  private let ropeSin: [Float]
  private static let maxRopePositions = 1024

  init(directory: URL) throws {
    model = try MitsumeModel(directory: directory)
    let half = model.headDim / 2
    var cos = [Float](repeating: 0, count: Self.maxRopePositions * half)
    var sin = [Float](repeating: 0, count: Self.maxRopePositions * half)
    for i in 0..<half {
      let freq = pow(10000.0, -2.0 * Double(i) / Double(model.headDim))
      for p in 0..<Self.maxRopePositions {
        let angle = Double(p) * freq
        cos[p * half + i] = Float(cos_f(angle))
        sin[p * half + i] = Float(sin_f(angle))
      }
    }
    ropeCos = cos
    ropeSin = sin
  }

  static func hasModel(resources: URL) -> Bool {
    let dir = resources.appendingPathComponent("Mitsume", isDirectory: true)
    return FileManager.default.fileExists(atPath: dir.appendingPathComponent("config.json").path)
      && FileManager.default.fileExists(atPath: dir.appendingPathComponent("vocab.json").path)
      && FileManager.default.fileExists(
        atPath: dir.appendingPathComponent("model.safetensors").path)
  }

  convenience init?(resources: URL) {
    let directory = resources.appendingPathComponent("Mitsume", isDirectory: true)
    guard Self.hasModel(resources: resources) else { return nil }
    do {
      try self.init(directory: directory)
    } catch {
      return nil
    }
  }

  /// Scores each candidate with the same left context. Scores are log
  /// probabilities (higher is better); an empty candidate list returns [].
  func scores(context: String, candidates: [String]) throws -> [Float] {
    guard !candidates.isEmpty else { return [] }
    let prefix = prefixTokens(context: context)
    let cache = forwardPrefix(prefix)
    return candidates.map { candidate in
      scoreCandidate(model.vocab.encode(candidate), cache: cache)
    }
  }

  private func prefixTokens(context: String) -> [Int32] {
    let scalars = Array(context.unicodeScalars)
    let tail = scalars.suffix(max(0, model.maxContext))
    var ids: [Int32] = []
    ids.reserveCapacity(tail.count + 2)
    ids.append(MitsumeVocabulary.bos)
    for scalar in tail { ids.append(model.vocab.id(scalar)) }
    ids.append(MitsumeVocabulary.sep)
    return ids
  }

  private func forwardPrefix(_ tokens: [Int32]) -> PrefixCache {
    let T = tokens.count
    let D = model.dim
    var x = [Float](repeating: 0, count: T * D)
    fillEmbeddings(tokens, into: &x)
    var layers: [LayerCache] = []
    layers.reserveCapacity(model.layers)
    for layer in 0..<model.layers {
      let norms = model.layerNorms[layer]
      let h = rmsNormRows(x, rows: T, weight: norms.ln1)
      let attention = model.attentions[model.layerAttention[layer]]
      var qkv = linear(h, rows: T, weight: attention.qkv, output: model.qkvDim)
      applyRoPE(&qkv, rows: T, start: 0)
      let (keys, values) = extractKV(qkv, rows: T)
      let attended = attentionOutput(
        qkv: qkv, rows: T, prefixKeys: nil, prefixValues: nil, prefixLength: 0,
        currentKeys: keys, currentValues: values)
      let projected = linear(attended, rows: T, weight: attention.proj, output: D)
      addInPlace(&x, projected)
      let ffn = model.ffns[model.layerFFN[layer]]
      let h2 = rmsNormRows(x, rows: T, weight: norms.ln2)
      let gate = linear(h2, rows: T, weight: ffn.gate, output: ffn.hidden)
      let up = linear(h2, rows: T, weight: ffn.up, output: ffn.hidden)
      var hidden = [Float](repeating: 0, count: T * ffn.hidden)
      for i in 0..<hidden.count {
        let g = gate[i]
        hidden[i] = (g / (1 + expf(-g))) * up[i]
      }
      let down = matmul(hidden, rows: T, inner: ffn.hidden, weight: ffn.down, output: D)
      addInPlace(&x, down)
      layers.append(LayerCache(keys: keys, values: values))
    }
    let normed = rmsNormRows(x, rows: T, weight: model.finalNorm)
    let last = Array(normed[((T - 1) * D)..<(T * D)])
    return PrefixCache(length: T, lastNorm: last, layers: layers)
  }

  private func scoreCandidate(_ tokens: [Int32], cache: PrefixCache) -> Float {
    let N = tokens.count
    let D = model.dim
    let P = cache.length
    let finalNorm: [Float]
    if N == 0 {
      finalNorm = []
    } else {
      var x = [Float](repeating: 0, count: N * D)
      fillEmbeddings(tokens, into: &x)
      for layer in 0..<model.layers {
        let norms = model.layerNorms[layer]
        let h = rmsNormRows(x, rows: N, weight: norms.ln1)
        let attention = model.attentions[model.layerAttention[layer]]
        var qkv = linear(h, rows: N, weight: attention.qkv, output: model.qkvDim)
        applyRoPE(&qkv, rows: N, start: P)
        let (keys, values) = extractKV(qkv, rows: N)
        let attended = attentionOutput(
          qkv: qkv, rows: N, prefixKeys: cache.layers[layer].keys,
          prefixValues: cache.layers[layer].values, prefixLength: P,
          currentKeys: keys, currentValues: values)
        let projected = linear(attended, rows: N, weight: attention.proj, output: D)
        addInPlace(&x, projected)
        let ffn = model.ffns[model.layerFFN[layer]]
        let h2 = rmsNormRows(x, rows: N, weight: norms.ln2)
        let gate = linear(h2, rows: N, weight: ffn.gate, output: ffn.hidden)
        let up = linear(h2, rows: N, weight: ffn.up, output: ffn.hidden)
        var hidden = [Float](repeating: 0, count: N * ffn.hidden)
        for i in 0..<hidden.count {
          let g = gate[i]
          hidden[i] = (g / (1 + expf(-g))) * up[i]
        }
        let down = matmul(hidden, rows: N, inner: ffn.hidden, weight: ffn.down, output: D)
        addInPlace(&x, down)
      }
      finalNorm = rmsNormRows(x, rows: N, weight: model.finalNorm)
    }

    let rows = N + 1
    var queries = [Float](repeating: 0, count: rows * D)
    queries.replaceSubrange(0..<D, with: cache.lastNorm)
    if N > 0 { queries.replaceSubrange(D..<((N + 1) * D), with: finalNorm) }
    let logits = linear(queries, rows: rows, weight: model.embedding, output: model.vocabSize)

    var total: Float = 0
    for row in 0..<rows {
      let base = row * model.vocabSize
      var maximum = -Float.greatestFiniteMagnitude
      for v in 0..<model.vocabSize {
        let value = logits[base + v]
        if value > maximum { maximum = value }
      }
      var sum: Float = 0
      for v in 0..<model.vocabSize {
        sum += expf(logits[base + v] - maximum)
      }
      let logSumExp = maximum + logf(sum)
      let target = row < N ? Int(tokens[row]) : Int(MitsumeVocabulary.eos)
      total += logits[base + target] - logSumExp
    }
    return total
  }

  private func fillEmbeddings(_ tokens: [Int32], into x: inout [Float]) {
    let D = model.dim
    let E = model.embedding
    E.withUnsafeBufferPointer { ep in
      x.withUnsafeMutableBufferPointer { xp in
        for (i, token) in tokens.enumerated() {
          let source = ep.baseAddress! + Int(token) * D
          let destination = xp.baseAddress! + i * D
          memcpy(destination, source, D * MemoryLayout<Float>.size)
        }
      }
    }
  }

  private func rmsNormRows(_ x: [Float], rows: Int, weight: [Float]) -> [Float] {
    let D = model.dim
    var out = [Float](repeating: 0, count: rows * D)
    x.withUnsafeBufferPointer { xp in
      weight.withUnsafeBufferPointer { wp in
        out.withUnsafeMutableBufferPointer { op in
          for row in 0..<rows {
            let base = row * D
            var sum: Float = 0
            for d in 0..<D {
              let value = xp[base + d]
              sum += value * value
            }
            let scale = 1 / sqrtf(sum / Float(D) + 1e-6)
            for d in 0..<D {
              op[base + d] = xp[base + d] * scale * wp[d]
            }
          }
        }
      }
    }
    return out
  }

  /// x [rows, K] times weight^T [K, output], where weight is row-major [output, K].
  private func linear(_ x: [Float], rows: Int, weight: [Float], output: Int) -> [Float] {
    let inner = model.dim
    return matmul(x, rows: rows, inner: inner, weight: weight, output: output)
  }

  /// x [rows, inner] times weight^T [inner, output], weight row-major [output, inner].
  private func matmul(
    _ x: [Float], rows: Int, inner: Int, weight: [Float], output: Int
  ) -> [Float] {
    var result = [Float](repeating: 0, count: rows * output)
    x.withUnsafeBufferPointer { xp in
      weight.withUnsafeBufferPointer { wp in
        result.withUnsafeMutableBufferPointer { rp in
          cblas_sgemm(
            CblasRowMajor, CblasNoTrans, CblasTrans, Int32(rows), Int32(output),
            Int32(inner), 1, xp.baseAddress, Int32(inner), wp.baseAddress,
            Int32(inner), 0, rp.baseAddress, Int32(output))
        }
      }
    }
    return result
  }

  private func addInPlace(_ target: inout [Float], _ addend: [Float]) {
    for i in 0..<target.count { target[i] += addend[i] }
  }

  private func extractKV(_ qkv: [Float], rows: Int) -> (keys: [Float], values: [Float]) {
    let D = model.dim
    let kvDim = model.kvDim
    var keys = [Float](repeating: 0, count: rows * kvDim)
    var values = [Float](repeating: 0, count: rows * kvDim)
    qkv.withUnsafeBufferPointer { qp in
      keys.withUnsafeMutableBufferPointer { kp in
        values.withUnsafeMutableBufferPointer { vp in
          for row in 0..<rows {
            let base = row * model.qkvDim
            let kBase = base + D
            let vBase = base + D + kvDim
            memcpy(kp.baseAddress! + row * kvDim, qp.baseAddress! + kBase, kvDim * 4)
            memcpy(vp.baseAddress! + row * kvDim, qp.baseAddress! + vBase, kvDim * 4)
          }
        }
      }
    }
    return (keys, values)
  }

  private func applyRoPE(_ qkv: inout [Float], rows: Int, start: Int) {
    let D = model.dim
    let kvDim = model.kvDim
    let hd = model.headDim
    let half = hd / 2
    let heads = model.heads
    let kvHeads = model.kvHeads
    let qkvDim = model.qkvDim
    let cosTable = ropeCos
    let sinTable = ropeSin
    qkv.withUnsafeMutableBufferPointer { p in
      cosTable.withUnsafeBufferPointer { cp in
        sinTable.withUnsafeBufferPointer { sp in
          for row in 0..<rows {
            let pos = min(start + row, Self.maxRopePositions - 1)
            let ropeBase = pos * half
            let rowBase = row * qkvDim
            for h in 0..<heads {
              let base = rowBase + h * hd
              for i in 0..<half {
                let c = cp[ropeBase + i]
                let s = sp[ropeBase + i]
                let x0 = p[base + i]
                let x1 = p[base + i + half]
                p[base + i] = x0 * c - x1 * s
                p[base + i + half] = x0 * s + x1 * c
              }
            }
            for h in 0..<kvHeads {
              let base = rowBase + D + h * hd
              for i in 0..<half {
                let c = cp[ropeBase + i]
                let s = sp[ropeBase + i]
                let x0 = p[base + i]
                let x1 = p[base + i + half]
                p[base + i] = x0 * c - x1 * s
                p[base + i + half] = x0 * s + x1 * c
              }
            }
          }
        }
      }
    }
    _ = kvDim
  }

  private func attentionOutput(
    qkv: [Float], rows: Int, prefixKeys: [Float]?, prefixValues: [Float]?,
    prefixLength: Int, currentKeys: [Float], currentValues: [Float]
  ) -> [Float] {
    let D = model.dim
    let hd = model.headDim
    let kvDim = model.kvDim
    let heads = model.heads
    let groups = heads / model.kvHeads
    let scale = 1 / sqrtf(Float(hd))
    let maxKeys = prefixLength + rows
    var out = [Float](repeating: 0, count: rows * D)
    var scores = [Float](repeating: 0, count: maxKeys)
    let prefixK = prefixKeys ?? []
    let prefixV = prefixValues ?? []
    qkv.withUnsafeBufferPointer { qp in
      out.withUnsafeMutableBufferPointer { op in
        scores.withUnsafeMutableBufferPointer { sptr in
          currentKeys.withUnsafeBufferPointer { ckp in
            currentValues.withUnsafeBufferPointer { cvp in
              prefixK.withUnsafeBufferPointer { pkp in
                prefixV.withUnsafeBufferPointer { pvp in
                  for i in 0..<rows {
                    let qRow = i * model.qkvDim
                    let limit = prefixLength + i + 1
                    for h in 0..<heads {
                      let kvh = h / groups
                      let qBase = qRow + h * hd
                      let headOffset = kvh * hd
                      var maximum = -Float.greatestFiniteMagnitude
                      for j in 0..<limit {
                        var dot: Float = 0
                        if j < prefixLength {
                          let kBase = j * kvDim + headOffset
                          for d in 0..<hd {
                            dot += qp[qBase + d] * pkp[kBase + d]
                          }
                        } else {
                          let kBase = (j - prefixLength) * kvDim + headOffset
                          for d in 0..<hd {
                            dot += qp[qBase + d] * ckp[kBase + d]
                          }
                        }
                        let score = dot * scale
                        sptr[j] = score
                        if score > maximum { maximum = score }
                      }
                      var sum: Float = 0
                      for j in 0..<limit {
                        let e = expf(sptr[j] - maximum)
                        sptr[j] = e
                        sum += e
                      }
                      let inv = 1 / sum
                      let outBase = i * D + h * hd
                      for d in 0..<hd { op[outBase + d] = 0 }
                      for j in 0..<limit {
                        let weight = sptr[j] * inv
                        if j < prefixLength {
                          let vBase = j * kvDim + headOffset
                          for d in 0..<hd {
                            op[outBase + d] += weight * pvp[vBase + d]
                          }
                        } else {
                          let vBase = (j - prefixLength) * kvDim + headOffset
                          for d in 0..<hd {
                            op[outBase + d] += weight * cvp[vBase + d]
                          }
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
    return out
  }
}

private func cos_f(_ x: Double) -> Double { return cos(x) }
private func sin_f(_ x: Double) -> Double { return sin(x) }
