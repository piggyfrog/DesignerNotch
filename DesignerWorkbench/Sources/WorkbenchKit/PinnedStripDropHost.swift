import AppKit
import SwiftUI

/// A native destination covering the strip's gaps and placeholders independently of the active tab.
@MainActor struct PinnedStripDropHost<Content: View>: NSViewRepresentable {
  let model: WorkbenchModel
  let content: Content

  func makeNSView(context: Context) -> PinnedStripDropView<Content> {
    PinnedStripDropView(model: model, rootView: content)
  }

  func updateNSView(_ view: PinnedStripDropView<Content>, context: Context) {
    view.rootView = content
  }
}

@MainActor final class PinnedStripDropView<Content: View>: NSHostingView<Content> {
  private weak var model: WorkbenchModel?

  init(model: WorkbenchModel, rootView: Content) {
    self.model = model
    super.init(rootView: rootView)
    registerForDraggedTypes(NativeWorkbenchDrop.imageTypes)
    wantsLayer = true
    layer?.cornerRadius = 8
  }

  required init(rootView: Content) { fatalError("Use init(model:rootView:)") }
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { update(sender) }
  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { update(sender) }
  override func draggingExited(_ sender: (any NSDraggingInfo)?) { highlight(false) }
  override func draggingEnded(_ sender: any NSDraggingInfo) { highlight(false) }
  override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    update(sender) == .copy
  }
  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    highlight(false)
    return NativeWorkbenchDrop.pinImage(sender, model: model)
  }

  private func update(_ sender: any NSDraggingInfo) -> NSDragOperation {
    let canReceive = NativeWorkbenchDrop.canReceiveImage(sender, model: model)
    highlight(canReceive)
    return canReceive ? .copy : []
  }

  private func highlight(_ active: Bool) {
    let width: CGFloat = active ? 1 : 0
    guard let layer, layer.borderWidth != width else { return }
    if active { layer.borderColor = NSColor.controlAccentColor.cgColor }
    layer.borderWidth = width
  }
}
