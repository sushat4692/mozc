// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import XCTest

@testable import SushI

final class ConverterTests: XCTestCase {
  private static let engine = TestData.engine()
  private var converter: Converter { Self.engine.converter }

  /// Agreement with Mozc's own output for its evaluation set. Raise the
  /// minimum when conversion improves.
  func testAgreementWithMozc() throws {
    let url = TestData.dictionaryDirectory.appendingPathComponent("evaluation.tsv")
    var seen: Set<String> = []
    var matched = 0
    var differences: [String] = []
    for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
    where !line.hasPrefix("#") {
      let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
      guard columns.count >= 5, seen.insert(columns[1]).inserted else { continue }
      let actual = converter.top(columns[1])
      if actual == columns[2] {
        matched += 1
      } else {
        differences.append("\(columns[1]): expected \(columns[2]), got \(actual)")
      }
    }
    print("evaluation.tsv: \(matched) / \(seen.count)\n" + differences.joined(separator: "\n"))
    XCTAssertGreaterThanOrEqual(matched, 630)
  }

  func testSplitsIntoBunsetsu() {
    let segments = converter.convert("きょうはいいてんきです")
    XCTAssertEqual(segments.map(\.reading), ["きょうは", "いいてんきです"])
    XCTAssertEqual(segments.map { $0.candidates[0] }, ["今日は", "いい天気です"])
  }

  func testFullConversionPaths() {
    let paths = converter.conversionPaths("てれびをみる", limit: 16)
    XCTAssertGreaterThan(paths.count, 1)
    XCTAssertEqual(paths.map(\.text).count, Set(paths.map(\.text)).count)
    XCTAssertEqual(paths.first?.text, converter.top("てれびをみる"))
    for path in paths {
      XCTAssertEqual(path.nodes.map(\.key).joined(), "てれびをみる")
    }
    XCTAssertTrue(paths.contains { $0.text == "テレビを見る" })
    XCTAssertTrue(paths.contains { $0.text == "テレビを観る" })
  }

  func testFixedLengths() {
    let segments = converter.convert("ここではきものをぬぐ", fixedLengths: [3])
    XCTAssertEqual(segments.map(\.reading), ["ここで", "は", "きものを", "ぬぐ"])
    XCTAssertEqual(
      converter.convert("きょうはいい", fixedLengths: [6]).map(\.reading), ["きょうはいい"])
  }

  func testCorrectsTypingMistakes() {
    XCTAssertEqual(converter.top("みんあのほん"), "みんなの本")
    XCTAssertEqual(converter.top("きっって"), "切手")
    XCTAssertEqual(KeyCorrector(key: "きゅ")?.correctedKey, "きゅ")
    XCTAssertEqual(KeyCorrector(key: "きゅり")?.correctedKey, "きゅうり")
  }

  func testOffersBothWidths() {
    XCTAssertEqual(Array(converter.candidates("123").prefix(2)), ["１２３", "123"])
    XCTAssertEqual(Array(converter.candidates("abc").prefix(2)), ["ａｂｃ", "abc"])
    XCTAssertEqual(Array(converter.candidates("！").prefix(2)), ["！", "!"])
  }

  func testCollocations() {
    XCTAssertEqual(converter.top("かぜをひく"), "風邪をひく")
    XCTAssertEqual(converter.top("きかいがとまる"), "機械が止まる")
  }

  func testUserWords() {
    let converter = TestData.engine(
      userDictionary: """
        もずく\tSushI
        ぐぐる\tググる\t動詞ラ行五段\tコメント
        えもい\tエモい\t形容詞
        がっこう\t学校\t抑制単語
        ひみつご\t秘密語\tサジェストのみ
        """
    ).converter
    XCTAssertEqual(converter.top("もずくをつかう"), "SushIを使う")
    XCTAssertEqual(converter.top("ぐぐった"), "ググった")
    XCTAssertEqual(converter.top("ぐぐらない"), "ググらない")
    XCTAssertEqual(converter.top("えもかった"), "エモかった")
    XCTAssertFalse(converter.candidates("がっこう").contains("学校"))
  }

  func testPrediction() {
    func suggest(_ reading: String, _ pending: String = "", _ next: [String] = []) -> [String] {
      return Self.engine.predictor.predict(
        reading: reading, pending: pending, continuations: next, isExplicit: false
      ).map(\.surface)
    }
    XCTAssertEqual(suggest("とうきょう").first, "東京")
    XCTAssertEqual(suggest("ありが", "t", ["た", "ち", "つ", "て", "と"]).first, "ありがとう")
    XCTAssertLessThanOrEqual(suggest("にほん").count, 3)
  }

  func testZeroQuery() {
    let zero = Self.engine.zeroQuery
    XCTAssertTrue(zero.suggestions(for: "ありがとう").prefix(3).contains("ございます"))
    XCTAssertTrue(zero.suggestions(for: "30").contains("年"))
    XCTAssertTrue(zero.suggestions(for: "user@").contains("gmail.com"))
    XCTAssertTrue(zero.suggestions(for: "おはよう").contains("ございます"))
    XCTAssertEqual(zero.suggestions(for: ""), [])
  }

  func testSingleKanjiDecoder() {
    let decoder = SingleKanjiDecoder(table: Self.engine.kanji)
    XCTAssertTrue(decoder.decode(reading: "あい").map(\.surface).contains("愛"))
    let predictions = Self.engine.predictor.predict(
      reading: "あい", pending: "", continuations: [], isExplicit: true
    ).map(\.surface)
    XCTAssertTrue(predictions.contains("愛"))
  }

  func testEnglishDecoder() {
    let decoder = EnglishDecoder(dictionary: Self.engine.converter.dictionary!)
    // "Web" is one of the few ASCII keys in the OSS dictionary.
    XCTAssertTrue(decoder.decode(key: "Web", limit: 10).contains { $0.surface == "Web" })
    XCTAssertTrue(decoder.decode(key: "Web", limit: 10, fullWidth: true).contains {
      $0.surface == "Ｗｅｂ"
    })
    XCTAssertEqual(decoder.decode(key: "にほん", limit: 10).count, 0)
  }

  func testSymbols() {
    func position(_ symbol: String, _ reading: String) -> Int {
      let segments = converter.convert(reading)
      XCTAssertEqual(segments.count, 1, reading)
      return segments[0].candidates.firstIndex(of: symbol) ?? Int.max
    }
    // On the first page of the candidate window.
    XCTAssertLessThan(position("…", "・・・"), 9)
    XCTAssertLessThan(position("…", "。。。"), 9)
    XCTAssertLessThan(position("→", "ー＞"), 9)
    XCTAssertLessThan(position("→", "やじるし"), 9)
    XCTAssertLessThan(position("※", "こめ"), 20)
    XCTAssertLessThan(position("…", "さんてんりーだー"), 9)
    // Words keep their place.
    let plain = Converter(
      dictionary: Dictionary(url: TestData.resources.appendingPathComponent("dictionary.mzd")))
    for reading in ["こめ", "ほし", "てん", "みぎ"] {
      XCTAssertEqual(
        converter.candidates(reading).prefix(2), plain.candidates(reading).prefix(2))
    }
    XCTAssertNil(converter.convert("こめ")[0].options.first { $0.text == "※" }!.hint)
    let segments = converter.convert("そうですね・・・")
    XCTAssertEqual(segments.map(\.reading), ["そうですね", "・・・"])
    XCTAssertEqual(Array(segments[1].candidates.prefix(2)), ["・・・", "…"])
    XCTAssertEqual(converter.top("えっ！？ほんと。。。"), plain.top("えっ！？ほんと。。。"))
  }

  func testUserWordsWithPunctuation() {
    let engine = TestData.engine(
      userDictionary: "s.\tMAIL\nーー\t-----\n[a]\tBOX\nあ。い\tDOT\nい.\t胃\t抑制単語\n")
    XCTAssertEqual(engine.converter.top("s。"), "MAIL")
    XCTAssertEqual(engine.converter.top("s."), "MAIL")
    XCTAssertEqual(engine.converter.top("ーー"), "-----")
    XCTAssertEqual(engine.converter.top("「a」"), "BOX")
    XCTAssertEqual(engine.userDictionary.predict(prefix: "あ.").map(\.surface), ["DOT"])
    XCTAssertTrue(engine.userDictionary.isSuppressed(reading: "い。", surface: "胃"))
    XCTAssertEqual(engine.converter.top("こーひー"), "コーヒー")
  }
}
