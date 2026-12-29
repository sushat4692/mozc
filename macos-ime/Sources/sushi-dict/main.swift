// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Foundation

// Compile mozc's dictionary_oss/dictionary*.txt into a compact, sorted,
// mmap-friendly binary (MZD1) for SushI.
//
// Usage: sushi-dict <dictionary_oss_dir> <output.mzd> [maxEntriesPerReading]

let args = CommandLine.arguments
guard args.count >= 3 else {
  fputs("usage: sushi-dict <dictionary_oss_dir> <output.mzd> [maxEntriesPerReading]\n", stderr)
  exit(1)
}
let inputDir = URL(fileURLWithPath: args[1])
let outputURL = URL(fileURLWithPath: args[2])
let maxPerReading = args.count >= 4 ? (Int(args[3]) ?? Int.max) : Int.max

func appendU16(_ value: UInt16, to data: inout Data) {
  data.append(UInt8(value & 0xFF))
  data.append(UInt8((value >> 8) & 0xFF))
}

func appendU64(_ value: UInt64, to data: inout Data) {
  for shift in stride(from: 0, through: 56, by: 8) {
    data.append(UInt8((value >> UInt64(shift)) & 0xFF))
  }
}

func appendU32(_ value: UInt32, to data: inout Data) {
  data.append(UInt8(value & 0xFF))
  data.append(UInt8((value >> 8) & 0xFF))
  data.append(UInt8((value >> 16) & 0xFF))
  data.append(UInt8((value >> 24) & 0xFF))
}

struct RawEntry {
  let surface: String
  let cost: UInt16
  let lid: UInt16
  let rid: UInt16
}

struct EntryKey: Hashable {
  let surface: String
  let lid: UInt16
  let rid: UInt16
}

struct PairKey: Hashable {
  let key: String
  let value: String
}

// id.def: POS ID -> feature and feature -> POS ID (for dictionary_manual).
var boundaryFeatures: [String] = []
var posIdByFeature: [String: UInt16] = [:]
let idDefURL = inputDir.appendingPathComponent("id.def")
if let idDefText = try? String(contentsOf: idDefURL, encoding: .utf8) {
  for rawLine in idDefText.split(whereSeparator: \.isNewline) {
    let line = String(rawLine)
    if line.isEmpty { continue }
    guard let space = line.firstIndex(of: " ") else { continue }
    let idText = String(line[..<space])
    let feature = String(line[line.index(after: space)...])
    boundaryFeatures.append(feature)
    if let id = UInt16(idText) {
      posIdByFeature[feature] = id
    }
  }
}

// dictionary_filter.tsv (same semantics as Mozc's gen_filtered_dictionary.py).
struct FilterPattern {
  let regex: NSRegularExpression
}
var filterPatterns: [FilterPattern] = []
let filterURL = inputDir.appendingPathComponent("dictionary_filter.tsv")
if let filterText = try? String(contentsOf: filterURL, encoding: .utf8) {
  for rawLine in filterText.split(whereSeparator: \.isNewline) {
    let line = String(rawLine)
    if line.isEmpty || line.hasPrefix("#") { continue }
    let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
    guard cols.count >= 2 else { continue }
    let pattern = "^\(cols[0])\\\t\\d+\\t\\d+\\t\\d+\\t\(cols[1])(\\t.*)?$"
    if let regex = try? NSRegularExpression(pattern: pattern) {
      filterPatterns.append(FilterPattern(regex: regex))
    }
  }
}
func isFilteredDictionaryLine(_ line: String) -> Bool {
  guard !filterPatterns.isEmpty else { return false }
  let range = NSRange(line.startIndex..., in: line)
  for pattern in filterPatterns {
    if pattern.regex.firstMatch(in: line, range: range) != nil {
      return true
    }
  }
  return false
}

// aux_dictionary.tsv (gen_aux_dictionary.py)
struct AuxEntry {
  let key: String
  let value: String
  let baseKey: String
  let baseValue: String
  let costOffset: Int
}
var auxEntries: [AuxEntry] = []
var auxBasePairs: Set<PairKey> = []
let auxURL = inputDir.appendingPathComponent("aux_dictionary.tsv")
if let auxText = try? String(contentsOf: auxURL, encoding: .utf8) {
  for rawLine in auxText.split(whereSeparator: \.isNewline) {
    let line = String(rawLine)
    if line.isEmpty || line.hasPrefix("#") { continue }
    let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
    guard cols.count >= 5, let offset = Int(cols[4]) else { continue }
    let entry = AuxEntry(
      key: String(cols[0]), value: String(cols[1]),
      baseKey: String(cols[2]), baseValue: String(cols[3]),
      costOffset: offset)
    auxEntries.append(entry)
    auxBasePairs.insert(PairKey(key: entry.baseKey, value: entry.baseValue))
  }
}

// dictionary_manual words/places (WordsDictionary in gen_aux_dictionary.py).
struct ManualWord {
  let key: String
  let value: String
  let posName: String
}
let dataDir = inputDir.deletingLastPathComponent()
let manualDir = dataDir.appendingPathComponent("dictionary_manual")
var manualWords: [ManualWord] = []
for name in ["words.tsv", "places.tsv"] {
  let url = manualDir.appendingPathComponent(name)
  guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
  for rawLine in text.split(whereSeparator: \.isNewline) {
    let line = String(rawLine)
    if line.isEmpty || line.hasPrefix("#") { continue }
    let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
    guard cols.count >= 3 else { continue }
    manualWords.append(
      ManualWord(key: String(cols[0]), value: String(cols[1]), posName: String(cols[2])))
  }
}
let posAlias: [String: String] = [
  "名詞": "名詞,一般,*,*,*,*,*",
  "固有名詞": "名詞,固有名詞,一般,*,*,*,*",
  "人名": "名詞,固有名詞,人名,一般,*,*,*",
  "姓": "名詞,固有名詞,人名,姓,*,*,*",
  "名": "名詞,固有名詞,人名,名,*,*,*",
  "組織": "名詞,固有名詞,組織,*,*,*,*",
  "地名": "名詞,固有名詞,地域,一般,*,*,*",
  "名詞サ変": "名詞,サ変接続,*,*,*,*,*",
  "名詞形動": "名詞,形容動詞語幹,*,*,*,*,*",
  "副詞": "副詞,一般,*,*,*,*,*",
  "連体詞": "連体詞,*,*,*,*,*,*",
  "接続詞": "接続詞,*,*,*,*,*,*",
  "感動詞": "感動詞,*,*,*,*,*,*",
  "接頭語": "接頭詞,名詞接続,*,*,*,*,*",
  "助数詞": "名詞,接尾,助数詞,*,*,*,*",
  "接尾一般": "名詞,接尾,一般,*,*,*,*",
  "接尾人名": "名詞,接尾,人名,*,*,*,*",
  "接尾地名": "名詞,接尾,地域,*,*,*,*",
]

struct DomainEntry {
  let key: String
  let lid: UInt16
  let rid: UInt16
  let cost: UInt16
  let value: String
}
var domainEntries: [DomainEntry] = []
if let domainText = try? String(
  contentsOf: manualDir.appendingPathComponent("domain.txt"), encoding: .utf8)
{
  for rawLine in domainText.split(whereSeparator: \.isNewline) {
    let line = String(rawLine)
    if line.isEmpty || line.hasPrefix("#") { continue }
    let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
    guard cols.count >= 5, let lid = UInt16(cols[1]), let rid = UInt16(cols[2]),
      let cost = UInt16(cols[3])
    else { continue }
    domainEntries.append(
      DomainEntry(
        key: String(cols[0]), lid: lid, rid: rid, cost: cost, value: String(cols[4])))
  }
}

let fm = FileManager.default
let files: [URL]
do {
  files = try fm.contentsOfDirectory(at: inputDir, includingPropertiesForKeys: nil)
    .filter { $0.lastPathComponent.hasPrefix("dictionary") && $0.pathExtension == "txt" }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
} catch {
  fputs("cannot read directory: \(error)\n", stderr)
  exit(1)
}
guard !files.isEmpty else {
  fputs("no dictionary*.txt files found in \(inputDir.path)\n", stderr)
  exit(1)
}

// Load reading correction entries first. We need the set of surfaces that
// appear in reading_correction.tsv so we can track their max-cost token while
// reading the dictionary (same behavior as Mozc's TextDictionaryLoader).
struct ReadingCorrection {
  let value: String
  let errorReading: String
}
var corrections: [ReadingCorrection] = []
var correctionSurfaces: Set<String> = []
let correctionURL = inputDir.appendingPathComponent("reading_correction.tsv")
if let correctionData = try? String(contentsOf: correctionURL, encoding: .utf8) {
  for rawLine in correctionData.split(whereSeparator: \.isNewline) {
    let line = String(rawLine)
    if line.isEmpty || line.hasPrefix("#") { continue }
    let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
    guard cols.count >= 2 else { continue }
    let value = String(cols[0])
    let errorReading = String(cols[1])
    if value.isEmpty || errorReading.isEmpty { continue }
    corrections.append(ReadingCorrection(value: value, errorReading: errorReading))
    correctionSurfaces.insert(value)
  }
}
fputs("reading \(files.count) dictionary files... (\(corrections.count) reading corrections)\n", stderr)
var groups: [String: [EntryKey: RawEntry]] = [:]
var surfaceMaxCost: [String: (cost: UInt16, lid: UInt16, rid: UInt16)] = [:]
var posCosts: [UInt16: [UInt16]] = [:]
var auxBaseData: [PairKey: [RawEntry]] = [:]
var totalLines = 0

func existsEntry(reading: String, surface: String, lid: UInt16, rid: UInt16) -> Bool {
  guard let entries = groups[reading] else { return false }
  return entries.values.contains {
    $0.surface == surface && $0.lid == lid && $0.rid == rid
  }
}

func addRawEntry(reading: String, entry: RawEntry) {
  var entries = groups[reading] ?? [:]
  entries[EntryKey(surface: entry.surface, lid: entry.lid, rid: entry.rid)] = entry
  groups[reading] = entries
  if correctionSurfaces.contains(entry.surface) {
    if let current = surfaceMaxCost[entry.surface] {
      if entry.cost > current.cost {
        surfaceMaxCost[entry.surface] = (entry.cost, entry.lid, entry.rid)
      }
    } else {
      surfaceMaxCost[entry.surface] = (entry.cost, entry.lid, entry.rid)
    }
  }
}

for file in files {
  guard let data = try? Data(contentsOf: file) else { continue }
  // Split on newline bytes without converting the whole file to String.
  var lineStart = data.startIndex
  var index = data.startIndex
  let end = data.endIndex
  while index < end {
    if data[index] == 0x0A {
      if index > lineStart {
        let lineData = data[lineStart..<index]
        if var line = String(data: lineData, encoding: .utf8) {
          if line.hasSuffix("\r") { line.removeLast() }
          if isFilteredDictionaryLine(line) {
            lineStart = index + 1
            index += 1
            continue
          }
          let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
          if cols.count >= 5,
            let lid = UInt16(cols[1]),
            let rid = UInt16(cols[2]),
            let cost = UInt16(cols[3])
          {
            let reading = String(cols[0])
            let surface = String(cols[4])
            if !reading.isEmpty && !surface.isEmpty {
              var entries = groups[reading] ?? [:]
              let key = EntryKey(surface: surface, lid: lid, rid: rid)
              if let existing = entries[key] {
                if cost < existing.cost {
                  entries[key] = RawEntry(surface: surface, cost: cost, lid: lid, rid: rid)
                }
              } else {
                entries[key] = RawEntry(surface: surface, cost: cost, lid: lid, rid: rid)
              }
              groups[reading] = entries
              posCosts[lid, default: []].append(cost)
              let pair = PairKey(key: reading, value: surface)
              if auxBasePairs.contains(pair) {
                auxBaseData[pair, default: []].append(
                  RawEntry(surface: surface, cost: cost, lid: lid, rid: rid))
              }
              if correctionSurfaces.contains(surface) {
                if let current = surfaceMaxCost[surface] {
                  if cost > current.cost {
                    surfaceMaxCost[surface] = (cost, lid, rid)
                  }
                } else {
                  surfaceMaxCost[surface] = (cost, lid, rid)
                }
              }
            }
          }
        }
      }
      lineStart = index + 1
    }
    index += 1
  }
  totalLines += 1
}

// Apply aux_dictionary.tsv: copy POS/cost from the base entry.
for aux in auxEntries {
  let basePair = PairKey(key: aux.baseKey, value: aux.baseValue)
  guard let baseList = auxBaseData[basePair] else { continue }
  for base in baseList {
    if existsEntry(reading: aux.key, surface: aux.value, lid: base.lid, rid: base.rid) {
      continue
    }
    let cost = UInt16(max(0, min(Int(UInt16.max), Int(base.cost) + aux.costOffset)))
    addRawEntry(
      reading: aux.key,
      entry: RawEntry(surface: aux.value, cost: cost, lid: base.lid, rid: base.rid))
  }
}

// Apply dictionary_manual words/places with median POS cost.
for word in manualWords {
  var feature = word.posName
  if let alias = posAlias[feature] {
    feature = alias
  }
  guard let posId = posIdByFeature[feature] else { continue }
  if existsEntry(reading: word.key, surface: word.value, lid: posId, rid: posId) {
    continue
  }
  var cost: UInt16 = 0
  if var costs = posCosts[posId], !costs.isEmpty {
    costs.sort()
    let index = Int(Double(max(costs.count - 1, 0)) * 0.5)
    cost = costs[index]
  }
  addRawEntry(
    reading: word.key,
    entry: RawEntry(surface: word.value, cost: cost, lid: posId, rid: posId))
}

// Apply dictionary_manual/domain.txt entries directly.
for domain in domainEntries {
  addRawEntry(
    reading: domain.key,
    entry: RawEntry(
      surface: domain.value, cost: domain.cost, lid: domain.lid, rid: domain.rid))
}

// Add reading-correction tokens like Mozc's TextDictionaryLoader:
// skip if key+value already exists; reuse POS of the max-cost token with the
// same value; add kCostPenalty (2302 = -log(1/100) * 500).
for correction in corrections {
  if let existing = groups[correction.errorReading],
    existing.values.contains(where: { $0.surface == correction.value })
  {
    continue
  }
  guard let best = surfaceMaxCost[correction.value] else { continue }
  let cost = UInt16(min(Int(UInt16.max), Int(best.cost) + 2302))
  let entry = RawEntry(
    surface: correction.value, cost: cost, lid: best.lid, rid: best.rid)
  var entries = groups[correction.errorReading] ?? [:]
  entries[EntryKey(surface: entry.surface, lid: entry.lid, rid: entry.rid)] = entry
  groups[correction.errorReading] = entries
}

fputs("parsed entries; sorting \(groups.count) readings...\n", stderr)
let sortedReadings = groups.keys.sorted {
  $0.utf8.lexicographicallyPrecedes($1.utf8)
}

// Build strings blob, group table and entries.
var stringBlob = Data()
var groupTable = Data()
var entryTable = Data()
var entryCount = 0

func appendString(_ string: String, to blob: inout Data) -> (offset: UInt32, length: UInt16) {
  let bytes = Array(string.utf8)
  let offset = UInt32(blob.count)
  blob.append(contentsOf: bytes)
  return (offset, UInt16(bytes.count))
}

for reading in sortedReadings {
  guard let entriesMap = groups[reading] else { continue }
  let sortedEntries = entriesMap.values.sorted {
    if $0.cost != $1.cost { return $0.cost < $1.cost }
    if $0.lid != $1.lid { return $0.lid < $1.lid }
    if $0.rid != $1.rid { return $0.rid < $1.rid }
    return $0.surface.utf8.lexicographicallyPrecedes($1.surface.utf8)
  }
  let entries = maxPerReading >= sortedEntries.count
    ? sortedEntries : Array(sortedEntries.prefix(maxPerReading))
  let key = appendString(reading, to: &stringBlob)
  let startEntry = UInt32(entryCount)
  for entry in entries {
    let surface = appendString(entry.surface, to: &stringBlob)
    appendU32(surface.offset, to: &entryTable)
    appendU16(surface.length, to: &entryTable)
    appendU16(entry.cost, to: &entryTable)
    appendU16(entry.lid, to: &entryTable)
    appendU16(entry.rid, to: &entryTable)
    entryCount += 1
  }
  appendU32(key.offset, to: &groupTable)
  appendU16(key.length, to: &groupTable)
  appendU16(UInt16(entries.count), to: &groupTable)
  appendU32(startEntry, to: &groupTable)
}

// Parse the full POS connection matrix (first line = N, then N*N costs).
fputs("reading connection matrix...\n", stderr)
let connectionURL = inputDir.appendingPathComponent("connection_single_column.txt")
var matrixSize = 0
var matrixValues = Data()
if let connectionData = try? Data(contentsOf: connectionURL) {
  connectionData.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
    var current = 0
    var hasDigit = false
    var lineIndex = 0
    var count = 0
    func finishNumber() {
      if lineIndex == 0 {
        matrixSize = current
        matrixValues.reserveCapacity(matrixSize * matrixSize * 2)
      } else {
        appendU16(UInt16(truncatingIfNeeded: current), to: &matrixValues)
        count += 1
      }
      lineIndex += 1
      current = 0
      hasDigit = false
    }
    for byte in raw {
      if byte == 0x0A {
        if hasDigit { finishNumber() }
      } else if byte >= 0x30 && byte <= 0x39 {
        current = current * 10 + Int(byte - 0x30)
        hasDigit = true
      }
    }
    if hasDigit { finishNumber() }
    if matrixSize > 0 && count != matrixSize * matrixSize {
      fputs(
        "warning: connection matrix size mismatch: \(count) vs \(matrixSize * matrixSize)\n",
        stderr)
    }
  }
} else {
  fputs("warning: connection_single_column.txt not found; connection costs disabled\n", stderr)
}
fputs("connection matrix: \(matrixSize)x\(matrixSize)\n", stderr)

// Generate prefix/suffix boundary penalties from id.def and boundary.def,
// equivalent to Mozc's converter/gen_boundary_data.py.
struct BoundaryPattern {
  let regex: NSRegularExpression
  let cost: UInt16
}
var prefixPatterns: [BoundaryPattern] = []
var suffixPatterns: [BoundaryPattern] = []
let boundaryDefURL = inputDir.deletingLastPathComponent()
  .appendingPathComponent("rules/boundary.def")
if let boundaryText = try? String(contentsOf: boundaryDefURL, encoding: .utf8) {
  func patternToRegex(_ pattern: String) -> String {
    var result = "^" + pattern.replacingOccurrences(of: "*", with: "[^,]+")
    if !result.hasSuffix(",") {
      result += "(?:,|$)"
    }
    return result
  }
  for rawLine in boundaryText.split(whereSeparator: \.isNewline) {
    let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
    if line.isEmpty || line.hasPrefix("#") { continue }
    let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
      .map(String.init)
    guard parts.count >= 3 else { continue }
    let label = parts[0]
    let feature = parts[1]
    guard let cost = UInt16(parts[2]) else { continue }
    guard let regex = try? NSRegularExpression(pattern: patternToRegex(feature)) else {
      continue
    }
    let pattern = BoundaryPattern(regex: regex, cost: cost)
    if label == "PREFIX" {
      prefixPatterns.append(pattern)
    } else if label == "SUFFIX" {
      suffixPatterns.append(pattern)
    }
  }
} else {
  fputs("warning: boundary.def not found; boundary penalties disabled\n", stderr)
}

func boundaryCost(_ patterns: [BoundaryPattern], _ feature: String) -> UInt16 {
  let range = NSRange(feature.startIndex..., in: feature)
  for pattern in patterns {
    if pattern.regex.firstMatch(in: feature, range: range) != nil {
      return pattern.cost
    }
  }
  return 0
}

var boundaryData = Data()
boundaryData.reserveCapacity(boundaryFeatures.count * 4)
var posFlagData = Data()
posFlagData.reserveCapacity(boundaryFeatures.count * 8)

// POSMatcher rules from pos_matcher_rule.def. Order must match Dictionary.swift.
let posRuleNames = [
  "Functional", "Unknown", "FirstName", "LastName", "Number", "KanjiNumber",
  "WeakCompoundNounPrefix", "WeakCompoundVerbPrefix", "WeakCompoundFillerPrefix",
  "WeakCompoundNounSuffix", "WeakCompoundVerbSuffix",
  "AcceptableParticleAtBeginOfSegment", "JapanesePunctuations", "OpenBracket",
  "CloseBracket", "GeneralSymbol", "Zipcode", "IsolatedWord", "SuggestOnlyWord",
  "ContentWordWithConjugation", "SuffixWord", "CounterSuffixWord", "UniqueNoun",
  "GeneralNoun", "Pronoun", "ContentNoun", "NounPrefix", "EOSSymbol", "Adverb",
  "AdverbSegmentSuffix", "ParallelMarker", "TeSuffix", "VerbSuffix",
  "KagyoTaConnectionVerb", "WagyoRenyoConnectionVerb",
]
var posRuleRegex: [String: NSRegularExpression] = [:]
let posMatcherURL = dataDir.appendingPathComponent("rules/pos_matcher_rule.def")
if let text = try? String(contentsOf: posMatcherURL, encoding: .utf8) {
  for rawLine in text.split(whereSeparator: \.isNewline) {
    let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
    if line.isEmpty || line.hasPrefix("#") { continue }
    let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
    guard parts.count >= 2 else { continue }
    var converted = parts[1].replacingOccurrences(of: "*", with: "[^,]+")
    if converted.hasPrefix("^") { converted.removeFirst() }
    if let regex = try? NSRegularExpression(pattern: "^(?:" + converted + ")") {
      posRuleRegex[parts[0]] = regex
    }
  }
}
func featureMatches(_ regex: NSRegularExpression, _ feature: String) -> Bool {
  let range = NSRange(feature.startIndex..., in: feature)
  return regex.firstMatch(in: feature, range: range) != nil
}
for feature in boundaryFeatures {
  appendU16(boundaryCost(prefixPatterns, feature), to: &boundaryData)
  appendU16(boundaryCost(suffixPatterns, feature), to: &boundaryData)
  var flags: UInt64 = 0
  for (bit, name) in posRuleNames.enumerated() {
    if let regex = posRuleRegex[name], featureMatches(regex, feature) {
      flags |= UInt64(1) << UInt64(bit)
    }
  }
  appendU64(flags, to: &posFlagData)
}
fputs("boundary data: \(boundaryFeatures.count) POS entries\n", stderr)

// Segmenter boundary matrix from segmenter.def (same rule semantics as
// gen_segmenter_code.py: first matching rule wins; default true).
struct SegmenterRule {
  let regexL: NSRegularExpression
  let regexR: NSRegularExpression
  let result: Bool
}
var segmenterRules: [SegmenterRule] = []
let segmenterDefURL = dataDir.appendingPathComponent("rules/segmenter.def")
if let text = try? String(contentsOf: segmenterDefURL, encoding: .utf8) {
  for rawLine in text.split(whereSeparator: \.isNewline) {
    let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
    if line.isEmpty || line.hasPrefix("#") { continue }
    let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
    guard parts.count >= 3 else { continue }
    func convert(_ p: String) -> String {
      var c = p.replacingOccurrences(of: "*", with: "[^,]+")
      if c.hasPrefix("^") { c.removeFirst() }
      return "^(?:" + c + ")"
    }
    guard let regexL = try? NSRegularExpression(pattern: convert(parts[0])),
      let regexR = try? NSRegularExpression(pattern: convert(parts[1]))
    else { continue }
    let result = parts[2].lowercased() == "true"
    segmenterRules.append(SegmenterRule(regexL: regexL, regexR: regexR, result: result))
  }
} else {
  fputs("warning: segmenter.def not found; segmenter defaults to all boundaries\n", stderr)
}
let posCount = boundaryFeatures.count
var segLIDs: [[UInt16]] = []
var segRIDs: [[UInt16]] = []
for rule in segmenterRules {
  var l: [UInt16] = []
  var r: [UInt16] = []
  for (idx, feature) in boundaryFeatures.enumerated() {
    let id = UInt16(idx)
    if featureMatches(rule.regexL, feature) { l.append(id) }
    if featureMatches(rule.regexR, feature) { r.append(id) }
  }
  segLIDs.append(l)
  segRIDs.append(r)
}
let bitCount = posCount * posCount
var segBits = [UInt8](repeating: 0xFF, count: (bitCount + 7) / 8)
func setBoundaryBit(_ rid: Int, _ lid: Int, _ value: Bool) {
  let index = rid * posCount + lid
  let mask = UInt8(1 << UInt8(index & 7))
  if value {
    segBits[index >> 3] |= mask
  } else {
    segBits[index >> 3] &= ~mask
  }
}
for (ruleIndex, rule) in segmenterRules.enumerated().reversed() {
  for rid in segLIDs[ruleIndex] {
    for lid in segRIDs[ruleIndex] {
      setBoundaryBit(Int(rid), Int(lid), rule.result)
    }
  }
}
for i in 0..<posCount {
  setBoundaryBit(0, i, true)
  setBoundaryBit(i, 0, true)
}
let segmenterData = Data(segBits)
fputs("segmenter matrix: \(posCount)x\(posCount)\n", stderr)

// zero_query.tsv / zero_query_number.tsv for prediction/zero_query_decoder.cc.
ZeroQueryDataBuilder.generate(
  dataDir: inputDir.deletingLastPathComponent(),
  outputDir: outputURL.deletingLastPathComponent())

// user_pos.tsv: conjugated forms for user dictionary words, equivalent to
// dictionary/gen_user_pos_data.py. Columns: name, surface suffix, reading
// suffix, POS id, cost.
func dataLines(_ path: String) -> [[String]] {
  let url = dataDir.appendingPathComponent(path)
  guard let text = try? String(contentsOf: url, encoding: .utf8) else {
    fputs("warning: \(path) not found\n", stderr)
    return []
  }
  return text.split(whereSeparator: \.isNewline)
    .filter { !$0.hasPrefix("#") }
    .map { $0.split(whereSeparator: { $0 == "\t" || $0 == " " }).map(String.init) }
}
var inflections: [String: [[String]]] = [:]
for columns in dataLines("rules/cforms.def") where columns.count >= 4 {
  inflections[columns[0], default: []].append(columns)
}
var userPosText = ""
for columns in dataLines("rules/user_pos.def") where columns.count >= 5 {
  let (name, type, feature) = (columns[0], columns[2], columns[3])
  // Verbs and adjectives have no cost of their own (UserPos::GetCostFromPosType).
  let cost = Int(columns[4]).flatMap { $0 == 0 ? nil : $0 } ?? 5000
  // POS ids that exist only inside Mozc: treat abbreviations as symbols, which
  // are also only converted on their own.
  let baseFeature = feature == "特殊,短縮よみ" ? "記号,一般," : feature
  let forms = type == "*" ? [["", "", "*", "*"]] : inflections[type] ?? []
  for form in forms {
    let wanted = baseFeature.replacingOccurrences(of: "<cform>", with: form[1])
    guard let posID = boundaryFeatures.firstIndex(where: { $0.hasPrefix(wanted) }) else {
      continue
    }
    let suffixes = form[2...3].map { $0 == "*" ? "" : $0 }.joined(separator: "\t")
    userPosText += "\(name)\t\(suffixes)\t\(posID)\t\(cost)\n"
  }
}
do {
  try userPosText.write(
    to: outputURL.deletingLastPathComponent().appendingPathComponent("user_pos.tsv"),
    atomically: true, encoding: .utf8)
} catch {
  fputs("failed to write user_pos.tsv: \(error)\n", stderr)
  exit(1)
}

let headerSize: UInt32 = 56
let groupsOffset = headerSize
let entriesOffset = groupsOffset + UInt32(groupTable.count)
let stringsOffset = entriesOffset + UInt32(entryTable.count)
let matrixOffset = stringsOffset + UInt32(stringBlob.count)
let boundaryOffset = matrixOffset + UInt32(matrixValues.count)
let segmenterOffset = boundaryOffset + UInt32(boundaryData.count + posFlagData.count)

var out = Data()
out.reserveCapacity(Int(segmenterOffset) + segmenterData.count)
out.append(contentsOf: [0x4D, 0x5A, 0x44, 0x34])  // "MZD4"
appendU32(4, to: &out)  // version
appendU32(UInt32(sortedReadings.count), to: &out)
appendU32(UInt32(entryCount), to: &out)
appendU32(groupsOffset, to: &out)
appendU32(entriesOffset, to: &out)
appendU32(stringsOffset, to: &out)
appendU32(UInt32(stringBlob.count), to: &out)
appendU32(UInt32(matrixSize), to: &out)
appendU32(matrixOffset, to: &out)
appendU32(UInt32(boundaryFeatures.count), to: &out)
appendU32(boundaryOffset, to: &out)
appendU32(UInt32(posCount), to: &out)
appendU32(segmenterOffset, to: &out)
precondition(out.count == Int(headerSize))
out.append(groupTable)
out.append(entryTable)
out.append(stringBlob)
out.append(matrixValues)
out.append(boundaryData)
out.append(posFlagData)
out.append(segmenterData)

do {
  try out.write(to: outputURL, options: .atomic)
} catch {
  fputs("failed to write \(outputURL.path): \(error)\n", stderr)
  exit(1)
}
let sizeMB = Double(out.count) / 1024.0 / 1024.0
fputs(
  String(
    format: "wrote %@: %d readings, %d entries, %.1f MB\n",
    outputURL.path, sortedReadings.count, entryCount, sizeMB), stderr)
