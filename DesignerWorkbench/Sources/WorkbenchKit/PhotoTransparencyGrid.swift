import SwiftUI

struct PhotoTransparencyGrid: View {
  var body: some View {
    Canvas { context, bounds in
      let cell: CGFloat = 9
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
