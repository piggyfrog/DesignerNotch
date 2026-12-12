import AppKit
import SwiftUI

/// The app's controls use platform symbols with a shared monochrome weight.
public enum WorkbenchSymbol: String, CaseIterable, Sendable {
  case island = "rectangle.topthird.inset.filled"
  case library = "photo.fill.on.rectangle.fill"
  case photo = "photo.fill"
  case photoUnavailable = "photo.badge.exclamationmark"
  case eyedropper = "eyedropper.full"
  case screenshot = "scissors"
  case paste = "clipboard.fill"
  case clipboard = "list.clipboard.fill"
  case terminal = "terminal.fill"
  case music = "music.note"
  case play = "play.fill"
  case pause = "pause.fill"
  case previous = "backward.end.fill"
  case next = "forward.end.fill"
  case collapse = "chevron.up"
  case openBelow = "chevron.down"
  case expand = "arrow.up.left.and.arrow.down.right"
  case shrink = "arrow.down.right.and.arrow.up.left"
  case close = "xmark"
  case closeCircle = "xmark.circle.fill"
  case closeWindows = "xmark.rectangle.fill"
  case trash = "trash.fill"
  case tag = "tag.fill"
  case pin = "pin.fill"
  case pinOutline = "pin"
  case unpin = "pin.slash.fill"
  case search = "magnifyingglass"
  case more = "ellipsis"
  case moreCircle = "ellipsis.circle.fill"
  case document = "doc.fill"
  case copy = "doc.on.doc.fill"
  case link = "link"
  case text = "text.alignleft"
  case filter = "line.3.horizontal.decrease.circle.fill"
  case external = "arrow.up.right"
  case warning = "exclamationmark.circle.fill"
  case clock = "clock.fill"
  case drag = "hand.draw.fill"
  case selected = "checkmark.circle.fill"
  case add = "plus"

  @MainActor public func nativeImage(
    size: CGFloat, accessibilityDescription: String? = nil
  ) -> NSImage? {
    NSImage(systemSymbolName: rawValue, accessibilityDescription: accessibilityDescription)?
      .withSymbolConfiguration(.init(pointSize: size, weight: .semibold))
  }
}

public struct WorkbenchGlyph: View {
  private let symbol: WorkbenchSymbol
  private let size: CGFloat?

  public init(_ symbol: WorkbenchSymbol, size: CGFloat? = nil) {
    self.symbol = symbol
    self.size = size
  }

  public var body: some View {
    Image(systemName: symbol.rawValue)
      .font(size.map { .system(size: $0, weight: .semibold) })
      .fontWeight(.semibold)
      .symbolRenderingMode(.monochrome)
  }
}

extension WorkbenchSymbol {
  @MainActor func label(_ title: String) -> some View {
    Label {
      Text(title)
    } icon: {
      WorkbenchGlyph(self)
    }
  }
}
