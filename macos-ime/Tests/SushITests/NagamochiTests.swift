// Copyright 2026 the SushI authors
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Cocoa
import InputMethodKit
import XCTest

@testable import SushI

private final class ContextClient: NSObject, IMKTextInput {
  var committed: String
  var marked = ""
  var out = ""
  var selectedRangeOverride: NSRange?
  var attributedSubstringResult: NSAttributedString? = nil
  var attributedSubstringCalls = 0
  var selectedModes: [String] = []

  init(committed: String, supportsSurroundingText: Bool = true) {
    self.committed = committed
    if !supportsSurroundingText {
      selectedRangeOverride = NSRange(location: NSNotFound, length: NSNotFound)
    }
  }

  func insertText(_ s: Any!, replacementRange: NSRange) {
    out += s as! String
    marked = ""
  }

  func setMarkedText(_ s: Any!, selectionRange: NSRange, replacementRange: NSRange) {
    marked = (s as? NSAttributedString)?.string ?? s as! String
  }

  func selectedRange() -> NSRange {
    if let selectedRangeOverride { return selectedRangeOverride }
    return NSRange(location: committed.utf16.count + marked.utf16.count, length: 0)
  }

  func markedRange() -> NSRange {
    if marked.isEmpty { return NSRange(location: NSNotFound, length: NSNotFound) }
    return NSRange(location: committed.utf16.count, length: marked.utf16.count)
  }

  func attributedSubstring(from range: NSRange) -> NSAttributedString! {
    attributedSubstringCalls += 1
    let full = committed + marked
    guard range.location >= 0, range.length >= 0,
      range.location + range.length <= full.utf16.count
    else { return nil }
    if selectedRangeOverride?.location == NSNotFound { return attributedSubstringResult }
    return NSAttributedString(string: (full as NSString).substring(with: range))
  }

  func length() -> Int { (committed + marked).utf16.count }
  func characterIndex(for: NSPoint, tracking: IMKLocationToOffsetMappingMode, inMarkedRange: UnsafeMutablePointer<ObjCBool>!) -> Int { 0 }
  func attributes(forCharacterIndex: Int, lineHeightRectangle: UnsafeMutablePointer<NSRect>!) -> [AnyHashable: Any]! { [:] }
  func validAttributesForMarkedText() -> [Any]! { [] }
  func overrideKeyboard(withKeyboardNamed: String!) {}
  func selectMode(_ mode: String!) { selectedModes.append(mode ?? "") }
  func supportsUnicode() -> Bool { true }
  func bundleIdentifier() -> String! { "test" }
  func windowLevel() -> CGWindowLevel { 0 }
  func supportsProperty(_: TSMDocumentPropertyTag) -> Bool { false }
  func uniqueClientIdentifierString() -> String! { "test" }
  func string(from: NSRange, actualRange: NSRangePointer!) -> String! { "" }
  func firstRect(forCharacterRange: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
}

private final class NagamochiPanel: CandidateDisplay {
  var candidates: [Prediction] = []
  var selectedIndex: Int?
  var context: ConversionContext?
  var hidden = false
  func hide() {
    candidates = []
    context = nil
    hidden = true
  }
  func update(
    candidates: [Prediction], selectedIndex: Int?, characterIndex: Int,
    context: ConversionContext?, client: Any?
  ) {
    self.candidates = candidates
    self.selectedIndex = selectedIndex
    self.context = context
    self.hidden = false
  }
}

private final class FakeNagamochi: NagamochiProviding {
  var prewarmCount = 0
  var requests: [(reading: String, context: String)] = []
  private var completion: ((String?) -> Void)?
  var runtimeInfo = LLMRuntimeInfo(state: .stopped, available: true, detail: "test")

  func prewarm() { prewarmCount += 1 }
  func stop() {}

  func predict(
    reading: String, context: String, completion: @escaping (String?) -> Void
  ) {
    requests.append((reading, context))
    self.completion = completion
  }

  func finish(_ result: String?) {
    let callback = completion
    completion = nil
    callback?(result)
  }
}

final class NagamochiTests: XCTestCase {
  private static let keyCodes: [String: UInt16] = [
    "SP": 49, "RET": 36, "TAB": 48, "ESC": 53, "BS": 51, "R": 124, "L": 123, "D": 125,
  ]

  private func press(
    _ controller: SushIInputController, _ client: ContextClient, _ keys: String
  ) {
    for key in keys.split(separator: " ").map(String.init) {
      if let code = Self.keyCodes[key] {
        let text = key == "SP" ? " " : key
        let event = NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
          context: nil, characters: text, charactersIgnoringModifiers: text,
          isARepeat: false, keyCode: code)
        _ = controller.handle(event, client: client)
      } else {
        for ch in key {
          let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: String(ch), charactersIgnoringModifiers: String(ch),
            isARepeat: false, keyCode: 0)
          _ = controller.handle(event, client: client)
        }
      }
    }
  }

  private func makeController(
    committed: String = "病院で"
  ) -> (SushIInputController, ContextClient, NagamochiPanel, FakeNagamochi) {
    let engine = TestData.engine()
    let fake = FakeNagamochi()
    engine.nagamochi = fake
    Engine.shared = engine
    let client = ContextClient(committed: committed)
    let controller = SushIInputController(server: nil, delegate: nil, client: nil)!
    let panel = NagamochiPanel()
    controller.candidatePanel = panel
    return (controller, client, panel, fake)
  }

  func testPromptFormat() {
    XCTAssertEqual(
      NagamochiProtocol.prompt(reading: "いしにみてもらう", context: "病院で"),
      "\u{EE02}病院で\u{EE00}イシニミテモラウ\u{EE01}")
    XCTAssertNil(NagamochiProtocol.prompt(reading: "いし", context: " \n\t"))
    XCTAssertNil(NagamochiProtocol.prompt(reading: "いし", context: "<s>"))
  }

  func testPromptUsesLastFortyCharactersAndNormalizesSpaces() {
    let context = String(repeating: "あ", count: 10) + " " + String(repeating: "い", count: 39)
    let prompt = NagamochiProtocol.prompt(reading: "ひく", context: context)!
    XCTAssertTrue(prompt.hasPrefix("\u{EE02}"))
    XCTAssertTrue(prompt.contains("\u{3000}"))
    let left = String(prompt.dropFirst().prefix(40))
    XCTAssertEqual(left, String(context.suffix(40)).replacingOccurrences(of: " ", with: "\u{3000}"))
    XCTAssertTrue(prompt.hasSuffix("\u{EE00}ヒク\u{EE01}"))
  }

  func testResponseValidation() {
    func data(_ content: String, stop: String = "eos", truncated: Bool = false) -> Data {
      return try! JSONSerialization.data(withJSONObject: [
        "content": content, "stop_type": stop, "truncated": truncated,
      ])
    }
    XCTAssertEqual(NagamochiProtocol.parse(response: data("医師に診てもらう")), "医師に診てもらう")
    XCTAssertEqual(
      NagamochiProtocol.parse(response: data(" 医師に診てもらう ", stop: "word", truncated: false)),
      "医師に診てもらう")
    XCTAssertNil(NagamochiProtocol.parse(response: data("医師\nに", stop: "word")))
    XCTAssertNil(NagamochiProtocol.parse(response: data("", stop: "eos")))
    XCTAssertNil(NagamochiProtocol.parse(response: data("医師", stop: "limit")))
    XCTAssertNil(NagamochiProtocol.parse(response: data("医師", stop: "eos", truncated: true)))
    XCTAssertNil(NagamochiProtocol.parse(response: data("医師\nに")))
    XCTAssertNil(NagamochiProtocol.parse(response: data("医師\u{EE00}に")))
    XCTAssertNil(NagamochiProtocol.parse(response: Data("not json".utf8)))
  }

  func testAddsContextCandidateWithoutChangingFirstCandidate() {
    let (controller, client, panel, fake) = makeController()
    press(controller, client, "ishinimitemorau")
    press(controller, client, "SP")
    XCTAssertEqual(fake.requests.count, 1)
    XCTAssertEqual(fake.requests[0].reading, "いしにみてもらう")
    XCTAssertEqual(fake.requests[0].context, "病院で")
    guard !panel.candidates.isEmpty else { return XCTFail("no candidates") }
    let first = panel.candidates[0].surface
    let firstMarked = client.marked
    XCTAssertNotEqual(first, "医師に診てもらう")
    XCTAssertEqual(firstMarked, "医師に見てもらう")

    fake.finish("医師に診てもらう")
    XCTAssertEqual(panel.candidates[0].surface, first)
    XCTAssertEqual(panel.candidates[1].surface, "医師に診てもらう")
    XCTAssertEqual(panel.candidates[1].note, "AI")
    XCTAssertEqual(client.marked, firstMarked)

    press(controller, client, "SP")
    XCTAssertEqual(client.marked, "医師に診てもらう")
    press(controller, client, "RET")
    XCTAssertEqual(client.out, "医師に診てもらう")
  }

  func testDoesNotAddCandidateWithoutContext() {
    let (controller, client, panel, fake) = makeController(committed: "")
    press(controller, client, "ishinimitemorau")
    press(controller, client, "SP")
    XCTAssertTrue(fake.requests.isEmpty)
    let count = panel.candidates.count
    fake.finish("医師に診てもらう")
    XCTAssertEqual(panel.candidates.count, count)
  }

  func testDoesNotCallWhenClientCannotReadSurroundingText() {
    let engine = TestData.engine()
    let fake = FakeNagamochi()
    engine.nagamochi = fake
    Engine.shared = engine
    let client = ContextClient(committed: "病院で", supportsSurroundingText: false)
    client.attributedSubstringResult = nil
    let controller = SushIInputController(server: nil, delegate: nil, client: nil)!
    let panel = NagamochiPanel()
    controller.candidatePanel = panel
    press(controller, client, "ishinimitemorau")
    press(controller, client, "SP")
    XCTAssertTrue(fake.requests.isEmpty)
  }


  func testBundledServiceWithLocalRuntime() throws {
    guard ProcessInfo.processInfo.environment["SUSHI_NAGAMOCHI_INTEGRATION"] == "1" else {
      throw XCTSkip("Set SUSHI_NAGAMOCHI_INTEGRATION=1 and stage build/nagamochi to run")
    }
    let directory = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("build/nagamochi")
    guard let service = NagamochiService(directory: directory) else {
      return XCTFail("missing staged nagamochi runtime")
    }
    XCTAssertEqual(service.runtimeInfo.state, .stopped)
    service.prewarm()
    let done = expectation(description: "nagamochi result")
    var result: String?
    var attempts = 0
    func tryOnce() {
      service.predict(reading: "いしにみてもらう", context: "病院で") { value in
        if let value {
          result = value
          done.fulfill()
        } else if attempts < 40 {
          attempts += 1
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: tryOnce)
        } else {
          done.fulfill()
        }
      }
    }
    tryOnce()
    wait(for: [done], timeout: 20)
    XCTAssertEqual(service.runtimeInfo.state, .running)
    service.stop()
    XCTAssertEqual(service.runtimeInfo.state, .stopped)
    service.prewarm()
    XCTAssertEqual(service.runtimeInfo.state, .stopped)
    XCTAssertEqual(result, "医師に診てもらう")
  }

  func testSkipsDuplicateAndStaleResponses() {
    let (controller, client, panel, fake) = makeController()
    press(controller, client, "ishinimitemorau")
    press(controller, client, "SP")
    let count = panel.candidates.count
    let first = panel.candidates[0].surface
    fake.finish(first)
    XCTAssertEqual(panel.candidates.count, count)

    // A response after cancelling conversion must not be inserted.
    press(controller, client, "ESC")
    fake.finish("医師に診てもらう")
    XCTAssertTrue(panel.hidden)
  }
}
