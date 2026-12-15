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
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var contrast

  func body(content: Content) -> some View {
    if onHoverOnly {
      content
        .overlay(alignment: .bottom) {
          caption
            .foregroundStyle(LibraryStyle.text)
            .background {
              if reduceTransparency || contrast == .increased {
                Color.black
              } else {
                LinearGradient(stops: [
                  .init(color: .clear, location: 0),
                  .init(color: .black.opacity(0.72), location: 0.38),
                  .init(color: .black.opacity(0.88), location: 1),
                ], startPoint: .top, endPoint: .bottom)
                .padding(.top, -10)
              }
            }
            .opacity(hovering ? 1 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
            .allowsHitTesting(hovering)
            .accessibilityHidden(!hovering)
        }
        .onHover { hovering = $0 }
        .onDisappear { hovering = false }
    } else {
      VStack(spacing: 0) {
        content
        caption
      }
    }
  }
}
