// Copyright 2026 the SushI authors
// Portions derived from mitsume-engine (Apache-2.0).
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Accelerate
import Darwin
import Foundation

enum MitsumeError: Error, CustomStringConvertible {
  case invalid(String)
  var description: String {
    switch self {
    case .invalid(let message): return message
    }
  }
}

/// The subset of config.json needed for Mitsume's CharLM.
struct MitsumeConfig: Decodable {
  struct LM: Decodable {
    let shared: CharLM?
    let fwd: CharLM?
    let rev: CharLM?
  }

  struct CharLM: Decodable {
    let name: String?
    let arch: String?
    let d_model: Int
    let layers: Int
    let heads: Int
    let kv_heads: Int?
    let ffn: Int
    let vocab_size: Int
    let max_context: Int
    let layer_map: [Int]?
    let attn_map: [Int]?
    let ffn_map: [Int]?
    let unique_ffn_dims: [Int]?
    let emb_cutoff: Int?
    let tail_dim: Int?
    let shared_bidir: Bool?
  }

  let model: String
  let lm: LM
}

/// Character vocabulary: 5 special IDs followed by vocab.json entries.
struct MitsumeVocabulary {
  static let pad: Int32 = 0
  static let unk: Int32 = 1
  static let bos: Int32 = 2
  static let sep: Int32 = 3
  static let eos: Int32 = 4

  let size: Int
  private let ids: [Unicode.Scalar: Int32]

  init(data: Data) throws {
    let entries: [String]
    do {
      entries = try JSONDecoder().decode([String].self, from: data)
    } catch {
      throw MitsumeError.invalid("vocab.json is not a list of strings")
    }
    var ids: [Unicode.Scalar: Int32] = [:]
    for (index, entry) in entries.enumerated() {
      let scalars = entry.unicodeScalars
      guard scalars.count == 1, let scalar = scalars.first else { continue }
      if ids[scalar] == nil { ids[scalar] = Int32(5 + index) }
    }
    self.ids = ids
    size = entries.count + 5
  }

  func id(_ scalar: Unicode.Scalar) -> Int32 {
    return ids[scalar] ?? Self.unk
  }

  func encode(_ text: String) -> [Int32] {
    return text.unicodeScalars.map { id($0) }
  }
}

/// Reader for the F16/F32 tensors in a safetensors file.
final class MitsumeSafetensors {
  struct Entry {
    let dtype: String
    let shape: [Int]
    let start: Int
    let end: Int
  }

  private static let f16Table: [Float] = (0..<65536).map {
    Float(Float16(bitPattern: UInt16($0)))
  }

  private let data: Data
  private let dataOffset: Int
  let entries: [String: Entry]

  init(url: URL) throws {
    let mapped: Data
    do {
      mapped = try Data(contentsOf: url, options: .mappedIfSafe)
    } catch {
      throw MitsumeError.invalid("cannot read \(url.path)")
    }
    guard mapped.count >= 8 else { throw MitsumeError.invalid("truncated safetensors") }
    var little: UInt64 = 0
    _ = withUnsafeMutableBytes(of: &little) { mapped.copyBytes(to: $0, from: 0..<8) }
    let headerLength = Int(UInt64(littleEndian: little))
    guard headerLength > 0, 8 + headerLength <= mapped.count else {
      throw MitsumeError.invalid("invalid safetensors header")
    }
    let headerData = mapped.subdata(in: 8..<(8 + headerLength))
    guard
      let header = try? JSONSerialization.jsonObject(with: headerData) as? [String: Any]
    else {
      throw MitsumeError.invalid("invalid safetensors JSON header")
    }
    var entries: [String: Entry] = [:]
    for (name, raw) in header where name != "__metadata__" {
      guard let info = raw as? [String: Any],
        let dtype = info["dtype"] as? String,
        let shape = info["shape"] as? [Int],
        let offsets = info["data_offsets"] as? [Int], offsets.count == 2,
        let start = offsets.first, let end = offsets.last
      else {
        throw MitsumeError.invalid("invalid safetensors metadata for \(name)")
      }
      entries[name] = Entry(
        dtype: dtype, shape: shape, start: 8 + headerLength + start,
        end: 8 + headerLength + end)
    }
    data = mapped
    dataOffset = 8 + headerLength
    self.entries = entries
  }

  func shape(of name: String) -> [Int]? { entries[name]?.shape }

  func floatArray(_ name: String) throws -> [Float] {
    guard let entry = entries[name] else {
      throw MitsumeError.invalid("missing tensor \(name)")
    }
    guard entry.start >= 0, entry.end <= data.count, entry.start <= entry.end else {
      throw MitsumeError.invalid("invalid tensor range for \(name)")
    }
    let count = entry.shape.reduce(1, *)
    switch entry.dtype {
    case "F32":
      guard entry.end - entry.start == count * 4 else {
        throw MitsumeError.invalid("invalid F32 tensor size for \(name)")
      }
      var result = [Float](repeating: 0, count: count)
      _ = result.withUnsafeMutableBytes { out in
        data.withUnsafeBytes { raw in
          memcpy(out.baseAddress!, raw.baseAddress!.advanced(by: entry.start), count * 4)
        }
      }
      return result
    case "F16":
      guard entry.end - entry.start == count * 2 else {
        throw MitsumeError.invalid("invalid F16 tensor size for \(name)")
      }
      var result = [Float](repeating: 0, count: count)
      let table = Self.f16Table
      data.withUnsafeBytes { raw in
        let p = raw.bindMemory(to: UInt8.self).baseAddress!.advanced(by: entry.start)
        result.withUnsafeMutableBufferPointer { out in
          for i in 0..<count {
            let bits = UInt16(p[2 * i]) | (UInt16(p[2 * i + 1]) << 8)
            out[i] = table[Int(bits)]
          }
        }
      }
      return result
    default:
      throw MitsumeError.invalid("unsupported tensor dtype \(entry.dtype) for \(name)")
    }
  }
}

struct MitsumeAttentionWeights {
  let qkv: [Float]      // [qkvDim, D]
  let proj: [Float]     // [D, D]
}

struct MitsumeFFNWeights {
  let hidden: Int
  let gate: [Float]     // [F, D]
  let up: [Float]       // [F, D]
  let down: [Float]     // [D, F]
}

struct MitsumeLayerNorms {
  let ln1: [Float]
  let ln2: [Float]
}

/// The forward-only CharLM weights for mitsume-v1-nano's lm.shared section.
final class MitsumeModel {
  let config: MitsumeConfig
  let lm: MitsumeConfig.CharLM
  let vocab: MitsumeVocabulary
  let dim: Int
  let layers: Int
  let heads: Int
  let kvHeads: Int
  let headDim: Int
  let qkvDim: Int
  let kvDim: Int
  let vocabSize: Int
  let maxContext: Int
  let embedding: [Float]  // [vocabSize, dim]
  let finalNorm: [Float]
  let layerNorms: [MitsumeLayerNorms]
  let attentions: [MitsumeAttentionWeights]
  let ffns: [MitsumeFFNWeights]
  let layerAttention: [Int]
  let layerFFN: [Int]

  init(directory: URL) throws {
    let configData = try Data(contentsOf: directory.appendingPathComponent("config.json"))
    let vocabData = try Data(contentsOf: directory.appendingPathComponent("vocab.json"))
    let safetensors = try MitsumeSafetensors(
      url: directory.appendingPathComponent("model.safetensors"))
    let config = try JSONDecoder().decode(MitsumeConfig.self, from: configData)
    guard let lm = config.lm.shared, config.lm.fwd == nil, config.lm.rev == nil else {
      throw MitsumeError.invalid("only a shared forward-only CharLM is supported")
    }
    guard lm.shared_bidir != true else {
      throw MitsumeError.invalid("reverse/shared bidirectional CharLM is not supported")
    }
    let vocab = try MitsumeVocabulary(data: vocabData)
    let dim = lm.d_model
    let layers = lm.layers
    let heads = lm.heads
    let kvHeads = lm.kv_heads ?? heads
    guard dim > 0, layers > 0, heads > 0, kvHeads > 0, dim % heads == 0,
      heads % kvHeads == 0
    else { throw MitsumeError.invalid("invalid CharLM dimensions") }
    let headDim = dim / heads
    let kvDim = kvHeads * headDim
    let qkvDim = (heads + 2 * kvHeads) * headDim
    let vocabSize = lm.vocab_size
    guard vocab.size == vocabSize else {
      throw MitsumeError.invalid(
        "vocab size mismatch: \(vocab.size) vs config \(vocabSize)")
    }

    // Expand the 2-band adaptive tied embedding to [vocab, dim].
    let embedding: [Float]
    if safetensors.entries["lm.shared.emb_head.weight"] != nil {
      let head = try safetensors.floatArray("lm.shared.emb_head.weight")
      let tail = try safetensors.floatArray("lm.shared.emb_tail.weight")
      let proj = try safetensors.floatArray("lm.shared.emb_tail_proj.weight")
      let cutoff = lm.emb_cutoff ?? (head.count / dim)
      let tailDim = lm.tail_dim ?? (proj.count / dim)
      let tailRows = vocabSize - cutoff
      guard cutoff > 0, tailRows >= 0, head.count == cutoff * dim,
        tailDim > 0, proj.count == dim * tailDim, tail.count == tailRows * tailDim
      else { throw MitsumeError.invalid("invalid adaptive embedding shapes") }
      var expanded = [Float](repeating: 0, count: vocabSize * dim)
      expanded.replaceSubrange(0..<(cutoff * dim), with: head)
      if tailRows > 0 {
        var tailOut = [Float](repeating: 0, count: tailRows * dim)
        tail.withUnsafeBufferPointer { tp in
          proj.withUnsafeBufferPointer { pp in
            tailOut.withUnsafeMutableBufferPointer { op in
              cblas_sgemm(
                CblasRowMajor, CblasNoTrans, CblasTrans,
                Int32(tailRows), Int32(dim), Int32(tailDim), 1, tp.baseAddress,
                Int32(tailDim), pp.baseAddress, Int32(tailDim), 0, op.baseAddress,
                Int32(dim))
            }
          }
        }
        expanded.replaceSubrange((cutoff * dim)..<(vocabSize * dim), with: tailOut)
      }
      embedding = expanded
    } else {
      embedding = try safetensors.floatArray("lm.shared.emb.weight")
      guard embedding.count == vocabSize * dim else {
        throw MitsumeError.invalid("invalid embedding shape")
      }
    }

    let finalNorm = try safetensors.floatArray("lm.shared.norm.weight")
    guard finalNorm.count == dim else { throw MitsumeError.invalid("invalid final norm") }
    let attnMap = lm.attn_map ?? Array(0..<layers)
    let ffnMap = lm.ffn_map ?? Array(0..<layers)
    guard attnMap.count >= layers, ffnMap.count >= layers else {
      throw MitsumeError.invalid("invalid layer maps")
    }
    let uniqueAttn = Array(Set(attnMap.prefix(layers))).sorted()
    let uniqueFFN = Array(Set(ffnMap.prefix(layers))).sorted()
    var attnIndex: [Int: Int] = [:]
    var ffnIndex: [Int: Int] = [:]
    var attentions: [MitsumeAttentionWeights] = []
    for index in uniqueAttn {
      let qkv = try safetensors.floatArray("lm.shared.attns.\(index).qkv.weight")
      let proj = try safetensors.floatArray("lm.shared.attns.\(index).proj.weight")
      guard qkv.count == qkvDim * dim, proj.count == dim * dim else {
        throw MitsumeError.invalid("invalid attention shapes at \(index)")
      }
      attnIndex[index] = attentions.count
      attentions.append(MitsumeAttentionWeights(qkv: qkv, proj: proj))
    }
    var ffns: [MitsumeFFNWeights] = []
    for index in uniqueFFN {
      let gate = try safetensors.floatArray("lm.shared.ffns.\(index).fc_gate.weight")
      let up = try safetensors.floatArray("lm.shared.ffns.\(index).fc_up.weight")
      let down = try safetensors.floatArray("lm.shared.ffns.\(index).fc_down.weight")
      guard gate.count % dim == 0 else {
        throw MitsumeError.invalid("invalid FFN shape at \(index)")
      }
      let hidden = gate.count / dim
      guard hidden > 0, up.count == hidden * dim, down.count == dim * hidden else {
        throw MitsumeError.invalid("invalid FFN shapes at \(index)")
      }
      ffnIndex[index] = ffns.count
      ffns.append(MitsumeFFNWeights(hidden: hidden, gate: gate, up: up, down: down))
    }
    var layerNorms: [MitsumeLayerNorms] = []
    for layer in 0..<layers {
      let ln1 = try safetensors.floatArray("lm.shared.layers.\(layer).ln1.weight")
      let ln2 = try safetensors.floatArray("lm.shared.layers.\(layer).ln2.weight")
      guard ln1.count == dim, ln2.count == dim else {
        throw MitsumeError.invalid("invalid layer norm at \(layer)")
      }
      layerNorms.append(MitsumeLayerNorms(ln1: ln1, ln2: ln2))
    }
    self.config = config
    self.lm = lm
    self.vocab = vocab
    self.dim = dim
    self.layers = layers
    self.heads = heads
    self.kvHeads = kvHeads
    self.headDim = headDim
    self.qkvDim = qkvDim
    self.kvDim = kvDim
    self.vocabSize = vocabSize
    self.maxContext = max(0, lm.max_context)
    self.embedding = embedding
    self.finalNorm = finalNorm
    self.layerNorms = layerNorms
    self.attentions = attentions
    self.ffns = ffns
    self.layerAttention = attnMap.prefix(layers).map { attnIndex[$0]! }
    self.layerFFN = ffnMap.prefix(layers).map { ffnIndex[$0]! }
  }
}
