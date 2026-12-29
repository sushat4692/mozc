// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import XCTest

@testable import SushI
@testable import SushIDictionary

final class WordListTests: XCTestCase {
  private var url: URL!

  override func setUp() {
    url = TestData.resources.appendingPathComponent("words-\(UUID()).tsv")
  }

  private func write(_ text: String) throws {
    try text.write(to: url, atomically: true, encoding: .utf8)
  }
  private var text: String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }

  func testKeepsOtherLines() throws {
    try write("# メモ\nもずく\tSushI\n\n壊れた行\nえもい\tエモい\t形容詞\tメモ\n")
    var list = WordList(fileURL: url)
    try list.reload()
    XCTAssertEqual(list.entries.map(\.surface), ["SushI", "エモい"])
    var changed = list.entries[0]
    changed.surface = "Mozc"
    try list.replace(list.entries[0], with: changed)
    try list.add(WordEntry(reading: "ぐぐる", surface: "ググる", partOfSpeech: "動詞ラ行五段"))
    try list.remove([list.entries[1]])
    XCTAssertEqual(text, "# メモ\nもずく\tMozc\n\n壊れた行\nぐぐる\tググる\t動詞ラ行五段\n")
  }

  func testKeepsWordsAddedByInputMethod() throws {
    try write("あ\t亜\n")
    var list = WordList(fileURL: url)
    try list.reload()
    let old = list.entries[0]
    let dictionary = UserDictionary(fileURL: url)
    dictionary.add(reading: "い", surface: "胃")
    try list.remove([old])
    XCTAssertEqual(text, "い\t胃\n")
    try list.add(WordEntry(reading: "う", surface: "鵜"))
    dictionary.reload()
    XCTAssertEqual(dictionary.lookup(reading: "う").map(\.surface), ["鵜"])
  }

  func testNeverOverwritesUnreadableFile() throws {
    let data = Data([0x82, 0xA0, 0x09, 0x88, 0x9F, 0x0A])  // Shift_JIS
    try data.write(to: url)
    var list = WordList(fileURL: url)
    XCTAssertThrowsError(try list.add(WordEntry(reading: "う", surface: "鵜")))
    XCTAssertEqual(try Data(contentsOf: url), data)
  }

  func testKeepsSymbolicLink() throws {
    let link = url.appendingPathExtension("link")
    try write("あ\t亜\n")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
    var list = WordList(fileURL: link)
    try list.add(WordEntry(reading: "う", surface: "鵜"))
    XCTAssertEqual(text, "あ\t亜\nう\t鵜\n")
    XCTAssertNoThrow(try FileManager.default.destinationOfSymbolicLink(atPath: link.path))
  }

  func testRejectsDuplicates() throws {
    try write("あ\t亜\n")
    var list = WordList(fileURL: url)
    XCTAssertThrowsError(try list.add(WordEntry(reading: "あ", surface: "亜")))
    // Changing only the comment of a word is not a duplicate.
    var changed = list.entries[0]
    changed.comment = "メモ"
    try list.replace(list.entries[0], with: changed)
    XCTAssertEqual(text, "あ\t亜\t\tメモ\n")
  }

  func testInputIsCleaned() {
    let entry = WordEntry(reading: " あ\tい\n", surface: "亜")
    XCTAssertEqual(entry.normalized.reading, "あ い")
    XCTAssertFalse(WordEntry(reading: "#あ", surface: "亜").canBeSaved)
    XCTAssertFalse(WordEntry(reading: " ", surface: "亜").canBeSaved)
  }

  func testPartsOfSpeech() {
    let list = PartOfSpeechList(url: TestData.resources.appendingPathComponent("user_pos.tsv"))
    XCTAssertTrue(list.names.contains("動詞ラ行五段"))
    func warning(_ reading: String, _ surface: String, _ name: String) -> String? {
      return list.warning(
        for: WordEntry(reading: reading, surface: surface, partOfSpeech: name))
    }
    XCTAssertNil(warning("ぐぐる", "ググる", "動詞ラ行五段"))
    XCTAssertNotNil(warning("ぐぐ", "ググ", "動詞ラ行五段"))
    XCTAssertNil(warning("やってくる", "やって来る", "動詞カ変"))
    XCTAssertNil(warning("さとう", "佐藤", "姓"))
    XCTAssertNotNil(warning("漢字", "漢字", ""))
    XCTAssertNil(warning("もずく", "SushI", ""))
  }

  // MARK: - Import

  private let partsOfSpeech = PartOfSpeechList(
    url: TestData.resources.appendingPathComponent("user_pos.tsv"))

  private func read(_ data: Data) throws -> WordImport {
    return try WordImport(data: data, partsOfSpeech: partsOfSpeech)
  }

  func testImportsMozcExport() throws {
    let file = try read(
      Data(
        """
        # コメント
        ぐぐる\tググる\t動詞ラ行五段\t検索する\r
        ｶﾞｯｺｳ\t学校\t名詞\t
        コーヒー\t珈琲\t名詞:ja\t
        ＡＢｃ\tえーびーしー\t品詞なし\t
        ひみつ\t秘密\tサジェストのみ\t
        いや\t嫌\t抑制単語\t

        へん\t変\t知らない品詞\t
        タブなし
        """.utf8))
    XCTAssertEqual(file.entries.map(\.reading), ["ぐぐる", "がっこう", "こーひー", "ABc", "ひみつ", "いや"])
    XCTAssertEqual(
      file.entries.map(\.partOfSpeech),
      ["動詞ラ行五段", "名詞", "名詞", "品詞なし", "サジェストのみ", "抑制単語"])
    XCTAssertEqual(file.entries[0].comment, "検索する")
    XCTAssertEqual(file.skippedLines, [9, 10])
  }

  func testImportEncodings() throws {
    let text = "がっこう\t学校\t名詞\t\n"
    let bom = Data([0xEF, 0xBB, 0xBF])
    for data in [
      Data(text.utf8), bom + Data(text.utf8), text.data(using: .utf16)!,
      text.data(using: .shiftJIS)!,
    ] {
      let entry = try read(data).entries[0]
      XCTAssertEqual([entry.reading, entry.surface, entry.partOfSpeech], ["がっこう", "学校", "名詞"])
    }
    XCTAssertThrowsError(try read(Data("ただの文章".utf8)))
    XCTAssertThrowsError(try read(Data()))
  }

  func testImportSkipsRegisteredWords() throws {
    try write("# メモ\nガッコウ\t学校\t名詞\n")
    let file = try read(Data("がっこう\t学校\t名詞\t\nい\t胃\t名詞\t\nい\t胃\t名詞\t\n".utf8))
    var list = WordList(fileURL: url)
    try list.add(contentsOf: file.entries)
    XCTAssertEqual(text, "# メモ\nガッコウ\t学校\t名詞\nい\t胃\t名詞\n")
    try list.add(contentsOf: file.entries)
    XCTAssertEqual(list.entries.count, 2)
  }

  func testLargeImport() throws {
    let digits = Array("あいうえおかきくけこ")
    let lines = (0..<20000).map { number in
      let reading = String(String(number).map { digits[$0.wholeNumberValue!] })
      return "\(reading)\t語\(number)\t名詞\t\n"
    }
    func time(_ body: () throws -> Void) rethrows -> Double {
      let start = Date()
      try body()
      return Date().timeIntervalSince(start)
    }
    var list = WordList(fileURL: url)
    let importing = try time { try list.add(contentsOf: read(Data(lines.joined().utf8)).entries) }
    var dictionary: UserDictionary!
    let loading = time { dictionary = UserDictionary(fileURL: url) }
    XCTAssertEqual(dictionary.predict(prefix: "いいいい").map(\.surface).first, "語1111")
    XCTAssertEqual(dictionary.predict(prefix: "いいいい").count, 11)
    let searching = time { for _ in 0..<1000 { _ = dictionary.predict(prefix: "いいいい") } }
    print("20000 words: import \(importing) s, load \(loading) s, search \(searching) ms")
    XCTAssertLessThan(importing, 5)
    XCTAssertLessThan(loading, 1)
    XCTAssertLessThan(searching, 1)
  }
}
