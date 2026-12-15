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

struct ShelfCaptionLayout {
  let height: CGFloat
  let fade: CGFloat

  init(height: CGFloat, imageHeight: CGFloat? = nil) {
    // Keep the space reserved for video playback and duration badges stable.
    guard let imageHeight, imageHeight.isFinite, imageHeight > 0 else {
      self.height = height
      fade = 10
      return
    }
    // Leave room for the 24-point controls, including on panoramic thumbnails.
    self.height = min(height, max(26, imageHeight / 2))
    fade = min(28, max(5, (imageHeight - self.height) * 0.22))
  }
}

extension View {
  func shelfCardCaption<Caption: View>(
    onHoverOnly: Bool, height: CGFloat, imageHeight: CGFloat? = nil, @ViewBuilder caption: () -> Caption
  ) -> some View {
    let layout = ShelfCaptionLayout(height: height, imageHeight: imageHeight)
    return modifier(ShelfCardCaption(onHoverOnly: onHoverOnly, height: layout.height,
      fade: layout.fade, caption: caption()))
  }
}

private struct ShelfCardCaption<Caption: View>: ViewModifier {
  let onHoverOnly: Bool
  let height: CGFloat
  let fade: CGFloat
  let caption: Caption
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
      let line = (fade + height * 0.30) / (height + fade)
      LinearGradient(stops: [
        .init(color: .black.opacity(0), location: 0),
        .init(color: .black.opacity(0.07), location: line * 0.24),
        .init(color: .black.opacity(0.31), location: line * 0.52),
        .init(color: .black.opacity(0.61), location: line * 0.80),
        .init(color: .black.opacity(0.75), location: line),
        .init(color: .black.opacity(0.82), location: line + (1 - line) * 0.45),
        .init(color: .black.opacity(0.85), location: 1),
      ], startPoint: .top, endPoint: .bottom)
      .padding(.top, -fade)
    }
  }
}
