// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import XCTest

@testable import SushI

final class RewriterTests: XCTestCase {
  private static let engine = TestData.engine()
  private var converter: Converter { Self.engine.converter }

  private func option(_ text: String, _ reading: String) -> ConversionCandidate? {
    return converter.convert(reading, fixedLengths: [reading.unicodeScalars.count])[0]
      .options.first { $0.text == text }
  }

  func testSingleKanji() {
    XCTAssertNotNil(option("﨑", "さき"))
    XCTAssertNotNil(option("邉", "なべ"))
    XCTAssertNotNil(option("翔", "しょう"))
    XCTAssertGreaterThan(converter.candidates("しょう").count, 200)
    // Words keep their order.
    let plain = Converter(
      dictionary: Dictionary(url: TestData.resources.appendingPathComponent("dictionary.mzd")))
    for reading in ["しょう", "さき", "とう", "きょう"] {
      XCTAssertEqual(
        converter.candidates(reading).prefix(3), plain.candidates(reading).prefix(3))
    }
  }

  func testChosenKanjiIsLearned() {
    let engine = TestData.engine()
    let word = engine.converter.convert("さき")[0].options.first { $0.text == "﨑" }!.hint!
    engine.learning.record(word, after: nil, isCorrection: true)
    XCTAssertEqual(engine.converter.top("さき"), "﨑")
    XCTAssertEqual(engine.converter.top("さきにいく"), converter.top("さきにいく"))
  }

  func testVariants() {
    let katsuragi = "葛\u{E0100}城市"
    XCTAssertEqual(option(katsuragi, "かつらぎし")?.note, "異体字 正式字体")
    XCTAssertNotNil(option(katsuragi + "は", "かつらぎしは"))
    XCTAssertEqual(option("邊", "なべ")?.note, "辺の旧字体")
    XCTAssertEqual(option("→", "やじるし")?.note, "矢印(右)")

    let engine = TestData.engine()
    let word = engine.converter.convert("かつらぎし")[0].options.first { $0.text == katsuragi }!
    engine.learning.record(word.hint!, after: nil, isCorrection: true)
    XCTAssertEqual(engine.converter.top("かつらぎしは"), katsuragi + "は")
  }

  func testEnglishVariants() {
    XCTAssertEqual(EnglishVariants.of("google"), ["Google", "GOOGLE"])
    XCTAssertEqual(EnglishVariants.of("Google"), ["google", "GOOGLE"])
    XCTAssertEqual(EnglishVariants.of("iMac"), ["imac"])
    XCTAssertEqual(EnglishVariants.of("---"), [])
    XCTAssertEqual(EnglishVariants.of("a"), ["A"])
    XCTAssertEqual(converter.candidates("google"), ["ｇｏｏｇｌｅ", "google", "Google", "GOOGLE"])
    XCTAssertEqual(converter.top("でぃーえぬえい"), "DNA")
    let user = TestData.engine(userDictionary: "ぐーぐる\tGoogle\n").converter
    XCTAssertEqual(
      Array(user.candidates("ぐーぐる").prefix(3)), ["Google", "google", "GOOGLE"])
    XCTAssertEqual(user.top("ぐーぐるで"), "Googleで")
  }

  func testUsage() {
    let usages = Self.engine.usages
    func meaning(_ reading: String, _ surface: String) -> String? {
      return usages.lookup(LearnedWord(reading: reading, surface: surface))?.title
    }
    XCTAssertEqual(meaning("あう", "会う"), "会う")
    XCTAssertEqual(meaning("あっ", "会っ"), "会う")
    XCTAssertEqual(meaning("あいました", "会いました"), "会う")
    XCTAssertEqual(meaning("あいしょう", "相性"), "相性")
    XCTAssertNil(meaning("あいことば", "合い言葉"))
    XCTAssertNil(meaning("がっこう", "学校"))

    func compared(_ reading: String) -> [String] {
      let words = converter.convert(reading)[0].options.prefix(9).map(\.hint)
      return usages.comparison(of: Array(words)).map(\.usage.title)
    }
    XCTAssertTrue(Set(compared("あう")).isSuperset(of: ["会う", "合う"]), "\(compared("あう"))")
    XCTAssertEqual(compared("がっこう"), [])
    let start = Date()
    let fresh = TestData.engine().usages
    _ = fresh.lookup(LearnedWord(reading: "あう", surface: "会う"))
    print("usage dictionary: load \(Date().timeIntervalSince(start) * 1000) ms")
  }
}
