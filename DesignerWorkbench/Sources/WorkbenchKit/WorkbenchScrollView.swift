import SwiftUI

/// Fade only the material extending under the chrome. The scroll indicators,
/// drag targets and keyboard focus stay on the native scroll view.
public struct WorkbenchScrollView<Content: View>: View {
  private let surface: Color
  private let inset: CGFloat
  private let reach: CGFloat
  private let content: Content

  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @State private var edges = ScrollEdgeFade(overflow: 0, distance: 0)

  public init(surface: Color, inset: CGFloat, reach: CGFloat = 16, @ViewBuilder content: () -> Content) {
    self.surface = surface
    self.inset = inset
    self.reach = reach
    self.content = content()
  }

  public var body: some View {
    ScrollView {
      content
        .onGeometryChange(for: ScrollEdgeFade.self) { proxy in
          guard let visible = proxy.bounds(of: .scrollView(axis: .vertical)) else {
            return ScrollEdgeFade(overflow: 0, distance: 0)
          }
          return ScrollEdgeFade(length: proxy.size.height, viewport: visible.height, offset: visible.minY)
        } action: { edges = $0 }
    }
    .overlay {
      if reach > 0 && !reduceTransparency && contrast != .increased {
        VStack(spacing: 0) {
          shade(from: .top, to: .bottom).opacity(edges.start)
          Spacer(minLength: 0)
          shade(from: .bottom, to: .top).opacity(edges.end)
        }
        .padding(.horizontal, inset)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
      }
    }
  }

  private func shade(from start: UnitPoint, to end: UnitPoint) -> some View {
    LinearGradient(stops: [
      .init(color: surface.opacity(0.96), location: 0),
      .init(color: surface.opacity(0.82), location: 0.15),
      .init(color: surface.opacity(0.48), location: 0.37),
      .init(color: surface.opacity(0.17), location: 0.62),
      .init(color: surface.opacity(0.035), location: 0.84),
      .init(color: surface.opacity(0), location: 1)
    ], startPoint: start, endPoint: end)
    .frame(height: reach)
  }
}
