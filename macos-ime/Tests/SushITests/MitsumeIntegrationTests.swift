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
  var selectedModes: [String] = []

  init(committed: String) { self.committed = committed }

  func insertText(_ s: Any!, replacementRange: NSRange) {
    out += s as! String
    marked = ""
  }

  func setMarkedText(_ s: Any!, selectionRange: NSRange, replacementRange: NSRange) {
    marked = (s as? NSAttributedString)?.string ?? s as! String
  }

  func selectedRange() -> NSRange {
    return NSRange(location: committed.utf16.count + marked.utf16.count, length: 0)
  }

  func markedRange() -> NSRange {
    if marked.isEmpty { return NSRange(location: NSNotFound, length: NSNotFound) }
    return NSRange(location: committed.utf16.count, length: marked.utf16.count)
  }

  func attributedSubstring(from range: NSRange) -> NSAttributedString! {
    let full = committed + marked
    guard range.location >= 0, range.length >= 0,
      range.location + range.length <= full.utf16.count
    else { return nil }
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

private final class Panel: CandidateDisplay {
  var candidates: [Prediction] = []
  var selectedIndex: Int?
  func hide() { candidates = [] }
  func update(
    candidates: [Prediction], selectedIndex: Int?, characterIndex: Int,
    context: ConversionContext?, client: Any?
  ) {
    self.candidates = candidates
    self.selectedIndex = selectedIndex
  }
}

private final class FakeMitsume: MitsumeScoring {
  enum FakeError: Error { case failed }
  var requests: [(context: String, candidates: [String])] = []
  var preferred: String?
  var shouldFail = false

  func scores(context: String, candidates: [String]) throws -> [Float] {
    requests.append((context, candidates))
    if shouldFail { throw FakeError.failed }
    return candidates.map { $0 == preferred ? 0 : -1 }
  }
}

final class MitsumeIntegrationTests: XCTestCase {
  private static let keyCodes: [String: UInt16] = ["SP": 49, "RET": 36, "ESC": 53]

  private func press(_ controller: SushIInputController, _ client: ContextClient, _ keys: String) {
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

  private func make(
    committed: String, preferred: String? = nil
  ) -> (SushIInputController, ContextClient, Panel, FakeMitsume) {
    let engine = TestData.engine()
    let fake = FakeMitsume()
    fake.preferred = preferred
    engine.mitsume = fake
    Engine.shared = engine
    let client = ContextClient(committed: committed)
    let controller = SushIInputController(server: nil, delegate: nil, client: nil)!
    let panel = Panel()
    controller.candidatePanel = panel
    return (controller, client, panel, fake)
  }

  func testReranksUsingContext() {
    let (controller, client, _, fake) = make(
      committed: "病院で", preferred: "医師に診てもらう")
    press(controller, client, "ishinimitemorau SP")
    XCTAssertEqual(fake.requests.count, 1)
    XCTAssertEqual(fake.requests[0].context, "病院で")
    XCTAssertTrue(fake.requests[0].candidates.contains("医師に見てもらう"))
    XCTAssertEqual(client.marked, "医師に診てもらう")
    press(controller, client, "RET")
    XCTAssertEqual(client.out, "医師に診てもらう")
  }

  func testDoesNotCallWithoutContext() {
    let (controller, client, _, fake) = make(committed: "", preferred: "医師に診てもらう")
    press(controller, client, "ishinimitemorau SP")
    XCTAssertTrue(fake.requests.isEmpty)
    XCTAssertEqual(client.marked, "医師に見てもらう")
  }

  func testFallsBackOnScoringFailure() {
    let (controller, client, _, fake) = make(
      committed: "病院で", preferred: "医師に診てもらう")
    fake.shouldFail = true
    press(controller, client, "ishinimitemorau SP")
    XCTAssertEqual(client.marked, "医師に見てもらう")
  }

  func testRealModelReranksWithContext() throws {
    let modelDirectory = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("build/mitsume")
    guard FileManager.default.fileExists(
      atPath: modelDirectory.appendingPathComponent("model.safetensors").path)
    else { throw XCTSkip("Stage build/mitsume with scripts/stage-mitsume.sh to run") }
    let engine = TestData.engine()
    engine.mitsume = try MitsumeScorer(directory: modelDirectory)
    Engine.shared = engine
    let client = ContextClient(committed: "病院で")
    let controller = SushIInputController(server: nil, delegate: nil, client: nil)!
    controller.candidatePanel = Panel()
    press(controller, client, "ishinimitemorau SP")
    XCTAssertEqual(client.marked, "医師に診てもらう")
  }

  func testKeepsBaseOnTie() {
    let (controller, client, _, _) = make(committed: "病院で", preferred: nil)
    press(controller, client, "ishinimitemorau SP")
    XCTAssertEqual(client.marked, "医師に見てもらう")
  }
}
