import SwiftUI

/// Draw only inside the displayed image, leaving the space around a fitted image clear.
struct ThumbnailTransparencyBackground: View {
  let image: CGImage
  var cell: CGFloat = 9
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    switch image.alphaInfo {
    case .none, .noneSkipFirst, .noneSkipLast:
      EmptyView()
    default:
      if contrast == .increased {
        Color(white: 0.46)
      } else {
        PhotoTransparencyGrid(cell: cell).background(Color(white: 0.30))
      }
    }
  }
}

struct PhotoTransparencyGrid: View {
  var cell: CGFloat = 9

  var body: some View {
    Canvas { context, bounds in
      guard cell.isFinite, cell > 0 else { return }
      for row in 0..<Int((bounds.height / cell).rounded(.up)) {
        for column in 0..<Int((bounds.width / cell).rounded(.up)) {
          let rect = CGRect(x: CGFloat(column) * cell, y: CGFloat(row) * cell, width: cell, height: cell)
          let shade = (row + column).isMultiple(of: 2) ? 0.12 : 0.20
          context.fill(Path(rect), with: .color(.white.opacity(shade)))
        }
      }
    }
    .accessibilityHidden(true)
  }
}
