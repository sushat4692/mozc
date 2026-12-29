// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import XCTest

@testable import SushI

final class LearningTests: XCTestCase {
  private var url: URL!
  private var date = Date(timeIntervalSince1970: 1_800_000_000)

  override func setUp() {
    url = TestData.resources.appendingPathComponent("learning-\(UUID()).tsv")
  }

  private func makeStore() -> LearningStore {
    return LearningStore(fileURL: url, now: { self.date })
  }

  private func makeConverter(_ store: LearningStore) -> Converter {
    return Converter(
      dictionary: Dictionary(url: TestData.resources.appendingPathComponent("dictionary.mzd")),
      learning: store)
  }

  /// Commits `texts` as the user would, choosing them from the candidates.
  private func commit(
    _ converter: Converter, _ reading: String, _ texts: [String], lengths: [Int] = [],
    line: UInt = #line
  ) {
    let segments = converter.convert(reading, fixedLengths: lengths)
    XCTAssertEqual(segments.count, texts.count, line: line)
    var previous: String?
    for (index, (segment, text)) in zip(segments, texts).enumerated() {
      guard let choice = segment.candidates.firstIndex(of: text) else {
        return XCTFail("\(text) is not in \(segment.candidates)", line: line)
      }
      let hint = segment.options[choice].hint!
      converter.learning!.record(
        hint, after: previous, isCorrection: choice > 0 || index < lengths.count)
      converter.learning!.recordWidth(of: text)
      previous = hint.surface
    }
  }

  func testOneCorrectionIsEnough() {
    let converter = makeConverter(makeStore())
    XCTAssertEqual(converter.top("きしゃ"), "記者")
    commit(converter, "きしゃ", ["汽車"])
    XCTAssertEqual(converter.top("きしゃ"), "汽車")
    XCTAssertEqual(converter.top("きしゃにのる"), "汽車に乗る")
    for _ in 0..<5 { commit(converter, "きしゃ", ["汽車"]) }
    commit(converter, "きしゃ", ["貴社"])
    XCTAssertEqual(converter.top("きしゃ"), "貴社")
  }

  func testPrecedingWordSelectsHomophone() {
    let converter = makeConverter(makeStore())
    commit(converter, "かぜをひく", ["風邪を", "引く"])
    commit(converter, "ぴあのをひく", ["ピアノを", "弾く"])
    XCTAssertEqual(converter.top("かぜをひく"), "風邪を引く")
    XCTAssertEqual(converter.top("ぴあのをひく"), "ピアノを弾く")
    XCTAssertEqual(converter.convert("ひく", after: "風邪")[0].candidates[0], "引く")
    XCTAssertEqual(converter.convert("ひく", after: "ピアノ")[0].candidates[0], "弾く")
  }

  func testLearnsBoundaries() {
    let converter = makeConverter(makeStore())
    XCTAssertEqual(converter.convert("ここではきものをぬぐ")[0].reading, "ここでは")
    for _ in 0..<2 {
      commit(converter, "ここではきものをぬぐ", ["ここで", "履物を", "脱ぐ"], lengths: [3, 5])
    }
    XCTAssertEqual(converter.top("ここではきものをぬぐ"), "ここで履物を脱ぐ")
    // "きもの" itself is not affected.
    XCTAssertEqual(converter.top("きものをきる"), makeConverter(makeStore()).top("きものをきる"))
  }

  func testLearnsWordsMissingFromDictionary() {
    let converter = makeConverter(makeStore())
    commit(converter, "ぬるぽよ", ["ヌルポヨ"], lengths: [4])
    XCTAssertEqual(converter.top("ぬるぽよ"), "ヌルポヨ")
    XCTAssertEqual(
      Predictor(converter: converter).predict(
        reading: "ぬるぽ", pending: "", continuations: [], isExplicit: true
      ).map(\.surface).contains("ヌルポヨ"), true)
  }

  func testWidthPreference() {
    let converter = makeConverter(makeStore())
    commit(converter, "123", ["123"])
    XCTAssertEqual(converter.top("456"), "456")
    XCTAssertEqual(converter.top("abc"), "ａｂｃ")
    commit(converter, "7", ["７"])
    XCTAssertEqual(converter.top("456"), "４５６")
  }

  func testFile() throws {
    let store = makeStore()
    let converter = makeConverter(store)
    commit(converter, "きしゃ", ["汽車"])
    commit(converter, "0901234", ["0901234"])
    commit(converter, "secret", ["secret"])
    store.saveIfNeeded()
    store.waitForWrites()
    let text = try String(contentsOf: url, encoding: .utf8)
    XCTAssertTrue(text.contains("汽車"))
    XCTAssertFalse(text.contains("1234"))
    XCTAssertFalse(text.contains("secret"))
    let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions]
    XCTAssertEqual(mode as? Int, 0o600)

    XCTAssertEqual(makeConverter(makeStore()).top("きしゃ"), "汽車")
    date.addTimeInterval(181 * 86400)
    XCTAssertEqual(makeConverter(makeStore()).top("きしゃ"), "記者")
  }

  func testPauseAndClear() {
    let store = makeStore()
    let converter = makeConverter(store)
    store.isPaused = true
    commit(converter, "きしゃ", ["汽車"])
    XCTAssertEqual(converter.top("きしゃ"), "記者")
    store.waitForWrites()
    XCTAssertTrue(makeStore().isPaused)
    store.isPaused = false
    commit(converter, "きしゃ", ["汽車"])
    store.removeAll()
    store.waitForWrites()
    XCTAssertEqual(converter.top("きしゃ"), "記者")
    XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
  }

  func testLoadingWhilePausedKeepsHistory() throws {
    let store = makeStore()
    commit(makeConverter(store), "きしゃ", ["汽車"])
    store.isPaused = true
    store.waitForWrites()
    let saved = try String(contentsOf: url, encoding: .utf8)
    for _ in 0..<2 {
      let reloaded = makeStore()
      reloaded.waitForWrites()
      XCTAssertTrue(reloaded.isPaused)
      XCTAssertEqual(makeConverter(reloaded).top("きしゃ"), "汽車")
      XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), saved)
    }
  }

  func testLearnsSymbols() {
    let store = makeStore()
    let converter = Converter(
      dictionary: Dictionary(url: TestData.resources.appendingPathComponent("dictionary.mzd")),
      symbols: SymbolTable(
        url: TestData.resources.appendingPathComponent("symbol.tsv"),
        orderURL: TestData.resources.appendingPathComponent("ordering_rule.txt")),
      learning: store)
    commit(converter, "・・・", ["…"])
    XCTAssertEqual(converter.top("・・・"), "…")
    XCTAssertEqual(converter.top("そうですね・・・"), "そうですね…")
    commit(converter, "ー＞", ["→"])
    XCTAssertEqual(converter.top("ー＞"), "→")
    commit(converter, "・", ["／"])
    XCTAssertEqual(converter.top("・"), "／")
    XCTAssertEqual(converter.top("あ・い").contains("／"), false)
  }

  func testLimit() throws {
    let store = makeStore()
    let digits = Array("あいうえおかきくけこ")
    for number in 0..<21000 {
      date.addTimeInterval(1)
      let reading = String(String(number).map { digits[$0.wholeNumberValue!] })
      let word = LearnedWord(reading: reading, surface: "語" + reading)
      store.record(word, after: nil, isCorrection: false)
    }
    store.saveIfNeeded()
    store.waitForWrites()
    let count = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").count
    XCTAssertEqual(count, 18000)
  }

  // MARK: - Side effects

  private func evaluationReadings() throws -> [String] {
    let url = TestData.dictionaryDirectory.appendingPathComponent("evaluation.tsv")
    let readings = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
      .filter { !$0.hasPrefix("#") }
      .map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
      .filter { $0.count >= 5 }.map { $0[1] }
    return Array(Set(readings)).sorted()
  }

  private func changes(_ before: [String], _ after: [String], _ label: String) -> Int {
    let changed = zip(before, after).filter { $0 != $1 }
    print("\(label): \(changed.count) / \(before.count) changed")
    for (old, new) in changed { print("  \(old) -> \(new)") }
    return changed.count
  }

  /// Accepting the first candidate everywhere must not change conversion.
  func testAcceptingKeepsConversion() throws {
    let converter = makeConverter(makeStore())
    let readings = try evaluationReadings()
    let before = readings.map { converter.top($0) }
    for reading in readings {
      var previous: String?
      for segment in converter.convert(reading, after: nil) {
        let word = segment.options[0].hint!
        converter.learning!.record(word, after: previous, isCorrection: false)
        previous = word.surface
      }
    }
    XCTAssertLessThanOrEqual(changes(before, readings.map { converter.top($0) }, "accept all"), 3)
  }

  /// Choosing the second candidate in some sentences must leave sentences
  /// without those words alone.
  func testCorrectionsKeepOtherText() throws {
    let converter = makeConverter(makeStore())
    let readings = try evaluationReadings()
    let before = readings.map { converter.top($0) }
    var corrected: Set<String> = []
    for reading in readings.enumerated().filter({ $0.offset % 5 == 0 }).map(\.element) {
      guard let segment = converter.convert(reading).first, segment.options.count > 1 else {
        continue
      }
      let word = segment.options[1].hint!
      converter.learning!.record(word, after: nil, isCorrection: true)
      corrected.insert(word.reading)
    }
    let others = readings.indices.filter { index in
      !converter.convert(readings[index]).contains { segment in
        corrected.contains { segment.reading.hasPrefix($0) }
      }
    }
    print("corrected \(corrected.count) words, checking \(others.count) sentences")
    XCTAssertGreaterThan(others.count, 200)
    XCTAssertLessThanOrEqual(
      changes(others.map { before[$0] }, others.map { converter.top(readings[$0]) }, "others"), 5)
  }

  func testSpeedWithFullHistory() throws {
    let store = makeStore()
    let converter = makeConverter(store)
    let predictor = Predictor(converter: converter)
    let digits = Array("あいうえおかきくけこ")
    for number in 0..<18000 {
      let reading = String(String(number).map { digits[$0.wholeNumberValue!] })
      store.record(
        LearnedWord(reading: reading, surface: "語" + reading, isCustom: true), after: nil,
        isCorrection: false)
    }
    let readings = try evaluationReadings()
    func average(_ body: (String) -> Void) -> Double {
      let start = Date()
      readings.forEach(body)
      return Date().timeIntervalSince(start) * 1000 / Double(readings.count)
    }
    let conversion = average { _ = converter.convert($0) }
    let suggestion = average {
      _ = predictor.predict(
        reading: String($0.prefix(4)), pending: "", continuations: [], isExplicit: false)
    }
    print("full history: convert \(conversion) ms, suggest \(suggestion) ms")
    XCTAssertLessThan(conversion, 10)
    XCTAssertLessThan(suggestion, 10)
  }
}
