import SwiftUI

extension View {
  func shelfCardCaption<Caption: View>(
    onHoverOnly: Bool, @ViewBuilder caption: () -> Caption
  ) -> some View {
    modifier(ShelfCardCaption(onHoverOnly: onHoverOnly, caption: caption()))
  }
}

private struct ShelfCardCaption<Caption: View>: ViewModifier {
  let onHoverOnly: Bool
  let caption: Caption
  @State private var hovering = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func body(content: Content) -> some View {
    if onHoverOnly {
      content
        .overlay(alignment: .bottom) {
          caption
            .foregroundStyle(LibraryStyle.text)
            .background(.black.opacity(0.82))
            .opacity(hovering ? 1 : 0)
            .allowsHitTesting(hovering)
            .accessibilityHidden(!hovering)
        }
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
    } else {
      VStack(spacing: 0) {
        content
        caption
      }
    }
  }
}
