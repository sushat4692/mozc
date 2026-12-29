// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import XCTest

@testable import SushI

final class TypoTests: XCTestCase {
  private static let engine = TestData.engine()
  private var corrector: TypoCorrector { Self.engine.typoCorrector! }
  private let romaji = RomajiConverter(tsvURL: engine.romajiTableURL)

  private func kana(_ keys: String) -> String {
    var result = ""
    for key in keys { result += romaji.feed(key).kana }
    return Kana.toFullwidthSymbols(result + romaji.flush().kana)
  }

  private func correct(_ keys: String) -> TypoCorrector.Correction? {
    return corrector.correct(keys: keys, reading: kana(keys))
  }

  /// SplitMix64, so that every run makes the same mistakes.
  private struct Random: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return z ^ (z >> 31)
    }
  }

  private func sentences() throws -> [String] {
    let url = TestData.dictionaryDirectory.appendingPathComponent("evaluation.tsv")
    let readings = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
      .filter { !$0.hasPrefix("#") }
      .map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
      .filter { $0.count >= 5 && $0[1].count >= 4 }.map { $0[1] }
    return Set(readings).sorted().filter {
      ScriptType.of($0) == .hiragana && kana(romaji.keys(for: $0)) == $0
    }
  }

  /// `keys` with one random mistake that changes the kana.
  private func mistype(_ keys: String, kind: Int, using random: inout Random) -> String {
    let neighbors: [Character: String] = [
      "a": "qwsz", "b": "vghn", "c": "xdfv", "d": "serfcx", "e": "wsdr", "f": "drtgvc",
      "g": "ftyhbv", "h": "gyujnb", "i": "ujko", "j": "huikmn", "k": "jiolm", "m": "njk",
      "n": "bhjm", "o": "iklp", "p": "ol", "r": "edft", "s": "awedxz", "t": "rfgy", "u": "yhji",
      "w": "qase", "y": "tghu", "z": "asx", "-": "p", "l": "kop", "v": "cfgb", "x": "zsdc",
    ]
    for _ in 0..<20 {
      var result = Array(keys)
      let index = Int.random(in: 0..<(result.count - 1), using: &random)
      let near = neighbors[result[index]]!.randomElement(using: &random)!
      switch kind {
      case 0: result[index] = near
      case 1: result.remove(at: index)
      case 2: result.insert(near, at: index)
      default: result.swapAt(index, index + 1)
      }
      if kana(String(result)) != kana(keys) { return String(result) }
    }
    return keys
  }

  func testAccuracy() throws {
    let converter = Self.engine.converter
    var random = Random(state: 1)
    var fixed = 0
    var certain = 0
    var wrong: [String] = []
    var certainWrong = 0
    var altered: [String] = []
    var times: [Double] = []
    let sentences = try sentences()
    for (index, text) in sentences.enumerated() {
      let keys = romaji.keys(for: text)
      if let correction = correct(keys) {
        altered.append("\(correction.margin) \(text) -> \(correction.reading)")
        XCTAssertFalse(correction.isCertain, text)
      }
      let typo = mistype(keys, kind: index % 4, using: &random)
      let start = Date()
      let correction = correct(typo)
      times.append(Date().timeIntervalSince(start) * 1000)
      guard let correction = correction else { continue }
      if correction.isCertain { certain += 1 }
      if converter.top(correction.reading) == converter.top(text) {
        fixed += 1
      } else {
        if correction.isCertain { certainWrong += 1 }
        wrong.append("\(correction.margin) \(kana(typo)) -> \(correction.reading) (\(text))")
      }
    }
    times.sort()
    print(
      """
      typos: \(fixed) of \(sentences.count) fixed, \(wrong.count) wrong; \
      \(certain) certain, \(certainWrong) of them wrong; \(altered.count) correct texts altered
      typo ms: average \(times.reduce(0, +) / Double(times.count)), \
      95% \(times[times.count * 95 / 100]), max \(times.last!)
      altered: \(altered.joined(separator: "\n  "))
      wrong: \(wrong.prefix(40).joined(separator: "\n  "))
      """)
    XCTAssertGreaterThan(fixed, sentences.count * 70 / 100)
    XCTAssertLessThan(altered.count, sentences.count * 4 / 100)
  }

  func testLettersOnPurpose() {
    for keys in [
      "puranbde", "bitaminc", "bitamincwo", "ksha", "bsan", "tshatsu", "pdfwohiraku", "usbmemori",
      "tvwomiru", "iphonewokau", "dainibgata", "excelnofairu", "kokodezipnisuru",
    ] {
      XCTAssertNotEqual(correct(keys)?.isCertain, true, kana(keys))
    }
  }

  func testCorrections() {
    XCTAssertEqual(correct("amegafurukamosirneai")?.reading, "あめがふるかもしれない")
    XCTAssertEqual(correct("amegafurukamosirneai")?.isCertain, true)
    XCTAssertEqual(correct("sikkarisitw")?.isCertain, false)
    for keys in ["", "a", "kyouhaiitenkidesu", "kyoumokitto", "2026nen", "sou...", "->"] {
      XCTAssertNil(correct(keys), keys)
    }
    // The keys do not belong to the reading.
    XCTAssertNil(corrector.correct(keys: "siranai", reading: "しらべる"))
    // Longer than anyone converts at once.
    XCTAssertNil(correct(String(repeating: "kana", count: 100)))
  }
}
