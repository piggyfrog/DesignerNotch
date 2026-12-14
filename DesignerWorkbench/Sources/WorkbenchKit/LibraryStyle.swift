import SwiftUI

enum LibraryStyle {
  static let chrome = Color(red: 0.126, green: 0.129, blue: 0.147)
  static let canvas = Color(red: 0.073, green: 0.076, blue: 0.088)
  static let panel = Color(red: 0.100, green: 0.103, blue: 0.120)
  static let card = Color(red: 0.145, green: 0.150, blue: 0.173)
  static let well = Color.black.opacity(0.22)
  static let accent = Color(red: 0.78, green: 0.71, blue: 0.99)
  static let text = Color(white: 0.94)
  static let muted = Color(red: 0.64, green: 0.66, blue: 0.72)
  static let stroke = Color.white.opacity(0.09)
  static let selection = accent.opacity(0.15)
  static let corner: CGFloat = 8
  static let cardCorner: CGFloat = 10

  static var divider: some View { Divider().overlay(stroke).accessibilityHidden(true) }
}

struct LibraryButtonStyle: ButtonStyle {
  enum Emphasis { case primary, control, quiet, selected }

  var emphasis: Emphasis = .control
  var height: CGFloat = 28
  var padding: CGFloat = 9
  var cornerRadius: CGFloat = LibraryStyle.corner

  func makeBody(configuration: Configuration) -> some View {
    LibraryButtonFace(configuration: configuration, emphasis: emphasis, height: height, padding: padding,
      cornerRadius: cornerRadius)
  }
}

private struct LibraryButtonFace: View {
  @Environment(\.isEnabled) private var enabled
  @State private var hovered = false
  let configuration: ButtonStyleConfiguration
  let emphasis: LibraryButtonStyle.Emphasis
  let height: CGFloat
  let padding: CGFloat
  let cornerRadius: CGFloat

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius)
    let active = enabled && (hovered || configuration.isPressed)
    configuration.label
      .font(.subheadline.weight(.medium))
      .foregroundStyle(foreground)
      .padding(.horizontal, padding)
      .frame(minWidth: height, minHeight: height)
      .background(background, in: shape)
      .overlay {
        shape.fill(.white.opacity(active ? (configuration.isPressed ? 0.12 : 0.07) : 0))
          .allowsHitTesting(false)
      }
      .overlay(shape.strokeBorder(emphasis == .control ? LibraryStyle.stroke : .clear).allowsHitTesting(false))
      .contentShape(shape)
      .opacity(enabled ? 1 : 0.42)
      .onHover { hovered = $0 }
  }

  private var foreground: Color {
    switch emphasis {
    case .primary: LibraryStyle.canvas
    case .selected: LibraryStyle.accent
    case .quiet: LibraryStyle.muted
    case .control: LibraryStyle.text
    }
  }

  private var background: Color {
    switch emphasis {
    case .primary: LibraryStyle.accent
    case .selected: LibraryStyle.selection
    case .quiet: .clear
    case .control: LibraryStyle.card
    }
  }
}

extension View {
  func libraryField(focused: Bool, fill: Color = LibraryStyle.well) -> some View {
    let shape = RoundedRectangle(cornerRadius: LibraryStyle.corner)
    return self
      .background(fill, in: shape)
      .overlay(shape.strokeBorder(focused ? LibraryStyle.accent.opacity(0.70) : LibraryStyle.stroke)
        .allowsHitTesting(false))
  }
}

struct LibraryEmptyState: View {
  let title: String
  let symbol: String
  var detail: String? = nil

  var body: some View {
    VStack(spacing: 9) {
      Image(systemName: symbol)
        .font(.system(size: 21, weight: .medium))
        .foregroundStyle(LibraryStyle.muted)
        .frame(width: 48, height: 48)
        .background(LibraryStyle.card, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityHidden(true)
      Text(title).font(.headline).foregroundStyle(LibraryStyle.text)
      if let detail {
        Text(detail).font(.callout).foregroundStyle(LibraryStyle.muted)
      }
    }
    .multilineTextAlignment(.center)
    .padding(16)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
