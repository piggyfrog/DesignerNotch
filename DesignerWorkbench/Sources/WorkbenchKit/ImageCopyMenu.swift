import AppKit
import IslandCore
import SwiftUI

extension View {
  /// Keep the existing click and drag gestures, including on a button's whole image frame.
  @MainActor @ViewBuilder func imageCopyMenu(
    when applicable: Bool = true, enabled: Bool = true, action: @escaping @MainActor () -> Void
  ) -> some View {
    if applicable {
      contentShape(Rectangle()).contextMenu {
        Button("复制图片", action: action).disabled(!enabled)
      }
    } else {
      self
    }
  }

  @MainActor func imageCopyMenu(item: ShelfItem, model: WorkbenchModel, enabled: Bool = true) -> some View {
    imageCopyMenu(when: ShelfGalleryCategory.kind(of: item) == .images,
      enabled: enabled && !model.downloadingOriginals.contains(item.id)) {
      model.copyImage(item)
    }
  }

  /// Music artwork is supplied as bytes rather than as a library file.
  @MainActor public func imageCopyMenu(artwork: Data?) -> some View {
    imageCopyMenu(when: artwork?.isEmpty == false) {
      guard let artwork else { return }
      do { try ClipboardWriter.writeImage(artwork) }
      catch { NSSound.beep() }
    }
  }
}
