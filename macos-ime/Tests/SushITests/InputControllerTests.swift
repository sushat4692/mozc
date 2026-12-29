// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Cocoa
import InputMethodKit
import XCTest

@testable import SushI

private final class Client: NSObject, IMKTextInput {
  var out = ""
  var marked = ""
  var selectedModes: [String] = []
  var cursor = 0
  func insertText(_ s: Any!, replacementRange: NSRange) { out += s as! String; marked = "" }
  func setMarkedText(_ s: Any!, selectionRange: NSRange, replacementRange: NSRange) {
    cursor = selectionRange.location
    marked = (s as? NSAttributedString)?.string ?? s as! String
  }
  func selectedRange() -> NSRange { NSRange() }
  func markedRange() -> NSRange { NSRange() }
  func attributedSubstring(from: NSRange) -> NSAttributedString! { nil }
  func length() -> Int { 0 }
  func characterIndex(for: NSPoint, tracking: IMKLocationToOffsetMappingMode, inMarkedRange: UnsafeMutablePointer<ObjCBool>!) -> Int { 0 }
  func attributes(forCharacterIndex: Int, lineHeightRectangle: UnsafeMutablePointer<NSRect>!) -> [AnyHashable: Any]! { [:] }
  func validAttributesForMarkedText() -> [Any]! { [] }
  func overrideKeyboard(withKeyboardNamed: String!) {}
  func selectMode(_ mode: String!) { selectedModes.append(mode ?? "") }
  func supportsUnicode() -> Bool { true }
  func bundleIdentifier() -> String! { "test" }
  func windowLevel() -> CGWindowLevel { 0 }
  func supportsProperty(_: TSMDocumentPropertyTag) -> Bool { false }
  func uniqueClientIdentifierString() -> String! { "t" }
  func string(from: NSRange, actualRange: NSRangePointer!) -> String! { "" }
  func firstRect(forCharacterRange: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
}

private final class Panel: CandidateDisplay {
  var candidates: [Prediction] = []
  func hide() { candidates = [] }
  var context: ConversionContext?
  var typoSuggestion: String? { context?.typoSuggestion }
  func update(
    candidates: [Prediction], selectedIndex: Int?, characterIndex: Int,
    context: ConversionContext?, client: Any?
  ) {
    self.candidates = candidates
    self.context = context
  }
}

/// Sends key events straight to the controller.
final class InputControllerTests: XCTestCase {
  private static let keyCodes: [String: UInt16] = [
    "SP": 49, "RET": 36, "TAB": 48, "ESC": 53, "BS": 51, "DEL": 117, "HOME": 115, "END": 119,
    "EISU": 102, "KANA": 104, "L": 123, "R": 124, "D": 125, "U": 126,
    "F5": 96, "F6": 97, "F7": 98, "F8": 100, "F9": 101, "F10": 109,
  ]

  /// Every test starts without learned words.
  override func setUp() {
    Engine.shared = TestData.engine()
  }

  private var keepsLearning = false

  /// `keys` are separated by spaces: names from `keyCodes`, or text to type.
  /// "S-" adds Shift and BLUR leaves the text field. `cursor` is checked when
  /// given.
  private func type(
    _ keys: String, out: String, marked: String = "", cursor: Int? = nil,
    line: UInt = #line
  ) {
    if !keepsLearning { Engine.shared.learning.removeAll() }
    let client = Client()
    let controller = SushIInputController(server: nil, delegate: nil, client: nil)!
    controller.candidatePanel = Panel()
    for key in keys.split(separator: " ").map(String.init) {
      if key == "BLUR" {
        controller.commitComposition(client)
        continue
      }
      let shift = key.hasPrefix("S-")
      let name = shift ? String(key.dropFirst(2)) : key
      let strokes: [(code: UInt16, text: String)]
      if let code = Self.keyCodes[name] {
        strokes = [(code, name == "SP" ? " " : name.hasPrefix("F") ? "\u{F709}" : "\u{F700}")]
      } else {
        strokes = name.map { (0, String($0)) }
      }
      for stroke in strokes {
        let event = NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [], timestamp: 0,
          windowNumber: 0, context: nil, characters: stroke.text,
          charactersIgnoringModifiers: stroke.text, isARepeat: false, keyCode: stroke.code)
        _ = controller.handle(event, client: client)
      }
    }
    XCTAssertEqual(client.out, out, "committed by \(keys)", line: line)
    XCTAssertEqual(client.marked, marked, "marked by \(keys)", line: line)
    if let cursor = cursor { XCTAssertEqual(client.cursor, cursor, "cursor", line: line) }
  }

  func testTypos() {
    // Letters in the middle: the correction comes first, the original second.
    type("kaiginosiryouwookurimsu SP RET", out: "会議の資料を送ります")
    type("kaiginosiryouwookurimsu SP ESC", out: "", marked: "かいぎのしりょうをおくりmす")
    type("kaiginosiryouwookurimsu SP BS", out: "", marked: "かいぎのしりょうをおくりm")
    type("kaiginosiryouwookurimsu SP ESC SP RET a", out: "会議の資料を送ります", marked: "あ")
    type("kaiginosiryouwookurimsu SP BLUR kyouha SP ESC", out: "会議の資料を送ります", marked: "きょうは")
    type("kaiginosiryouwookurimsu RET", out: "かいぎのしりょうをおくりmす")
    // Otherwise nothing changes unless the user chooses the correction.
    type("arigatougozainasu SP RET", out: "ありがとうございなす")
    type("arigatougozainasu SP SP RET", out: "ありがとうございます")
    type("puranbde SP RET", out: "プランｂで")
    type("puranbde SP SP RET", out: "プランで")
  }

  func testTypoCandidates() {
    for keys in ["arigatougozainasu", "osewaninatteorimsu", "kaiginosiryouwookurimsu", "sirnaihitogairu"] {
      let client = Client()
      let controller = SushIInputController(server: nil, delegate: nil, client: nil)!
      let panel = Panel()
      controller.candidatePanel = panel
      func press(_ code: UInt16, _ text: String) {
        let event = NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
          context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false,
          keyCode: code)
        _ = controller.handle(event, client: client)
      }
      for key in keys { press(0, String(key)) }
      press(49, " ")
      let first = client.marked
      // Look for the bunsetsu with the correction and choose it.
      for _ in 0..<8 where !panel.candidates.contains(where: { $0.correctedReading != nil }) {
        press(124, "\u{F703}")
      }
      let candidates = panel.candidates
      guard candidates.count > 1, candidates[1].correctedReading != nil else {
        XCTFail("no correction of \(keys)")
        continue
      }
      press(49, " ")
      let second = client.marked
      press(124, "\u{F703}")
      press(123, "\u{F702}")
      XCTAssertEqual(client.marked, second, keys)
      press(126, "\u{F700}")
      XCTAssertEqual(client.marked, first, keys)
      press(49, " ")
      press(36, "\r")
      XCTAssertEqual(client.out, second, keys)
    }
  }

  /// A mistake in a bunsetsu that is not focused is announced as well.
  func testTypoSuggestionElsewhere() {
    let client = Client()
    let controller = SushIInputController(server: nil, delegate: nil, client: nil)!
    let panel = Panel()
    controller.candidatePanel = panel
    func press(_ code: UInt16, _ text: String) {
      let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false,
        keyCode: code)
      _ = controller.handle(event, client: client)
    }
    for key in "kyouhaarigatougozainasu" { press(0, String(key)) }
    press(49, " ")
    XCTAssertFalse(panel.candidates.contains(where: \.isTypoSuggestion))
    XCTAssertEqual(panel.typoSuggestion, "ありがとうございます")
    XCTAssertEqual(panel.context?.parts.joined(), client.marked)
    XCTAssertEqual(panel.context?.focusedPart, 0)
    press(124, "\u{F703}")
    XCTAssertTrue(panel.candidates[1].isTypoSuggestion)
    XCTAssertNil(panel.typoSuggestion)
    press(49, " ")
    // The correction replaces several bunsetsu.
    XCTAssertEqual(panel.context?.parts, ["今日は", "ありがとうございます"])
    XCTAssertEqual(panel.context?.focusedPart, 1)
    press(123, "\u{F702}")
    XCTAssertNil(panel.typoSuggestion, "already chosen")
    press(36, "\r")
    XCTAssertEqual(client.out, "今日はありがとうございます")
  }

  func testConversion() {
    type("kyouhaiitenkidesu SP RET", out: "今日はいい天気です")
    type("kyouhaiitenkidesu SP R SP", out: "", marked: "今日は良い天気です")
    type("kyouhaiitenkidesu SP R SP U RET", out: "今日はいい天気です")
    type("kyouhaiitenkidesu SP R S-SP S-SP D D RET", out: "今日はいい天気です")
    type("kyouhaiitenkidesu SP 2 2", out: "きょうは良い天気です")
    type("kokodehakimonowo SP S-L", out: "", marked: "ここでは着物を")
    type("gakkou SP S-R RET", out: "学校")
    type("gakkou SP ESC", out: "", marked: "がっこう")
    type("toukyou RET", out: "とうきょう")
    type("a/b", out: "", marked: "あ・b")
    type("/ RET", out: "・")
    type("kyouha SP BLUR", out: "今日は")
    type("kanji SP a", out: "感じ", marked: "あ")
    type("toukyou BS BS BS BS BS", out: "")
  }

  func testPrediction() {
    type("toukyou TAB", out: "", marked: "東京")
    type("toukyou TAB TAB RET", out: "東京都")
    type("nihong TAB BS", out: "", marked: "にほん")
    type("nihong TAB ESC", out: "", marked: "にほんg")
    type("nihong TAB RET", out: "日本語")
    type("nihong TAB F10", out: "", marked: "nihong")
  }

  func testNN() {
    // "nn" is ん at once, so typing another key starts a new kana.
    type("wann", out: "", marked: "わん")
    type("wanna", out: "", marked: "わんあ")
    type("kanna", out: "", marked: "かんあ")
    type("konnnichiwa", out: "", marked: "こんにちわ")
    type("n", out: "", marked: "n")
    type("nn", out: "", marked: "ん")
  }

  func testFunctionKeys() {
    type("konnichiha F10", out: "", marked: "konnichiha")
    type("gakkou F7 RET", out: "ガッコウ")
    type("gakkou F8 RET", out: "ｶﾞｯｺｳ")
    type("gakkou F9 RET", out: "ｇａｋｋｏｕ")
    type("gakkou F10 RET", out: "gakkou")
    type("gakkou F10 F10 RET", out: "GAKKOU")
    type("gakkou F10 F10 F10 RET", out: "Gakkou")
    type("gakkou F10 F10 F10 F10 F6 RET", out: "がっこう")
    type("iPhone F10 RET", out: "iPhone")
    type("apple F10 RET", out: "apple")
    type("kan F10 RET", out: "kan")
    type("kya BS F10 RET", out: "ki")
    type("ra-men F8 RET", out: "ﾗｰﾒﾝ")
    type("kyouhaiitenkidesu SP R F7 RET", out: "今日はイイテンキデス")
    type("kyouhaiitenkidesu SP R F10 RET", out: "今日はiitenkidesu")
    type("gakkou SP F10 SP", out: "", marked: "学校")
    type("ka F5", out: "", marked: "か")
    type("F7", out: "")
    type("iPhone F10 F10 F10 RET", out: "iphone")
    type("gakkou F9 F9 F8 RET", out: "GAKKOU")
    type("gakkou F7 F8 RET", out: "ｶﾞｯｺｳ")
  }

  func testASCIIMode() {
    type("S-T est RET", out: "Test")
    type("S-T est SP ka", out: "Test", marked: "か")
    type("S-T est SP S-A b SP ka RET", out: "TestAbか")
  }

  func testEnglishInputMode() {
    let client = Client()
    let controller = SushIInputController(server: nil, delegate: nil, client: nil)!
    controller.candidatePanel = Panel()
    func press(_ code: UInt16, _ text: String) -> Bool {
      let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false,
        keyCode: code)!
      return controller.handle(event, client: client)
    }
    XCTAssertTrue(press(0, "k"))
    XCTAssertTrue(press(0, "a"))
    XCTAssertEqual(client.marked, "か")
    // Eisu commits the composition and switches to English.
    XCTAssertTrue(press(102, "a"))
    XCTAssertEqual(client.out, "か")
    XCTAssertEqual(client.marked, "")
    XCTAssertEqual(client.selectedModes.last, "com.apple.inputmethod.Roman")
    // English keys are handled by the application.
    XCTAssertFalse(press(0, "a"))
    XCTAssertFalse(press(49, " "))
    XCTAssertFalse(press(51, "\u{7f}"))
    XCTAssertEqual(client.out, "か")
    // Kana returns to Japanese.
    XCTAssertTrue(press(104, "a"))
    XCTAssertEqual(client.selectedModes.last, "com.apple.inputmethod.Japanese")
    XCTAssertTrue(press(0, "t"))
    XCTAssertTrue(press(0, "o"))
    XCTAssertEqual(client.marked, "と")
    // The system can also change the mode.
    controller.setValue("com.apple.inputmethod.Roman", forTag: 0, client: client)
    XCTAssertEqual(client.out, "かと")
    XCTAssertFalse(press(0, "x"))
    controller.setValue("com.apple.inputmethod.Japanese", forTag: 0, client: client)
    XCTAssertTrue(press(0, "k"))
    XCTAssertTrue(press(0, "a"))
    XCTAssertEqual(client.marked, "か")
  }

  func testSymbolWidth() {
    type("a! RET", out: "あ！")
    type("a? F10 RET", out: "a?")
    type("123 RET", out: "123")
    type("123 SP SP RET", out: "123")
  }

  func testEditingWhileTyping() {
    type("kakiku L", out: "", marked: "かきく", cursor: 2)
    type("kakiku L L sa RET", out: "かさきく")
    type("kakiku L BS RET", out: "かく")
    type("kakiku L DEL RET", out: "かき")
    type("kakiku HOME a END i RET", out: "あかきくい")
    type("kakiku L s", out: "", marked: "かきsく", cursor: 3)
    type("kan L RET", out: "かん")
    type("L", out: "")
    type("kakiku HOME BS RET", out: "かきく")
    type("kyaku L L na F10 RET", out: "kinaxyaku".replacingOccurrences(of: "xya", with: "lya"))
    type("kyaku L L R R F10 RET", out: "kyaku")
    type("kyouhaiitenki L L SP ESC", out: "", marked: "きょうはいいてんき", cursor: 9)
  }

  func testLearning() {
    keepsLearning = true
    type("kisha SP SP RET", out: Engine.shared.converter.candidates("きしゃ")[1])
    let learned = Engine.shared.converter.top("きしゃ")
    type("kisha SP RET", out: learned)
    type("kisha SP SP BLUR", out: Engine.shared.converter.candidates("きしゃ")[1])
    XCTAssertNotEqual(Engine.shared.converter.top("きしゃ"), learned)
    type("gakkou F10 RET", out: "gakkou")
    XCTAssertEqual(Engine.shared.converter.top("がっこう"), "学校")
  }

  func testClearingTakesTwoSelections() {
    keepsLearning = true
    type("kisha SP SP RET", out: Engine.shared.converter.candidates("きしゃ")[1])
    let learned = Engine.shared.converter.top("きしゃ")
    let controller = SushIInputController(server: nil, delegate: nil, client: nil)!
    controller.clearLearning(nil)
    XCTAssertEqual(Engine.shared.converter.top("きしゃ"), learned)
    controller.clearLearning(nil)
    XCTAssertNotEqual(Engine.shared.converter.top("きしゃ"), learned)
  }

  /// What the README promises not to store.
  func testStoresNoSentencesOrTypedLetters() throws {
    keepsLearning = true
    let url = TestData.resources.appendingPathComponent("learning-\(UUID()).tsv")
    let user = TestData.resources.appendingPathComponent("user-\(UUID()).tsv")
    Engine.shared = Engine(
      resources: TestData.resources, userDictionaryURL: user, learningURL: url)
    let sentence = Engine.shared.converter.convertWhole("きょうはいいてんきです", limit: 1)[0].text
    type("kyouhaiitenkidesu TAB RET", out: sentence)
    let secret = Engine.shared.converter.top("hunter")
    type("S-H unter RET", out: "Hunter")
    type("kisha SP SP RET", out: Engine.shared.converter.candidates("きしゃ")[1])
    Engine.shared.learning.record(
      LearnedWord(reading: String(repeating: "あ", count: 21), surface: "長文"), after: nil,
      isCorrection: true)
    Engine.shared.learning.saveIfNeeded()
    Engine.shared.learning.waitForWrites()
    let text = try String(contentsOf: url, encoding: .utf8)
    XCTAssertTrue(text.contains("きしゃ"))
    for forbidden in [sentence, "きょうはいいてんきです", secret, "unter", "長文"] {
      XCTAssertFalse(text.contains(forbidden), forbidden)
    }
    XCTAssertFalse(
      LearningStore.isLearnable(LearnedWord(reading: "secret", surface: "secret")))
  }

  func testZeroQueryPrediction() {
    let committed = Engine.shared.converter.top("ありがとう")
    type("arigatou SP RET", out: committed)
    type("arigatou SP RET TAB", out: committed, marked: "。")
    type("arigatou SP RET TAB RET", out: committed + "。")
  }

  func testEllipsis() {
    type("/// SP SP RET", out: "…")
    type("soudesune/// SP R SP RET", out: "そうですね…")
  }
}
