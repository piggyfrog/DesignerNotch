import SwiftUI

extension EnvironmentValues {
  // Reserve the same area before and during hover so media badges stay put.
  @Entry var shelfCaptionInset: CGFloat = 0
}

/// Very short previews cannot fit both a centered warning and a title.
struct ShelfCaptionWarning: PreferenceKey {
  static let defaultValue: String? = nil
  static func reduce(value: inout String?, nextValue: () -> String?) {
    if value == nil { value = nextValue() }
  }
}

extension View {
  func shelfCardCaption<Caption: View>(
    onHoverOnly: Bool, height: CGFloat, @ViewBuilder caption: () -> Caption
  ) -> some View {
    modifier(ShelfCardCaption(onHoverOnly: onHoverOnly, height: height, caption: caption()))
  }
}

private struct ShelfCardCaption<Caption: View>: ViewModifier {
  let onHoverOnly: Bool
  let height: CGFloat
  let caption: Caption
  private let fade: CGFloat = 10
  @State private var hovering = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var contrast

  func body(content: Content) -> some View {
    if onHoverOnly {
      content
        .environment(\.shelfCaptionInset, height + fade)
        .overlayPreferenceValue(ShelfCaptionWarning.self) { warning in
          HStack(spacing: 0) {
            if let warning {
              WorkbenchGlyph(.warning, size: 12).foregroundStyle(.orange)
                .padding(.leading, 10).help(warning).accessibilityLabel(warning)
            }
            caption
          }
          .frame(height: height)
          .foregroundStyle(LibraryStyle.text)
          .background {
            if warning == nil { captionBackground.allowsHitTesting(false) }
          }
          .frame(maxHeight: .infinity, alignment: warning == nil ? .bottom : .center)
          .background {
            if warning != nil {
              (contrast == .increased ? Color.black : LibraryStyle.card).allowsHitTesting(false)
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
        caption.frame(height: height)
      }
    }
  }

  @ViewBuilder private var captionBackground: some View {
    if reduceTransparency || contrast == .increased {
      Color.black
    } else {
      LinearGradient(stops: [
        .init(color: .clear, location: 0),
        .init(color: .black.opacity(0.72), location: 0.38),
        .init(color: .black.opacity(0.88), location: 1),
      ], startPoint: .top, endPoint: .bottom)
      .padding(.top, -fade)
    }
  }
}
