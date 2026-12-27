import AppKit
import IslandCore
import SwiftUI
import WorkbenchKit

/// Unpinning, closing and moving are independent in the real library. Model
/// them separately here as well, using only the three built-in illustrations.
@MainActor struct GuidePinboard {
  typealias Item = GuidePractice.Print
  private(set) var pins = Item.allCases
  private(set) var order: [Item] = []
  private(set) var windows: [Item: GuideReference] = [:]
  private(set) var removed: Item?
  private(set) var preview: Item?
  var changed: Bool { pins.count != Item.allCases.count || !order.isEmpty }
  var single: GuideReference? { order.count == 1 ? order.first.flatMap { windows[$0] } : nil }

  func offset(_ item: Item) -> CGFloat {
    guard let index = pins.firstIndex(of: item) else { return 0 }
    return (CGFloat(index) - CGFloat(pins.count - 1) / 2) * 50
  }

  mutating func togglePreview(_ item: Item) {
    guard pins.contains(item) else { return }
    preview = preview == item ? nil : item
  }

  @discardableResult mutating func dismissPreview() -> Bool {
    guard preview != nil else { return false }
    preview = nil
    return true
  }

  mutating func place(_ item: Item, at point: CGPoint? = nil) {
    guard pins.contains(item) else { return }
    preview = nil
    var window = windows[item] ?? GuideReference()
    if let point {
      window.place(at: point)
    } else if windows[item] == nil && !windows.isEmpty {
      // Opening from the preview has no drop point. Keep earlier references
      // visible and never move a window the person already positioned.
      let positions: [CGFloat] = [344, 140, 242, 424, 60]
      let candidates = positions.map { GuideReference(at: CGPoint(x: $0, y: 150)) }
      func overlap(_ candidate: GuideReference) -> CGFloat {
        windows.values.reduce(CGFloat(0)) { sum, other in
          let area = candidate.rect.intersection(other.rect.insetBy(dx: -6, dy: -6))
          return sum + (area.isNull ? 0 : area.width * area.height)
        }
      }
      window = candidates.min { overlap($0) < overlap($1) } ?? window
    }
    windows[item] = window
    raise(item)
    removed = nil
  }

  mutating func raise(_ item: Item) {
    guard windows[item] != nil, order.last != item else { return }
    order.removeAll { $0 == item }
    order.append(item)
  }

  mutating func update(_ placement: GuideReference, for item: Item) {
    guard windows[item] != nil else { return }
    windows[item] = placement
    removed = nil
  }

  mutating func unpin(_ item: Item) {
    guard let index = pins.firstIndex(of: item) else { return }
    preview = nil
    pins.remove(at: index)
    removed = item
  }

  mutating func close(_ item: Item) {
    windows[item] = nil
    order.removeAll { $0 == item }
  }
}

/// Use the desktop reference gesture in a scaled, bottom-left coordinate space.
/// Only the exercise's rectangle changes. No window, pin or library record is created.
@MainActor struct GuideReference {
  static let scale: CGFloat = 0.625
  static let desktop = CGRect(x: 8, y: 89, width: GuidePractice.size.width - 16,
    height: GuidePractice.size.height - 97)
  static let image = CGSize(width: 180, height: 180)
  static let initialSide: CGFloat = 92
  private static let areas = [
    CGRect(x: desktop.minX / scale, y: (GuidePractice.size.height - desktop.maxY) / scale,
      width: desktop.width / scale, height: desktop.height / scale).insetBy(dx: -12, dy: -12)
  ]
  private var frame: CGRect

  init(at point: CGPoint = CGPoint(x: 344, y: 150)) {
    let side = Self.initialSide / Self.scale
    frame = CGRect(x: 0, y: 0, width: side, height: side)
    place(at: point)
  }

  mutating func place(at point: CGPoint) {
    let center = CGPoint(x: point.x / Self.scale, y: (GuidePractice.size.height - point.y) / Self.scale)
    frame = ReferenceFrameGeometry.placed(frame, at: center, imageSize: Self.image, in: Self.areas)
  }

  var rect: CGRect {
    CGRect(x: frame.minX * Self.scale, y: GuidePractice.size.height - frame.maxY * Self.scale,
      width: frame.width * Self.scale, height: frame.height * Self.scale)
  }

  var hintX: CGFloat {
    let center = GuidePractice.size.width / 2
    return rect.midX >= center ? min(center - 62, rect.minX - 88) : max(center + 62, rect.maxX + 88)
  }

  func begin(at pointer: CGPoint, mode: ReferenceFrameHit) -> ReferenceFrameGesture {
    ReferenceFrameGesture(frame: frame, pointer: Self.virtual(pointer), mode: mode, imageSize: Self.image)
  }

  mutating func update(_ gesture: inout ReferenceFrameGesture, pointer: CGPoint) {
    if let next = gesture.update(pointer: Self.virtual(pointer), areas: Self.areas) {
      frame = ReferenceFrameGeometry.fitted(next, imageSize: Self.image, to: Self.areas)
    }
  }

  mutating func finish(_ gesture: inout ReferenceFrameGesture, cancelled: Bool) {
    frame = gesture.finish(cancelled: cancelled, areas: Self.areas)
  }

  mutating func adjust(by points: CGFloat) {
    let inset = -points / (2 * Self.scale)
    frame = ReferenceFrameGeometry.fitted(frame.insetBy(dx: inset, dy: inset),
      imageSize: Self.image, to: Self.areas)
  }

  private static func virtual(_ pointer: CGPoint) -> CGPoint {
    CGPoint(x: pointer.x / scale, y: pointer.y / scale)
  }
}

struct GuideReferenceSurface: NSViewRepresentable {
  @Binding var placement: GuideReference
  @Binding var dragging: Bool
  @Binding var hovered: Bool

  func makeNSView(context: Context) -> Surface {
    let view = Surface()
    view.addTrackingArea(NSTrackingArea(rect: .zero,
      options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner: view))
    return view
  }
  func updateNSView(_ view: Surface, context: Context) {
    view.placement = placement
    view.changed = { placement = $0; dragging = $1 }
    view.hover = { hovered = $0 }
  }

  final class Surface: NSView {
    var placement = GuideReference()
    var changed: ((GuideReference, Bool) -> Void)?
    var hover: ((Bool) -> Void)?
    private var gesture: ReferenceFrameGesture?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hover?(true) }
    override func mouseExited(with event: NSEvent) { hover?(false) }

    override func resetCursorRects() {
      let edge = ReferenceFrameGeometry.edgeHitWidth
      let xs = [bounds.minX, bounds.minX + edge, bounds.maxX - edge, bounds.maxX]
      let ys = [bounds.minY, bounds.minY + edge, bounds.maxY - edge, bounds.maxY]
      for x in 0..<3 {
        for y in 0..<3 {
          let area = CGRect(x: xs[x], y: ys[y], width: xs[x + 1] - xs[x], height: ys[y + 1] - ys[y])
          let hit = ReferenceFrameGeometry.hit(CGPoint(x: area.midX, y: area.midY), in: bounds)
          if case .resize(let edges) = hit {
            addCursorRect(area, cursor: ReferenceResizeCursor.cursor(for: edges))
          } else { addCursorRect(area, cursor: .openHand) }
        }
      }
    }

    override func mouseDown(with event: NSEvent) {
      let point = convert(event.locationInWindow, from: nil)
      guard let mode = ReferenceFrameGeometry.hit(point, in: bounds) else { return }
      gesture = placement.begin(at: event.locationInWindow, mode: mode)
      (window as? GuidePanel)?.practiceDrag = self
    }

    override func mouseDragged(with event: NSEvent) {
      guard var gesture else { return }
      placement.update(&gesture, pointer: event.locationInWindow)
      self.gesture = gesture
      if gesture.moved { changed?(placement, true) }
    }

    override func mouseUp(with event: NSEvent) {
      guard var gesture else { return }
      (window as? GuidePanel)?.practiceDrag = nil
      placement.update(&gesture, pointer: event.locationInWindow)
      placement.finish(&gesture, cancelled: false)
      self.gesture = nil
      changed?(placement, false)
    }

    override func cancelOperation(_ sender: Any?) {
      guard var gesture else { return }
      (window as? GuidePanel)?.practiceDrag = nil
      placement.finish(&gesture, cancelled: true)
      self.gesture = nil
      changed?(placement, false)
    }
  }
}
