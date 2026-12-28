import Cocoa
import InputMethodKit
import XCTest

@testable import MozcLite

private final class Client: NSObject, IMKTextInput {
  var out = ""
  var marked = ""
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
  func selectMode(_: String!) {}
  func supportsUnicode() -> Bool { true }
  func bundleIdentifier() -> String! { "test" }
  func windowLevel() -> CGWindowLevel { 0 }
  func supportsProperty(_: TSMDocumentPropertyTag) -> Bool { false }
  func uniqueClientIdentifierString() -> String! { "t" }
  func string(from: NSRange, actualRange: NSRangePointer!) -> String! { "" }
  func firstRect(forCharacterRange: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
}

private final class Panel: CandidateDisplay {
  var candidates: [String] = []
  func hide() { candidates = [] }
  func update(candidates: [String], selectedIndex: Int?, characterIndex: Int, client: Any?) {
    self.candidates = candidates
  }
}

/// Sends key events straight to the controller.
final class InputControllerTests: XCTestCase {
  private static let keyCodes: [String: UInt16] = [
    "SP": 49, "RET": 36, "TAB": 48, "ESC": 53, "BS": 51, "DEL": 117, "HOME": 115, "END": 119,
    "EISU": 102, "KANA": 104, "L": 123, "R": 124, "D": 125, "U": 126,
    "F5": 96, "F6": 97, "F7": 98, "F8": 100, "F9": 101, "F10": 109,
  ]

  override class func setUp() {
    Engine.shared = TestData.engine()
  }

  /// `keys` are separated by spaces: names from `keyCodes`, or text to type.
  /// "S-" adds Shift and BLUR leaves the text field. `cursor` is checked when
  /// given.
  private func type(
    _ keys: String, out: String, marked: String = "", cursor: Int? = nil,
    line: UInt = #line
  ) {
    let client = Client()
    let controller = MozcLiteInputController(server: nil, delegate: nil, client: nil)!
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
    type("EISU ab SP cd", out: "abcd")
    type("S-T est EISU ab SP cd", out: "Testabcd")
    type("EISU ab KANA S-T SP ka", out: "abT", marked: "か")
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
}
