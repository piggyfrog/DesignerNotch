import AppKit
import IslandCore

@MainActor struct ReferenceMissingImageBadge {
  static let help = "图片暂不可用，右键可重新载入图片"
  private static let color = NSColor.white.withAlphaComponent(0.76)
  private static let text = NSAttributedString(string: "图片暂不可用",
    attributes: [.foregroundColor: color, .font: NSFont.systemFont(ofSize: 11)])
  private static let icon = WorkbenchSymbol.photoUnavailable.nativeImage(size: 15)?
    .withSymbolConfiguration(.init(paletteColors: [color]))
  let frame: CGRect
  let usesIcon: Bool
  var hoverHelp: String { usesIcon ? Self.help : "右键可重新载入图片" }

  init?(in bounds: CGRect) {
    let inset = ReferenceFrameGeometry.edgeHitWidth + 1
    guard bounds.width > inset * 2, bounds.height > inset * 2 else { return nil }
    let area = bounds.insetBy(dx: inset, dy: inset)
    // Reserve the close button even before hover so the message never jumps.
    let close = ReferenceFrameGeometry.badgeRect(in: bounds).insetBy(dx: -4, dy: -4)
    func centered(_ size: CGSize) -> CGRect {
      CGRect(x: floor(bounds.midX - size.width / 2), y: floor(bounds.midY - size.height / 2),
        width: ceil(size.width), height: ceil(size.height))
    }
    let label = centered(Self.text.size())
    if area.contains(label), !close.intersects(label) {
      frame = label
      usesIcon = false
    } else {
      let small = centered(CGSize(width: 16, height: 16))
      guard area.contains(small), !close.intersects(small) else { return nil }
      frame = small
      usesIcon = true
    }
  }

  func draw() {
    guard usesIcon else { Self.text.draw(at: frame.origin); return }
    guard let image = Self.icon, image.size.width > 0, image.size.height > 0 else { return }
    let scale = min(frame.width / image.size.width, frame.height / image.size.height)
    let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
    image.draw(in: CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
      width: size.width, height: size.height))
  }
}

@MainActor struct ReferenceOverlayStyle {
  let lineWidth: CGFloat
  let outline: NSColor
  let labelFill: NSColor

  init() {
    let workspace = NSWorkspace.shared
    let strong = workspace.accessibilityDisplayShouldIncreaseContrast
    lineWidth = strong ? 1 : 0.75
    outline = .white.withAlphaComponent(strong ? 0.62 : 0.18)
    let opaque = strong || workspace.accessibilityDisplayShouldReduceTransparency
    labelFill = NSColor(white: 0.065, alpha: opaque ? 1 : 0.84)
  }
}

/// Painted into the reference image, so the labels cannot intercept a drag or click.
@MainActor enum ReferenceDescriptionBadge {
  struct Layout {
    let background: CGRect
    let textRect: CGRect
    let text: NSAttributedString
    let clipped: Bool

    func helpRect(in bounds: CGRect) -> CGRect? {
      guard clipped else { return nil }
      let inset = ReferenceFrameGeometry.edgeHitWidth + 0.5
      let rect = background.intersection(bounds.insetBy(dx: inset, dy: inset))
      return rect.isEmpty ? nil : rect
    }

    func help(at point: CGPoint, in bounds: CGRect) -> String? {
      guard helpRect(in: bounds)?.contains(point) == true,
        NSBezierPath(roundedRect: background, xRadius: 6, yRadius: 6).contains(point)
      else { return nil }
      return text.string
    }
  }
  private static let drawingOptions: NSString.DrawingOptions = [
    .usesLineFragmentOrigin, .truncatesLastVisibleLine,
  ]
  private struct Packing {
    var chips: [Layout] = []
    var fullLabels = 0
  }

  static func draw(_ chips: [Layout]) {
    guard !chips.isEmpty else { return }
    let style = ReferenceOverlayStyle()
    let inset = style.lineWidth / 2
    for chip in chips {
      style.labelFill.setFill()
      NSBezierPath(roundedRect: chip.background, xRadius: 6, yRadius: 6).fill()
      let edge = NSBezierPath(roundedRect: chip.background.insetBy(dx: inset, dy: inset),
        xRadius: 6 - inset, yRadius: 6 - inset)
      style.outline.setStroke()
      edge.lineWidth = style.lineWidth
      edge.stroke()
      chip.text.draw(with: chip.textRect, options: drawingOptions, context: nil)
    }
  }

  static func layout(_ description: String, in bounds: CGRect) -> [Layout] {
    let labels = Array(description.components(separatedBy: PinnedImageDescriptionStore.labelSeparator)
      .filter { !$0.isEmpty }.prefix(3))
    guard !labels.isEmpty, bounds.width > 10, bounds.height > 10 else { return [] }
    let close = ReferenceFrameGeometry.badgeRect(in: bounds)
    let regular = pack(labels, in: bounds, avoiding: close, compact: false)
    guard regular.fullLabels < labels.count else { return regular.chips }
    let compact = pack(labels, in: bounds, avoiding: close, compact: true)
    if compact.fullLabels > regular.fullLabels
      || (compact.fullLabels == regular.fullLabels && compact.chips.count > regular.chips.count)
    {
      return compact.chips
    }
    return regular.chips
  }

  private static func pack(
    _ labels: [String], in bounds: CGRect, avoiding close: CGRect, compact: Bool
  ) -> Packing {
    let inset: CGFloat = compact ? 5 : 10
    let gap: CGFloat = compact ? 3 : 4
    let area = bounds.insetBy(dx: inset, dy: inset)
    let closeClearance = close.insetBy(dx: -gap, dy: -gap)
    let paddingX: CGFloat = compact ? 2 : 8
    let paddingY: CGFloat = compact ? 2 : 4
    let font = NSFont.systemFont(ofSize: compact ? 9 : 11, weight: .medium)
    let height = ceil(font.ascender - font.descender + font.leading) + 2 * paddingY
    guard bounds.width > 2 * inset, bounds.height >= height + 2 * inset else { return Packing() }
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    let attributes: [NSAttributedString.Key: Any] = [
      .font: font, .foregroundColor: NSColor.white, .paragraphStyle: paragraph,
    ]

    // Most rows can use the whole image width. A row beside the close button stops short of it.
    func rowEnd(at y: CGFloat) -> CGFloat {
      let besideClose = y < closeClearance.maxY && y + height > closeClearance.minY
      return besideClose ? min(area.maxX, closeClearance.minX) : area.maxX
    }

    var result = Packing()
    var x = area.minX
    var y = area.minY
    for label in labels {
      let text = NSAttributedString(string: label, attributes: attributes)
      let idealWidth = ceil(text.size().width) + 2 * paddingX
      if x > area.minX, x + idealWidth > rowEnd(at: y), y + 2 * height + gap <= area.maxY {
        x = area.minX
        y += height + gap
      }
      let width = min(idealWidth, rowEnd(at: y) - x)
      if width < idealWidth {
        let shortened = NSAttributedString(
          string: String(label.prefix(1)) + "…", attributes: attributes)
        guard width >= ceil(shortened.size().width) + 2 * paddingX else { continue }
      } else {
        result.fullLabels += 1
      }
      let pill = CGRect(x: x, y: y, width: width, height: height)
      result.chips.append(Layout(
        background: pill, textRect: pill.insetBy(dx: paddingX, dy: paddingY), text: text, clipped: width < idealWidth))
      x = pill.maxX + gap
    }
    return result
  }
}
