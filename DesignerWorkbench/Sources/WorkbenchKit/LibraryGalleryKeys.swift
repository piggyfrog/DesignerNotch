import AppKit
import SwiftUI

extension ShelfGalleryLayout.Plan {
  enum Direction { case up, down, left, right }

  /// Move along the actual masonry columns. A tall item may sit beside
  /// multiple short ones, so prefer the neighbor alongside its midpoint.
  func neighbor(of index: Int, toward direction: Direction) -> Int? {
    guard placements.indices.contains(index) else { return nil }
    let current = placements[index]
    switch direction {
    case .up, .down:
      let stack = columns[current.column]
      guard let row = stack.firstIndex(where: { $0.index == index }) else { return nil }
      let next = row + (direction == .up ? -1 : 1)
      return stack.indices.contains(next) ? stack[next].index : nil
    case .left, .right:
      let column = current.column + (direction == .left ? -1 : 1)
      guard columns.indices.contains(column) else { return nil }
      let stack = columns[column]
      let y = current.frame.midY
      guard let i = stack.firstIndex(where: { $0.frame.maxY >= y }) else { return stack.last?.index }
      if i > 0 && y - stack[i - 1].frame.maxY < stack[i].frame.minY - y {
        return stack[i - 1].index
      }
      return stack[i].index
    }
  }
}

/// Participate in AppKit's responder chain only while the user is browsing
/// the grid. Text editors, the inspector and other windows keep their keys.
@MainActor struct LibraryGalleryKeys: NSViewRepresentable {
  enum Action: Equatable {
    case move(ShelfGalleryLayout.Plan.Direction)
    case preview, open, copy

    init?(event: NSEvent) {
      guard event.type == .keyDown,
        event.modifierFlags.intersection([.command, .control, .shift, .option]).isEmpty
      else { return nil }
      switch event.keyCode {
      case 123: self = .move(.left)
      case 124: self = .move(.right)
      case 125: self = .move(.down)
      case 126: self = .move(.up)
      case 36, 76: self = .open
      case 49: self = .preview
      default: return nil
      }
    }
  }

  @MainActor final class Focus {
    weak var target: Target?

    var isBrowsing: Bool {
      guard let target else { return false }
      return target.window?.firstResponder === target
    }

    func select() {
      guard let target, let window = target.window, window.attachedSheet == nil else { return }
      window.makeFirstResponder(target)
    }

    /// Include the two fade margins when revealing a tile. Use the standard
    /// SwiftUI scroll target if the host isn't backed by an AppKit scroll view.
    func reveal(_ frame: CGRect) -> Bool {
      guard let target, let scroll = target.enclosingScrollView, let document = scroll.documentView,
        document.isFlipped, target.bounds.width > 0
      else { return false }
      let inset = LibraryGallerySizing.padding
      let area = frame.offsetBy(dx: inset, dy: inset).insetBy(dx: 0, dy: -inset)
      guard area.height <= scroll.contentSize.height else { return false }
      document.scrollToVisible(area)
      return true
    }
  }

  let focus: Focus
  let canCopy: Bool
  let perform: (Action) -> Void

  func makeNSView(context: Context) -> Target { Target() }
  func updateNSView(_ view: Target, context: Context) {
    focus.target = view
    view.canCopy = canCopy
    view.perform = perform
  }

  final class Target: NSView, NSMenuItemValidation {
    var canCopy = false
    var perform: ((Action) -> Void)?
    override var acceptsFirstResponder: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    private var active: Bool { window?.firstResponder === self && window?.attachedSheet == nil }

    override func keyDown(with event: NSEvent) {
      guard active, let action = Action(event: event) else { super.keyDown(with: event); return }
      if event.isARepeat, action == .open || action == .preview { return }
      perform?(action)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
      menuItem.action == #selector(copy(_:)) && active && canCopy
    }

    @objc func copy(_ sender: Any?) {
      if active && canCopy { perform?(.copy) }
    }
  }
}
