// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Carbon
import Cocoa
import InputMethodKit
import UniformTypeIdentifiers

@objc(SushIInputController)
final class SushIInputController: IMKInputController {
  private enum Mode {
    case composing
    case converting
  }

  /// The selected input mode of the input method: Japanese or English.
  private enum ScriptMode {
    case japanese
    case english
  }

  /// A bunsetsu being converted, or the list of predictions.
  private struct Segment {
    var candidates: [Prediction]
    var index = 0
    /// The user chose where this bunsetsu ends.
    var isResized = false
    var selected: Prediction { candidates[index] }
    var reading: String { selected.reading }
  }

  private let engine: Engine
  private let romaji: RomajiConverter
  private let converter: Converter
  private let predictor: Predictor
  private let zeroQuery: ZeroQueryDecoder
  private let learning: LearningStore
  private let typoCorrector: TypoCorrector?
  /// Optional context-aware candidate source (bundled nagamochi model).
  private var nagamochi: NagamochiProviding? { engine.nagamochi }
  /// Optional Swift Mitsume scorer for context-aware reranking.
  private var mitsume: MitsumeScoring? { engine.mitsume }
  /// Invalidates responses when the conversion state changes.
  private var nagamochiGeneration = 0
  /// The content word committed last in this text field, for learning which
  /// words follow each other.
  private var previousWord: String?
  /// The text committed last, for zero query suggestions.
  private var lastCommitted: String?
  private let userDictionary: UserDictionary
  /// Replaced by tests.
  var candidatePanel: CandidateDisplay = CandidatePanel(
    usages: Engine.shared.usages)
  private var mode: Mode = .composing
  private var scriptMode: ScriptMode = .japanese
  private var asciiMode = false
  private var typed = TypedReading()
  private var reading: String { typed.kana }
  /// What was really typed, while a correction of it is being converted.
  private var uncorrected: TypedReading?
  private var segments: [Segment] = []
  private var focusedSegment = 0
  /// True while `segments` holds predictions, which cannot be resized.
  private var isPredicting = false
  private weak var activeClient: AnyObject?

  override init!(server: IMKServer!, delegate: Any!, client inputClient: Any!) {
    let engine = Engine.shared
    self.engine = engine
    self.romaji = RomajiConverter(tsvURL: engine.romajiTableURL)
    self.userDictionary = engine.userDictionary
    self.converter = engine.converter
    self.predictor = engine.predictor
    self.zeroQuery = engine.zeroQuery
    self.learning = engine.learning
    self.typoCorrector = engine.typoCorrector
    super.init(server: server, delegate: delegate, client: inputClient)
    activeClient = inputClient as AnyObject?
  }

  override func activateServer(_ sender: Any!) {
    activeClient = sender as AnyObject?
    previousWord = nil
    lastCommitted = nil
    if Bundle.main.bundleIdentifier == "im.sush.inputmethod.SushI" {
      scriptMode = Self.currentInputSourceIsEnglish ? .english : .japanese
    }
    resetState()
  }

  private static var currentInputSourceIsEnglish: Bool {
    guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
      let property = TISGetInputSourceProperty(source, kTISPropertyInputSourceID)
    else { return false }
    let identifier = Unmanaged<CFString>.fromOpaque(property).takeUnretainedValue() as String
    return identifier == "im.sush.inputmethod.SushI.Roman"
  }

  override func deactivateServer(_ sender: Any!) {
    commitComposition(sender)
    resetState()
    learning.saveIfNeeded()
  }

  override func commitComposition(_ sender: Any!) {
    let text = takeText()
    if !text.isEmpty {
      commit(text, client: sender)
    }
    resetState()
  }

  /// IMK calls this when the selected input mode changes, e.g. from the input
  /// menu or because the Eisu/Kana key selected the other mode.
  override func setValue(_ value: Any!, forTag tag: Int, client sender: Any!) {
    if let identifier = value as? String {
      let wantsEnglish = identifier == "com.apple.inputmethod.Roman" || identifier.hasSuffix(".Roman")
      let newMode: ScriptMode = wantsEnglish ? .english : .japanese
      if newMode != scriptMode {
        switchScriptMode(to: newMode, client: sender, notify: false)
      }
    }
    super.setValue(value, forTag: tag, client: sender)
  }

  private func switchScriptMode(
    to newMode: ScriptMode, client sender: Any?, notify: Bool
  ) {
    guard scriptMode != newMode else { return }
    let text = takeText()
    resetState()
    if !text.isEmpty {
      commit(text, client: sender)
    }
    scriptMode = newMode
    if notify, let client = sender as? IMKTextInput {
      client.selectMode(
        newMode == .english ? "com.apple.inputmethod.Roman" : "com.apple.inputmethod.Japanese")
    }
  }

  override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
    activeClient = sender as AnyObject?
    guard let event = event, event.type == .keyDown else { return false }

    let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    let keyCode = event.keyCode
    let isReturn = keyCode == 36 || keyCode == 76
    let isBackspace = keyCode == 51
    let isDelete = isBackspace || keyCode == 117
    let isEscape = keyCode == 53
    let isSpace = keyCode == 49
    let isUp = keyCode == 126
    let isDown = keyCode == 125
    let isLeft = keyCode == 123
    let isRight = keyCode == 124
    let isTab = keyCode == 48

    // English input mode: leave every key to the application, except the JIS
    // Eisu/Kana keys that switch back to Japanese. The application handles
    // layout, dead keys, Option combinations and shortcuts natively.
    if scriptMode == .english {
      if keyCode == 104 {  // kVK_JIS_Kana
        switchScriptMode(to: .japanese, client: sender, notify: true)
        return true
      }
      if keyCode == 102 {  // kVK_JIS_Eisu
        return true
      }
      return false
    }

    // JIS Eisu/Kana keys are mode-switching keys, not text input. Some layouts
    // deliver them with a control character (e.g. ^P); handle them explicitly
    // as Mozc's KeyCodeMap::isModeSwitchingKey does.
    if keyCode == 104 {  // kVK_JIS_Kana
      asciiMode = false
      return true
    }
    if keyCode == 102 {  // kVK_JIS_Eisu
      switchScriptMode(to: .english, client: sender, notify: true)
      return true
    }

    // Direct ASCII mode, started by Shift+letter from an empty composition.
    if asciiMode {
      if isEscape {
        asciiMode = false
        return true
      }
      if isReturn || isTab {
        asciiMode = false
        return false
      }
      if modifiers.contains(.command) || modifiers.contains(.control) {
        return false
      }
      if isSpace {
        asciiMode = false
        return false  // The client inserts the space.
      }
      if isDelete || isSpace || (123...126).contains(keyCode) {
        return false
      }
      if let chars = event.characters, !chars.isEmpty {
        if chars.unicodeScalars.allSatisfy({
          $0.isASCII && $0.value >= 0x20 && $0.value != 0x7F
        }) {
          insertDirect(chars, client: sender)
          return true
        }
        asciiMode = false
      }
      return false
    }

    // Let system/application shortcuts pass through.
    if modifiers.contains(.command) || modifiers.contains(.control) {
      return false
    }

    // Shift+letter with no active composition starts direct ASCII input.
    if mode == .composing, reading.isEmpty, romaji.isEmpty,
      modifiers.contains(.shift),
      let chars = event.characters, !chars.isEmpty,
      chars.unicodeScalars.allSatisfy({
        $0.isASCII && $0.value >= 0x20 && $0.value != 0x7F
      }),
      chars.unicodeScalars.contains(where: {
        ($0.value >= 0x41 && $0.value <= 0x5A) || ($0.value >= 0x61 && $0.value <= 0x7A)
      })
    {
      asciiMode = true
      insertDirect(chars, client: sender)
      return true
    }

    if let transliteration = Transliteration(keyCode: keyCode) {
      if reading.isEmpty && romaji.isEmpty { return false }
      transliterate(transliteration, client: sender)
      return true
    }
    // Other function keys carry private-use characters, not text.
    if keyCode != 115 && keyCode != 117 && keyCode != 119,
      let scalar = event.characters?.unicodeScalars.first,
      (0xF704...0xF8FF).contains(scalar.value)
    {
      return !(reading.isEmpty && romaji.isEmpty)
    }

    if mode == .converting {
      return handleConverting(
        event: event, client: sender, keyCode: keyCode,
        isReturn: isReturn, isDelete: isDelete, isEscape: isEscape,
        isSpace: isSpace, isTab: isTab, isShift: modifiers.contains(.shift),
        isUp: isUp, isDown: isDown, isLeft: isLeft, isRight: isRight)
    }

    // Composing mode.
    if isEscape {
      if reading.isEmpty && romaji.isEmpty { return false }
      typed.removeAll()
      _ = romaji.flush()
      candidatePanel.hide()
      clearMarked(client: sender)
      return true
    }
    if isDelete {
      if reading.isEmpty && romaji.isEmpty { return false }
      if !isBackspace {
        flushRomaji()
        typed.deleteForward(romaji: romaji)
      } else if !romaji.isEmpty {
        romaji.backspace()
      } else {
        typed.deleteBackward(romaji: romaji)
      }
      updateMarked(client: sender)
      showSuggestions(client: sender)
      return true
    }
    if isReturn {
      let text = takeText()
      if text.isEmpty { return false }
      typed.removeAll()
      candidatePanel.hide()
      commit(text, client: sender)
      return true
    }
    if isSpace {
      if reading.isEmpty && romaji.isEmpty { return false }
      startConversion(client: sender)
      return true
    }
    if isTab || isDown {
      if reading.isEmpty && romaji.isEmpty {
        if startZeroQuery(client: sender) { return true }
        return false
      }
      startPrediction(client: sender)
      return true
    }
    if isUp { return false }
    let isHome = keyCode == 115
    let isEnd = keyCode == 119
    if isLeft || isRight || isHome || isEnd {
      if reading.isEmpty && romaji.isEmpty { return false }
      flushRomaji()
      if isHome {
        typed.moveCursorToStart()
      } else if isEnd {
        typed.moveCursorToEnd()
      } else {
        typed.moveCursor(by: isRight ? 1 : -1)
      }
      updateMarked(client: sender)
      showSuggestions(client: sender)
      return true
    }

    // Printable characters.
    if let chars = event.characters, !chars.isEmpty {
      if chars.unicodeScalars.allSatisfy({ $0.value < 0x20 || $0.value == 0x7F }) {
        return false
      }
      feed(chars)
      updateMarked(client: sender)
      showSuggestions(client: sender)
      return true
    }
    return false
  }

  private func handleConverting(
    event: NSEvent, client sender: Any?, keyCode: UInt16,
    isReturn: Bool, isDelete: Bool, isEscape: Bool, isSpace: Bool, isTab: Bool,
    isShift: Bool, isUp: Bool, isDown: Bool, isLeft: Bool, isRight: Bool
  ) -> Bool {
    if isEscape {
      cancelConversion()
      updateMarked(client: sender)
      return true
    }
    if isReturn {
      commitSegments(client: sender)
      return true
    }
    if isSpace || isTab {
      moveCandidate(by: isShift ? -1 : 1, client: sender)
      return true
    }
    if isDown || isUp {
      moveCandidate(by: isDown ? 1 : -1, client: sender)
      return true
    }
    if isLeft || isRight {
      if isShift {
        resizeSegment(by: isRight ? 1 : -1, client: sender)
      } else {
        moveFocus(by: isRight ? 1 : -1, client: sender)
      }
      return true
    }
    if isDelete {
      cancelConversion()
      if !romaji.isEmpty {
        romaji.backspace()
      } else {
        typed.deleteBackward(romaji: romaji)
      }
      updateMarked(client: sender)
      return true
    }
    // Number selection (1-9) on the current page. Moves on to the next segment
    // and commits after the last one.
    if let chars = event.characters, chars.count == 1, let digit = Int(chars), digit >= 1 {
      let segment = segments[focusedSegment]
      let pageStart = (segment.index / CandidatePanel.pageSize) * CandidatePanel.pageSize
      let index = pageStart + digit - 1
      if index < segment.candidates.count {
        segments[focusedSegment].index = index
        if focusedSegment == visibleSegments.last {
          commitSegments(client: sender)
        } else {
          moveFocus(by: 1, client: sender)
        }
        return true
      }
    }
    // Any other printable key commits the conversion and starts anew.
    if let chars = event.characters, !chars.isEmpty {
      commitSegments(client: sender)
      feed(chars)
      updateMarked(client: sender)
      showSuggestions(client: sender)
      return true
    }
    return false
  }

  private func feed(_ characters: String) {
    nagamochi?.prewarm()
    for character in characters {
      insert(romaji.feed(character))
    }
  }

  private func flushRomaji() {
    insert(romaji.flush())
  }

  private func insert(_ input: (kana: String, keys: String)) {
    typed.insert(
      kana: Kana.toFullwidthSymbols(input.kana), keys: input.keys, romaji: romaji)
  }

  // MARK: - Conversion

  /// Indexes of the segments that no selected candidate before them covers.
  private var visibleSegments: [Int] {
    var result: [Int] = []
    var index = 0
    while index < segments.count {
      result.append(index)
      index += 1 + segments[index].selected.covered
    }
    return result
  }

  private var convertedText: String {
    return visibleSegments.map { segments[$0].selected.surface }.joined()
  }

  private func learnSegments() {
    for segment in visibleSegments.map({ segments[$0] }) {
      guard let hint = segment.selected.hint else {
        previousWord = nil
        continue
      }
      learning.record(
        hint, after: previousWord,
        isCorrection: segment.isResized || (!isPredicting && segment.index > 0))
      learning.recordWidth(of: segment.selected.surface)
      // Text typed in letters must not be stored as a preceding word either.
      previousWord = LearningStore.isLearnable(hint) ? hint.surface : nil
    }
  }

  /// The text on screen for committing it, with pending romaji resolved.
  private func takeText() -> String {
    if mode == .converting {
      learnSegments()
      let text = convertedText
      if let last = visibleSegments.last {
        lastCommitted = segments[last].selected.surface
      }
      return text
    }
    previousWord = nil
    flushRomaji()
    let text = reading
    if !text.isEmpty { lastCommitted = text }
    return text
  }

  private func startConversion(client sender: Any?) {
    flushRomaji()
    typed.moveCursorToEnd()
    let context = leftContext(from: sender)
    var converted = makeCorrectedSegments()
    guard !converted.isEmpty else { return }
    if let context {
      converted = rerankWithMitsume(reading: reading, context: context, segments: converted)
    }
    segments = converted
    focusedSegment = 0
    isPredicting = false
    mode = .converting
    nagamochiGeneration &+= 1
    let generation = nagamochiGeneration
    showConversion(client: sender)
    if let context {
      nagamochi?.prewarm()
      requestNagamochiCandidate(generation: generation, reading: reading, context: context)
    }
  }

  /// Mitsume may reorder only existing complete conversion paths and cannot
  /// invent a surface. If scoring fails or the base path wins, keep SushI's
  /// normal conversion untouched.
  private func rerankWithMitsume(
    reading: String, context: String, segments: [Segment]
  ) -> [Segment] {
    guard let mitsume, !reading.isEmpty, reading.unicodeScalars.count <= 128 else {
      return segments
    }
    // Do not override a typo correction or the original spelling it offers.
    if uncorrected != nil
      || segments.contains(where: { segment in
        segment.candidates.contains { $0.note == "もしかして" || $0.note == "入力のまま" }
      })
    {
      return segments
    }
    let baseText = segments.map { $0.candidates[0].surface }.joined()
    guard baseText.unicodeScalars.count <= 128 else { return segments }
    let baseKey = NagamochiProtocol.comparisonKey(baseText)
    let paths = converter.conversionPaths(reading, limit: 16)
    // A user-dictionary path is protected from being replaced by the model.
    if let basePath = paths.first(where: {
      NagamochiProtocol.comparisonKey($0.text) == baseKey
    }), basePath.nodes.contains(where: \.isUserWord) {
      return segments
    }

    var texts = [baseText]
    var pathForIndex: [ConversionPath?] = [
      paths.first(where: { $0.text == baseText }),
    ]
    var seen: Set<String> = [baseKey]
    for path in paths {
      guard path.text.unicodeScalars.count <= 128 else { continue }
      let key = NagamochiProtocol.comparisonKey(path.text)
      guard seen.insert(key).inserted else { continue }
      texts.append(path.text)
      pathForIndex.append(path)
    }
    guard texts.count >= 2 else { return segments }
    guard let scores = try? mitsume.scores(context: context, candidates: texts),
      scores.count == texts.count
    else { return segments }
    var best = 0
    for index in 1..<scores.count where scores[index] > scores[best] {
      best = index
    }
    guard best > 0, let chosen = pathForIndex[best] else { return segments }
    guard let rebuilt = rebuildSegments(from: chosen, reading: reading) else { return segments }
    return rebuilt
  }

  /// Rebuilds bunsetsu segments for a chosen full-reading path, putting the
  /// path's surface first in each segment.
  private func rebuildSegments(from path: ConversionPath, reading: String) -> [Segment]? {
    let breakdown = converter.segmentBreakdown(of: path)
    guard !breakdown.isEmpty,
      breakdown.reduce(0, { $0 + $1.length }) == reading.unicodeScalars.count,
      breakdown.map(\.text).joined() == path.text
    else { return nil }
    let rebuilt = converter.convert(
      reading, fixedLengths: breakdown.map(\.length), after: previousWord
    ).map { segment in
      Segment(
        candidates: segment.options.map {
          Prediction(reading: segment.reading, surface: $0.text, hint: $0.hint, note: $0.note)
        })
    }
    guard rebuilt.count == breakdown.count else { return nil }
    var result = rebuilt
    for (index, part) in breakdown.enumerated() {
      let key = NagamochiProtocol.comparisonKey(part.text)
      if let match = result[index].candidates.firstIndex(where: {
        NagamochiProtocol.comparisonKey($0.surface) == key
      }) {
        if match != 0 {
          let chosen = result[index].candidates.remove(at: match)
          result[index].candidates.insert(chosen, at: 0)
        }
      } else {
        let readingPart = result[index].reading
        let word = LearnedWord(reading: readingPart, surface: part.text)
        result[index].candidates.insert(
          Prediction(reading: readingPart, surface: part.text, hint: word), at: 0)
      }
      result[index].index = 0
    }
    guard result.map({ $0.selected.surface }).joined() == path.text else { return nil }
    return result
  }

  /// Text before the composition, if the client exposes its document range.
  /// Only the last 40 characters matter to the model.
  private func leftContext(from sender: Any?) -> String? {
    guard let client = sender as? IMKTextInput else { return nil }
    let marked = client.markedRange()
    guard marked.location != NSNotFound else { return nil }
    let end = marked.location
    guard end > 0 else { return nil }
    let units = min(end, 80)
    let range = NSRange(location: end - units, length: units)
    guard let attributed = client.attributedSubstring(from: range) else { return nil }
    let scalars = Array(attributed.string.unicodeScalars)
    let tail = String(
      String.UnicodeScalarView(scalars.suffix(NagamochiProtocol.maxContextCharacters)))
    return tail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : tail
  }

  private func requestNagamochiCandidate(
    generation: Int, reading: String, context: String
  ) {
    guard let nagamochi else { return }
    nagamochi.predict(reading: reading, context: context) { [weak self] result in
      guard let self, let result else { return }
      if Thread.isMainThread {
        self.applyNagamochiCandidate(result, generation: generation, reading: reading)
      } else {
        DispatchQueue.main.async {
          self.applyNagamochiCandidate(result, generation: generation, reading: reading)
        }
      }
    }
  }

  private func applyNagamochiCandidate(
    _ text: String, generation: Int, reading: String
  ) {
    guard generation == nagamochiGeneration, mode == .converting, !isPredicting,
      !segments.isEmpty, self.reading == reading
    else { return }
    let key = NagamochiProtocol.comparisonKey(text)
    guard !key.isEmpty else { return }
    let existing = segments.flatMap { $0.candidates.map { NagamochiProtocol.comparisonKey($0.surface) } }
    let baseline = segments.map { $0.candidates[0].surface }.joined()
    guard !existing.contains(key), NagamochiProtocol.comparisonKey(baseline) != key else { return }

    var candidate = Prediction(reading: reading, surface: text, hint: nil, note: "AI")
    candidate.covered = segments.count - 1
    let panelHasFocus = focusedSegment == 0
    let selectedSurface = panelHasFocus ? segments[0].selected.surface : nil
    segments[0].candidates.insert(candidate, at: 1)
    if panelHasFocus {
      if let selectedSurface,
        let index = segments[0].candidates.firstIndex(where: { $0.surface == selectedSurface })
      {
        segments[0].index = index
      }
      if let client = activeClient { showConversion(client: client) }
    }
  }

  private func startPrediction(client sender: Any?) {
    nagamochiGeneration &+= 1
    if !typed.isCursorAtEnd {
      flushRomaji()
      typed.moveCursorToEnd()
    }
    let predictions = predict(isExplicit: true)
    guard !predictions.isEmpty else { return }
    segments = [Segment(candidates: predictions)]
    focusedSegment = 0
    isPredicting = true
    mode = .converting
    showConversion(client: sender)
  }

  /// Shows what may follow the text committed last, for example
  /// `ありがとう` -> `ございます`. Mozc triggers this only for clients that
  /// ask for zero query suggestions; SushI offers it on Tab or Down when
  /// nothing is being composed.
  private func startZeroQuery(client sender: Any?) -> Bool {
    guard let last = lastCommitted, !last.isEmpty else { return false }
    nagamochiGeneration &+= 1
    let suggestions = zeroQuery.suggestions(for: last)
    guard !suggestions.isEmpty else { return false }
    segments = [
      Segment(
        candidates: suggestions.map {
          Prediction(reading: last, surface: $0, hint: nil)
        })
    ]
    focusedSegment = 0
    isPredicting = true
    mode = .converting
    showConversion(client: sender)
    return true
  }

  private func makeSegments(fixedLengths: [Int]) -> [Segment] {
    return converter.convert(reading, fixedLengths: fixedLengths, after: previousWord).map {
      segment in
      Segment(
        candidates: segment.options.map {
          Prediction(reading: segment.reading, surface: $0.text, hint: $0.hint, note: $0.note)
        })
    }
  }

  /// Converts the reading and offers what the user probably meant to type. The
  /// correction comes first only if the text cannot have been intended.
  private func makeCorrectedSegments() -> [Segment] {
    let original = makeSegments(fixedLengths: [])
    let keys = typed.keys(in: 0..<typed.count, romaji: romaji)
    guard let correction = typoCorrector?.correct(keys: keys, reading: reading) else {
      return original
    }
    let typedReading = typed
    typed.removeAll()
    feed(correction.keys)
    flushRomaji()
    let corrected = makeSegments(fixedLengths: [])
    if correction.isCertain {
      uncorrected = typedReading
      return offer(original, in: corrected, isTypoSuggestion: false)
    }
    typed = typedReading
    return offer(corrected, in: original, isTypoSuggestion: true)
  }

  /// Adds the part of `other` that differs from `segments` as the second
  /// candidate of the first bunsetsu it replaces.
  private func offer(
    _ other: [Segment], in segments: [Segment], isTypoSuggestion: Bool
  ) -> [Segment] {
    let shared = min(segments.count, other.count) - 1
    guard shared >= 0 else { return segments }
    var start = 0
    while start < shared && segments[start].reading == other[start].reading { start += 1 }
    var tail = 0
    while tail < shared - start
      && segments[segments.count - 1 - tail].reading == other[other.count - 1 - tail].reading
    { tail += 1 }

    let surface = other[start..<(other.count - tail)].map(\.selected.surface).joined()
    let replaced = start..<(segments.count - tail)
    guard surface != segments[replaced].map(\.selected.surface).joined() else { return segments }
    // It keeps the reading of its bunsetsu, so that the others stay in place.
    var candidate = Prediction(
      reading: segments[start].reading, surface: surface, hint: nil,
      note: isTypoSuggestion ? "もしかして" : "入力のまま")
    candidate.isTypoSuggestion = isTypoSuggestion
    candidate.covered = replaced.count - 1
    candidate.correctedReading = other[start..<(other.count - tail)].map(\.reading).joined()
    var result = segments
    if candidate.covered == 0 {
      result[start].candidates.removeAll { $0.surface == surface }
    }
    result[start].candidates.insert(candidate, at: 1)
    return result
  }

  /// Converts again with the given boundaries, keeping the candidates already
  /// chosen for the leading segments that did not change.
  private func reconvert(fixedLengths: [Int], client sender: Any?) {
    nagamochiGeneration &+= 1
    var converted = makeSegments(fixedLengths: fixedLengths)
    guard !converted.isEmpty else { return }
    for (index, old) in segments.enumerated() where index < converted.count {
      guard converted[index].reading == old.reading else { break }
      converted[index].index =
        converted[index].candidates.firstIndex { $0.surface == old.selected.surface } ?? 0
      converted[index].isResized = old.isResized
    }
    segments = converted
    focusedSegment = min(focusedSegment, converted.count - 1)
    showConversion(client: sender)
  }

  private func resizeSegment(by delta: Int, client sender: Any?) {
    guard !isPredicting else { return }
    let lengths = segments.map { $0.reading.unicodeScalars.count }
    let newLength = lengths[focusedSegment] + delta
    let available = lengths[focusedSegment...].reduce(0, +)
    guard newLength >= 1, newLength <= available else { return }
    reconvert(fixedLengths: lengths[..<focusedSegment] + [newLength], client: sender)
    segments[focusedSegment].isResized = true
  }

  /// F6-F10. While typing, the whole text becomes one segment; during conversion
  /// only the focused bunsetsu changes.
  private func transliterate(_ transliteration: Transliteration, client sender: Any?) {
    nagamochiGeneration &+= 1
    if isPredicting { cancelConversion() }
    if mode == .composing {
      flushRomaji()
      typed.moveCursorToEnd()
      segments = makeSegments(fixedLengths: [reading.unicodeScalars.count])
      guard !segments.isEmpty else { return }
      focusedSegment = 0
      mode = .converting
    }
    let segment = segments[focusedSegment]
    let start = segments[..<focusedSegment].reduce(0) {
      $0 + $1.reading.unicodeScalars.count
    }
    let end = start + segment.reading.unicodeScalars.count
    let result = Prediction(
      reading: segment.reading,
      surface: transliteration.apply(
        reading: segment.reading, typed: typed.keys(in: start..<end, romaji: romaji),
        current: segment.selected.surface),
      hint: nil)
    if let index = segment.candidates.firstIndex(where: { $0.surface == result.surface }) {
      segments[focusedSegment].index = index
    } else {
      segments[focusedSegment].candidates.append(result)
      segments[focusedSegment].index = segment.candidates.count
    }
    updateMarked(client: sender)
    candidatePanel.hide()
  }

  private func moveFocus(by delta: Int, client sender: Any?) {
    let visible = visibleSegments
    let position = visible.firstIndex(of: focusedSegment) ?? 0
    focusedSegment = visible[(position + delta + visible.count) % visible.count]
    showConversion(client: sender)
  }

  private func moveCandidate(by delta: Int, client sender: Any?) {
    let count = segments[focusedSegment].candidates.count
    segments[focusedSegment].index = (segments[focusedSegment].index + delta + count) % count
    showConversion(client: sender)
  }

  private func cancelConversion() {
    nagamochiGeneration &+= 1
    mode = .composing
    if let uncorrected = uncorrected { typed = uncorrected }
    uncorrected = nil
    segments = []
    focusedSegment = 0
    isPredicting = false
    // Predictions can start while romaji is still pending; it is kept.
    candidatePanel.hide()
  }

  private func commitSegments(client sender: Any?) {
    let text = takeText()
    resetState()
    commit(text, client: sender)
  }

  private func showConversion(client sender: Any?) {
    updateMarked(client: sender)
    let segment = segments[focusedSegment]
    let visible = visibleSegments
    let offset = visible.prefix { $0 < focusedSegment }.reduce(0) {
      $0 + segments[$1].selected.surface.utf16.count
    }
    candidatePanel.update(
      candidates: segment.candidates, selectedIndex: segment.index,
      characterIndex: offset,
      context: ConversionContext(
        parts: visible.map { segments[$0].selected.surface },
        focusedPart: visible.firstIndex(of: focusedSegment) ?? 0,
        typoSuggestion: typoSuggestionElsewhere),
      client: sender)
  }

  /// A correction in a bunsetsu whose candidates are not shown, so that the user
  /// does not commit the text without noticing it.
  private var typoSuggestionElsewhere: String? {
    return visibleSegments.lazy
      .filter { $0 != self.focusedSegment && self.segments[$0].index == 0 }
      .compactMap { self.segments[$0].candidates.first(where: \.isTypoSuggestion)?.surface }
      .first
  }

  // MARK: - Prediction

  private func predict(isExplicit: Bool) -> [Prediction] {
    let keys = typed.keys(in: 0..<typed.count, romaji: romaji)
    return predictor.predict(
      reading: reading, pending: romaji.pending, continuations: romaji.continuations,
      isExplicit: isExplicit, rawKeys: keys)
  }

  private func showSuggestions(client sender: Any?) {
    let predictions = typed.isCursorAtEnd ? predict(isExplicit: false) : []
    candidatePanel.update(
      candidates: predictions, selectedIndex: nil, characterIndex: 0, context: nil,
      client: sender)
  }

  // MARK: - Client text

  private func updateMarked(client sender: Any?) {
    guard let client = sender as? IMKTextInput else { return }
    let parts: [String]
    let cursor: Int
    if mode == .converting {
      parts = visibleSegments.map { segments[$0].selected.surface }
      cursor = convertedText.utf16.count
    } else {
      let (before, after) = typed.split
      parts = [before + romaji.pending + after]
      cursor = (before + romaji.pending).utf16.count
    }
    let text = parts.joined()
    if text.isEmpty {
      client.setMarkedText(
        "",
        selectionRange: NSRange(location: 0, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      return
    }
    // The focused bunsetsu gets a thick underline.
    let attributed = NSMutableAttributedString()
    let focusedPart = visibleSegments.firstIndex(of: focusedSegment)
    for (index, part) in parts.enumerated() {
      let isFocused = mode == .converting && index == focusedPart
      attributed.append(
        NSAttributedString(
          string: part,
          attributes: [
            .underlineStyle: (isFocused ? NSUnderlineStyle.thick : .single).rawValue,
            .underlineColor: isFocused ? NSColor.labelColor : .secondaryLabelColor,
            .markedClauseSegment: index,
          ]))
    }
    client.setMarkedText(
      attributed,
      selectionRange: NSRange(location: cursor, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
  }

  private func clearMarked(client sender: Any?) {
    guard let client = sender as? IMKTextInput else { return }
    client.setMarkedText(
      "",
      selectionRange: NSRange(location: 0, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
  }

  private func commit(_ text: String, client sender: Any?) {
    clearMarked(client: sender)
    guard let client = sender as? IMKTextInput else { return }
    client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
  }

  private func insertDirect(_ text: String, client sender: Any?) {
    clearMarked(client: sender)
    guard let client = sender as? IMKTextInput else { return }
    client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
  }

  private func resetState() {
    nagamochiGeneration &+= 1
    mode = .composing
    asciiMode = false
    typed.removeAll()
    uncorrected = nil
    _ = romaji.flush()
    segments = []
    focusedSegment = 0
    isPredicting = false
    candidatePanel.hide()
    if let client = activeClient {
      clearMarked(client: client)
    }
  }

  // MARK: - User dictionary menu

  override func menu() -> NSMenu! {
    let menu = NSMenu(title: "SushI")

    let settingsItem = NSMenuItem(
      title: "LLM の設定…",
      action: #selector(openLLMSettings(_:)),
      keyEquivalent: "")
    settingsItem.target = self
    menu.addItem(settingsItem)
    menu.addItem(.separator())

    let openItem = NSMenuItem(
      title: "ユーザー辞書を編集…",
      action: #selector(openUserDictionary(_:)),
      keyEquivalent: "")
    openItem.target = self
    menu.addItem(openItem)

    let registerItem = NSMenuItem(
      title: "現在の候補を単語登録",
      action: #selector(registerCurrentWord(_:)),
      keyEquivalent: "")
    registerItem.target = self
    menu.addItem(registerItem)

    let reloadItem = NSMenuItem(
      title: "ユーザー辞書を再読み込み",
      action: #selector(reloadUserDictionary(_:)),
      keyEquivalent: "")
    reloadItem.target = self
    menu.addItem(reloadItem)

    menu.addItem(.separator())
    let pauseItem = NSMenuItem(
      title: learning.isPaused ? "学習を再開" : "学習を一時停止",
      action: #selector(toggleLearning(_:)),
      keyEquivalent: "")
    pauseItem.target = self
    menu.addItem(pauseItem)

    let clearItem = NSMenuItem(
      title: isClearConfirmed ? "もう一度選ぶと学習履歴をすべて消去" : "学習履歴を消去…",
      action: #selector(clearLearning(_:)),
      keyEquivalent: "")
    clearItem.target = self
    menu.addItem(clearItem)

    return menu
  }

  /// An input method cannot reliably show a dialog, so clearing takes two
  /// selections within 30 seconds.
  private static var clearRequested: Date?
  private var isClearConfirmed: Bool {
    return Self.clearRequested.map { Date().timeIntervalSince($0) < 30 } ?? false
  }

  @objc func toggleLearning(_ sender: Any?) {
    learning.isPaused.toggle()
  }

  @objc func clearLearning(_ sender: Any?) {
    if isClearConfirmed {
      learning.removeAll()
      previousWord = nil
      Self.clearRequested = nil
    } else {
      Self.clearRequested = Date()
    }
  }

  @objc private func openLLMSettings(_ sender: Any?) {
    let settingsApp = Bundle.main.bundleURL.appendingPathComponent(
      "Contents/Helpers/SushISettings.app")
    guard FileManager.default.fileExists(atPath: settingsApp.path) else {
      NSSound.beep()
      return
    }
    NSWorkspace.shared.openApplication(
      at: settingsApp, configuration: NSWorkspace.OpenConfiguration())
  }

  @objc private func openUserDictionary(_ sender: Any?) {
    userDictionary.ensureFileExists()
    let workspace = NSWorkspace.shared
    let editorApp = Bundle.main.bundleURL.appendingPathComponent(
      "Contents/Helpers/SushIDictionary.app")
    if FileManager.default.fileExists(atPath: editorApp.path) {
      workspace.openApplication(at: editorApp, configuration: NSWorkspace.OpenConfiguration())
      return
    }
    // The default app for .tsv is often a spreadsheet, which cannot save the
    // file in place, so use the default text editor.
    guard let editor = workspace.urlForApplication(toOpen: UTType.plainText) else {
      workspace.open(userDictionary.fileURL)
      return
    }
    workspace.open(
      [userDictionary.fileURL], withApplicationAt: editor,
      configuration: NSWorkspace.OpenConfiguration())
  }

  @objc private func reloadUserDictionary(_ sender: Any?) {
    userDictionary.reload()
    refreshConversion()
  }

  private func refreshConversion() {
    guard mode == .converting, !isPredicting, let client = activeClient else { return }
    reconvert(
      fixedLengths: segments.map { $0.reading.unicodeScalars.count }, client: client)
  }

  @objc private func registerCurrentWord(_ sender: Any?) {
    if mode == .composing {
      flushRomaji()
    }
    guard !reading.isEmpty else {
      NSSound.beep()
      return
    }
    let word =
      mode == .converting
      ? segments[focusedSegment].selected : Prediction(reading: reading, surface: reading, hint: nil)
    userDictionary.add(reading: word.correctedReading ?? word.reading, surface: word.surface)
    if mode == .converting {
      refreshConversion()
    } else if let client = activeClient {
      updateMarked(client: client)
    }
  }
}
