import Cocoa
import InputMethodKit

protocol CandidateDisplay: AnyObject {
  func hide()
  func update(candidates: [String], selectedIndex: Int?, characterIndex: Int, client: Any?)
}

/// Lightweight candidate list window implemented directly with AppKit.
/// Using our own panel gives deterministic selection/highlight behavior
/// without relying on IMKCandidates' private selection state.
final class CandidatePanel: CandidateDisplay {
  static let pageSize = 9
  private static let rowHeight: CGFloat = 26
  private static let horizontalPadding: CGFloat = 10
  private static let verticalPadding: CGFloat = 6
  private static let fontSize: CGFloat = 16

  private let panel: NSPanel
  private let effectView: NSVisualEffectView

  init() {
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

    self.panel = panel
    self.effectView = effect
  }

  var isVisible: Bool { panel.isVisible }

  func hide() {
    panel.orderOut(nil)
  }

  /// Shows `candidates` near the character at `characterIndex` of the marked
  /// text. Without a `selectedIndex` they are shown as suggestions: unnumbered
  /// and with a hint on how to select them.
  func update(
    candidates: [String], selectedIndex: Int?, characterIndex: Int, client: Any?
  ) {
    guard !candidates.isEmpty, candidates.indices.contains(selectedIndex ?? 0) else {
      hide()
      return
    }

    let start = ((selectedIndex ?? 0) / Self.pageSize) * Self.pageSize
    let end = min(candidates.count, start + Self.pageSize)
    let visibleIndices = Array(start..<end)

    for view in effectView.subviews {
      view.removeFromSuperview()
    }

    let font = NSFont.systemFont(ofSize: Self.fontSize)
    let attributes: [NSAttributedString.Key: Any] = [.font: font]
    var rowTexts: [String] = []
    var maxWidth: CGFloat = 80
    for index in visibleIndices {
      let text =
        selectedIndex == nil ? candidates[index] : "\(index - start + 1). \(candidates[index])"
      rowTexts.append(text)
      let size = (text as NSString).size(withAttributes: attributes)
      maxWidth = max(maxWidth, size.width)
    }

    let width = min(maxWidth + Self.horizontalPadding * 2, 420)
    let hintHeight: CGFloat = selectedIndex == nil ? 18 : 0
    let height =
      CGFloat(visibleIndices.count) * Self.rowHeight + Self.verticalPadding * 2 + hintHeight
    let size = NSSize(width: width, height: height)
    panel.setContentSize(size)

    for (rowIndex, candidateIndex) in visibleIndices.enumerated() {
      let isSelected = candidateIndex == selectedIndex
      let row = NSView(
        frame: NSRect(
          x: 0,
          y: height - Self.verticalPadding - CGFloat(rowIndex + 1) * Self.rowHeight,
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
      effectView.addSubview(row)
    }

    if selectedIndex == nil {
      let hint = NSTextField(labelWithString: "Tabキーで選択")
      hint.font = .systemFont(ofSize: 11)
      hint.textColor = .secondaryLabelColor
      hint.frame = NSRect(
        x: Self.horizontalPadding, y: Self.verticalPadding,
        width: width - Self.horizontalPadding * 2, height: 16)
      effectView.addSubview(hint)
    }

    position(size: size, characterIndex: characterIndex, client: client)
    panel.orderFrontRegardless()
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
