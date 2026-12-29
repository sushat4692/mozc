// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Cocoa
import InputMethodKit

/// The text being converted, shown around the candidates of one bunsetsu.
struct ConversionContext {
  /// The text of every bunsetsu.
  var parts: [String]
  var focusedPart: Int
  /// A correction of a bunsetsu that is not focused.
  var typoSuggestion: String?
}

protocol CandidateDisplay: AnyObject {
  func hide()
  func update(
    candidates: [Prediction], selectedIndex: Int?, characterIndex: Int,
    context: ConversionContext?, client: Any?)
}

/// Lightweight candidate list window implemented directly with AppKit.
/// Using our own panel gives deterministic selection/highlight behavior
/// without relying on IMKCandidates' private selection state.
final class CandidatePanel: CandidateDisplay {
  static let pageSize = 9
  private static let rowHeight: CGFloat = 26
  private static let horizontalPadding: CGFloat = 10
  private static let verticalPadding: CGFloat = 6
  private static let noteGap: CGFloat = 14
  private static let maxWidth: CGFloat = 420
  private static let badgeGap: CGFloat = 6
  private static let fontSize: CGFloat = 16

  private let panel: NSPanel
  private let effectView: NSView
  private let usagePanel: UsagePanel

  init(usages: UsageDictionary) {
    panel = Self.makePanel()
    effectView = panel.contentView!
    usagePanel = UsagePanel(usages: usages)
  }

  /// A floating window that never takes the focus.
  static func makePanel() -> NSPanel {
    let panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false)
    panel.isFloatingPanel = true
    panel.level = .popUpMenu
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.ignoresMouseEvents = true
    panel.isReleasedWhenClosed = false

    let effect = NSVisualEffectView(
      frame: NSRect(x: 0, y: 0, width: 200, height: 100))
    effect.material = .popover
    effect.blendingMode = .behindWindow
    effect.state = .active
    effect.wantsLayer = true
    effect.layer?.cornerRadius = 8
    effect.layer?.masksToBounds = true
    panel.contentView = effect

    return panel
  }

  var isVisible: Bool { panel.isVisible }

  func hide() {
    usagePanel.hide()
    panel.orderOut(nil)
  }

  /// Shows `candidates` near the character at `characterIndex` of the marked
  /// text. Without a `selectedIndex` they are shown as suggestions: unnumbered
  /// and with a hint on how to select them.
  func update(
    candidates: [Prediction], selectedIndex: Int?, characterIndex: Int,
    context: ConversionContext?, client: Any?
  ) {
    guard !candidates.isEmpty, candidates.indices.contains(selectedIndex ?? 0) else {
      hide()
      return
    }

    let start = ((selectedIndex ?? 0) / Self.pageSize) * Self.pageSize
    let visible = Array(candidates[start..<min(candidates.count, start + Self.pageSize)])
    let selectedRow = selectedIndex.map { $0 - start }
    let view = Self.makeView(
      candidates: visible, selectedRow: selectedRow, context: context)
    let size = view.frame.size
    effectView.subviews.forEach { $0.removeFromSuperview() }
    panel.setContentSize(size)
    effectView.addSubview(view)

    position(size: size, characterIndex: characterIndex, client: client)
    panel.orderFrontRegardless()
    if let selected = selectedRow {
      usagePanel.schedule(
        words: visible.map(\.hint), selected: selected, beside: panel.frame)
    } else {
      usagePanel.hide()
    }
  }

  /// One page of candidates.
  static func makeView(
    candidates: [Prediction], selectedRow: Int?, context: ConversionContext? = nil
  ) -> NSView {
    let typoSuggestion = context?.typoSuggestion
    let font = NSFont.systemFont(ofSize: Self.fontSize)
    let attributes: [NSAttributedString.Key: Any] = [.font: font]
    var rowTexts: [String] = []
    let noteFont = NSFont.systemFont(ofSize: 11)
    var textWidths: [CGFloat] = []
    var maxWidth: CGFloat = 80
    for (index, candidate) in candidates.enumerated() {
      let text = candidate.surface
      let rowText =
        selectedRow == nil ? text : "\(index + 1). \(text)"
      rowTexts.append(rowText)
      textWidths.append(ceil((rowText as NSString).size(withAttributes: attributes).width))
      var rowWidth = textWidths.last!
      if candidate.isTypoSuggestion {
        rowWidth += Self.noteGap + makeTypoBadge().frame.width
      } else if let note = candidate.note {
        rowWidth +=
          Self.noteGap + ceil((note as NSString).size(withAttributes: [.font: noteFont]).width)
      }
      maxWidth = max(maxWidth, rowWidth)
    }

    let footerFont = NSFont.systemFont(ofSize: 14)
    if let text = typoSuggestion {
      let textWidth = ceil((text as NSString).size(withAttributes: [.font: footerFont]).width)
      maxWidth = max(maxWidth, makeTypoBadge().frame.width + Self.badgeGap + textWidth + 4)
    }

    // How the text is divided, unless it is a single bunsetsu.
    let header = context.flatMap { $0.parts.count > 1 ? makePartsView($0) : nil }
    if let header = header { maxWidth = max(maxWidth, header.frame.width) }
    let headerHeight = header.map { $0.frame.height + Self.verticalPadding * 2 } ?? 0

    let width = min(maxWidth + Self.horizontalPadding * 2, Self.maxWidth)
    let hintHeight: CGFloat =
      selectedRow == nil ? 18 : typoSuggestion == nil ? 0 : Self.rowHeight + 4
    let height =
      CGFloat(candidates.count) * Self.rowHeight + Self.verticalPadding * 2 + hintHeight + headerHeight
    let view = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))

    if let header = header {
      header.setFrameOrigin(
        NSPoint(
          x: Self.horizontalPadding, y: height - Self.verticalPadding - header.frame.height))
      view.addSubview(header)
      let line = NSBox(frame: NSRect(x: 0, y: height - headerHeight, width: width, height: 1))
      line.boxType = .separator
      view.addSubview(line)
    }

    for (rowIndex, candidate) in candidates.enumerated() {
      let isSelected = rowIndex == selectedRow
      let row = NSView(
        frame: NSRect(
          x: 0,
          y: height - headerHeight - Self.verticalPadding - CGFloat(rowIndex + 1) * Self.rowHeight,
          width: width,
          height: Self.rowHeight))
      row.wantsLayer = true
      row.layer?.cornerRadius = 4
      row.layer?.backgroundColor =
        isSelected ? NSColor.selectedContentBackgroundColor.cgColor : NSColor.clear.cgColor

      let label = NSTextField(labelWithString: rowTexts[rowIndex])
      label.font = font
      label.textColor = isSelected ? .white : .labelColor
      label.drawsBackground = false
      label.isBordered = false
      label.lineBreakMode = .byTruncatingTail
      label.frame = NSRect(
        x: Self.horizontalPadding,
        y: (Self.rowHeight - 20) / 2,
        width: width - Self.horizontalPadding * 2,
        height: 20)
      row.addSubview(label)
      if candidate.isTypoSuggestion {
        let badge = makeTypoBadge()
        // A long candidate is cut off rather than its badge.
        let x = min(
          Self.horizontalPadding + textWidths[rowIndex] + Self.noteGap,
          width - Self.horizontalPadding - badge.frame.width)
        badge.setFrameOrigin(NSPoint(x: x, y: (Self.rowHeight - badge.frame.height) / 2))
        row.addSubview(badge)
        label.frame.size.width = x - Self.horizontalPadding - 4
      } else if let text = candidate.note {
        let note = NSTextField(labelWithString: text)
        note.font = noteFont
        note.textColor = isSelected ? .white : .secondaryLabelColor
        note.lineBreakMode = .byTruncatingTail
        let x = Self.horizontalPadding + textWidths[rowIndex] + Self.noteGap
        note.frame = NSRect(
          x: x, y: (Self.rowHeight - 16) / 2,
          width: max(0, width - Self.horizontalPadding - x + 4), height: 16)
        row.addSubview(note)
        label.frame.size.width = min(label.frame.width, textWidths[rowIndex] + 4)
      }
      view.addSubview(row)
    }

    if let text = typoSuggestion, selectedRow != nil {
      let line = NSBox(
        frame: NSRect(x: 0, y: Self.verticalPadding + Self.rowHeight + 1, width: width, height: 1))
      line.boxType = .separator
      view.addSubview(line)
      let badge = makeTypoBadge()
      badge.setFrameOrigin(
        NSPoint(
          x: Self.horizontalPadding,
          y: Self.verticalPadding + (Self.rowHeight - badge.frame.height) / 2))
      view.addSubview(badge)
      let label = NSTextField(labelWithString: text)
      label.font = footerFont
      label.lineBreakMode = .byTruncatingTail
      let x = badge.frame.maxX + Self.badgeGap
      label.frame = NSRect(
        x: x, y: Self.verticalPadding + (Self.rowHeight - 18) / 2,
        width: width - Self.horizontalPadding - x + 4, height: 18)
      view.addSubview(label)
    }

    if selectedRow == nil {
      let hint = NSTextField(labelWithString: "Tabキーで選択")
      hint.font = .systemFont(ofSize: 11)
      hint.textColor = .secondaryLabelColor
      hint.frame = NSRect(
        x: Self.horizontalPadding, y: Self.verticalPadding,
        width: width - Self.horizontalPadding * 2, height: 16)
      view.addSubview(hint)
    }
    return view
  }

  /// Every bunsetsu in a box of its own, on as many lines as needed.
  private static func makePartsView(_ context: ConversionContext) -> NSView {
    let limit = Self.maxWidth - Self.horizontalPadding * 2
    let boxHeight: CGFloat = 20
    let gap: CGFloat = 4
    var boxes: [NSView] = []
    var x: CGFloat = 0
    var line = 0
    var width: CGFloat = 0
    for (index, part) in context.parts.enumerated() {
      let isFocused = index == context.focusedPart
      let label = NSTextField(labelWithString: part)
      label.font = .systemFont(ofSize: 13)
      label.textColor = isFocused ? .white : .labelColor
      label.lineBreakMode = .byTruncatingTail
      label.sizeToFit()
      label.frame.size.width = min(ceil(label.frame.width), limit - 8)
      let boxWidth = label.frame.width + 8
      if x > 0 && x + boxWidth > limit {
        x = 0
        line += 1
      }
      let box = NSView(
        frame: NSRect(x: x, y: CGFloat(line) * (boxHeight + gap), width: boxWidth, height: boxHeight))
      box.wantsLayer = true
      box.layer?.cornerRadius = 4
      box.layer?.backgroundColor =
        (isFocused
        ? NSColor.selectedContentBackgroundColor : NSColor.labelColor.withAlphaComponent(0.12))
        .cgColor
      label.setFrameOrigin(NSPoint(x: 4, y: (boxHeight - label.frame.height) / 2))
      box.addSubview(label)
      boxes.append(box)
      x += boxWidth + gap
      width = max(width, x - gap)
    }
    let height = CGFloat(line + 1) * (boxHeight + gap) - gap
    let view = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
    for box in boxes {
      // The first line is at the top.
      box.frame.origin.y = height - boxHeight - box.frame.minY
      view.addSubview(box)
    }
    return view
  }

  /// "もしかして" in black on orange, which stands out in light and dark mode and
  /// on the selected row.
  private static func makeTypoBadge() -> NSView {
    let label = NSTextField(labelWithString: "もしかして")
    label.font = .boldSystemFont(ofSize: 11)
    label.textColor = .black
    label.sizeToFit()
    let badge = NSView(frame: NSRect(x: 0, y: 0, width: ceil(label.frame.width) + 10, height: 18))
    badge.wantsLayer = true
    badge.layer?.cornerRadius = 5
    badge.layer?.backgroundColor = NSColor.systemOrange.cgColor
    label.setFrameOrigin(NSPoint(x: 5, y: (18 - label.frame.height) / 2))
    badge.addSubview(label)
    return badge
  }

  /// IMKBaseline uses the main screen's top-left origin with Y increasing
  /// downward, while NSWindow coordinates use the bottom-left origin.
  private static func baseScreenHeight() -> CGFloat {
    var baseFrame = NSRect.zero
    for screen in NSScreen.screens {
      baseFrame = screen.frame
      if baseFrame.origin.x == 0 && baseFrame.origin.y == 0 {
        break
      }
    }
    return baseFrame.height
  }

  private func position(size: NSSize, characterIndex: Int, client: Any?) {
    var anchor: NSPoint?
    var lineHeight: CGFloat = 18

    if let client = client as? IMKTextInput {
      // Some clients only answer for the first character.
      for index in characterIndex == 0 ? [0] : [characterIndex, 0] where anchor == nil {
        var lineRect = NSRect.zero
        guard
          let info = client.attributes(
            forCharacterIndex: index, lineHeightRectangle: &lineRect)
        else { continue }
        if index != 0 && lineRect.height <= 0 { continue }
        if lineRect.height > 0 {
          lineHeight = lineRect.height
        }
        if let baseline = info["IMKBaseline"] as? NSValue {
          let topDown = baseline.pointValue
          anchor = NSPoint(
            x: topDown.x,
            y: Self.baseScreenHeight() - topDown.y)
        }
      }
    }

    guard let point = anchor else {
      let mouse = NSEvent.mouseLocation
      panel.setFrameOrigin(
        NSPoint(x: mouse.x + 4, y: mouse.y - size.height - 4))
      return
    }

    // Prefer below the baseline, flip above if there is not enough room.
    var origin = NSPoint(x: point.x, y: point.y - size.height - 2)
    let screen =
      NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main
    if let visible = screen?.visibleFrame {
      if origin.y < visible.minY {
        origin.y = point.y + lineHeight + 4
      }
      if origin.y + size.height > visible.maxY {
        origin.y = visible.maxY - size.height - 4
      }
      if origin.y < visible.minY {
        origin.y = visible.minY + 4
      }
      if origin.x + size.width > visible.maxX {
        origin.x = visible.maxX - size.width - 4
      }
      if origin.x < visible.minX {
        origin.x = visible.minX + 4
      }
    }
    panel.setFrameOrigin(origin)
  }
}
