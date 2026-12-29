// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Cocoa

/// Explanations of homophones, shown beside the candidate list once the user
/// has paused on a candidate.
final class UsagePanel {
  private static let delay: TimeInterval = 0.5
  private static let width: CGFloat = 300
  private static let padding: CGFloat = 10
  private static let maxHeight: CGFloat = 420

  private let panel = CandidatePanel.makePanel()
  private let usages: UsageDictionary
  private var pending: DispatchWorkItem?

  init(usages: UsageDictionary) {
    self.usages = usages
  }

  func hide() {
    pending?.cancel()
    pending = nil
    panel.orderOut(nil)
  }

  /// Waits before looking anything up, so that quick typing costs nothing.
  func schedule(words: [LearnedWord?], selected: Int, beside list: NSRect) {
    pending?.cancel()
    let show = DispatchWorkItem { [weak self] in
      self?.show(words: words, selected: selected, beside: list)
    }
    // A cancelled work item does nothing when performed.
    let work = DispatchWorkItem { [usages] in usages.whenLoaded { show.perform() } }
    pending = show
    if panel.isVisible {
      work.perform()
    } else {
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.delay, execute: work)
    }
  }

  private func show(words: [LearnedWord?], selected: Int, beside list: NSRect) {
    let items = usages.comparison(of: words)
    guard !items.isEmpty else {
      panel.orderOut(nil)
      return
    }
    let selectedUsage = selected < words.count ? words[selected].flatMap(usages.lookup) : nil
    let view = Self.makeView(items: items.map(\.usage), selected: selectedUsage)
    panel.contentView?.subviews.forEach { $0.removeFromSuperview() }
    panel.setContentSize(view.frame.size)
    panel.contentView?.addSubview(view)

    var origin = NSPoint(x: list.maxX + 4, y: list.maxY - view.frame.height)
    let center = NSPoint(x: list.midX, y: list.midY)
    let screen = NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main
    if let visible = screen?.visibleFrame {
      if origin.x + view.frame.width > visible.maxX {
        origin.x = list.minX - 4 - view.frame.width
      }
      origin.y = max(origin.y, visible.minY + 4)
    }
    panel.setFrameOrigin(origin)
    panel.orderFrontRegardless()
  }

  /// The selected word in full, the others in up to two lines.
  static func makeView(items: [UsageDictionary.Usage], selected: UsageDictionary.Usage?) -> NSView {
    func label(_ text: String, _ font: NSFont, _ color: NSColor, lines: Int) -> NSTextField {
      let label = NSTextField(wrappingLabelWithString: text)
      label.font = font
      label.textColor = color
      label.isSelectable = false
      label.maximumNumberOfLines = lines
      label.cell?.truncatesLastVisibleLine = true
      let limit = NSSize(width: width - padding * 2, height: .greatestFiniteMagnitude)
      label.frame.size = NSSize(width: limit.width, height: label.sizeThatFits(limit).height)
      return label
    }
    var blocks: [(view: NSTextField, gap: CGFloat)] = []
    var height = padding
    for item in items {
      let isSelected = item == selected
      let title = label(
        item.title, .boldSystemFont(ofSize: 14), isSelected ? .controlAccentColor : .labelColor,
        lines: 1)
      let meaning = label(
        isSelected ? item.meaning : item.meaning.replacingOccurrences(of: "\n", with: " "),
        .systemFont(ofSize: 12), isSelected ? .labelColor : .secondaryLabelColor,
        lines: isSelected ? 12 : 2)
      let blockHeight = title.frame.height + 2 + meaning.frame.height + 8
      if height + blockHeight > maxHeight && !isSelected { continue }
      blocks += [(title, 2), (meaning, 8)]
      height += blockHeight
    }
    height += padding - 8

    let view = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
    var y = height - padding
    for block in blocks {
      y -= block.view.frame.height
      block.view.frame.origin = NSPoint(x: padding, y: y)
      view.addSubview(block.view)
      y -= block.gap
    }
    return view
  }
}
