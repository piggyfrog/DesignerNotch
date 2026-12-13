import SwiftUI

enum PhotoCropPreset: String, CaseIterable, Identifiable {
  case free = "自由", original = "原比例", square = "1:1", portrait = "4:5", photo = "3:2", wide = "16:9"
  var id: Self { self }

  func normalizedRatio(for pixels: CGSize) -> CGFloat? {
    let ratio: CGFloat
    switch self {
    case .free: return nil
    case .original: return 1
    case .square: ratio = 1
    case .portrait: ratio = 4.0 / 5
    case .photo: ratio = 3.0 / 2
    case .wide: ratio = 16.0 / 9
    }
    return ratio * pixels.height / pixels.width
  }
}

enum PhotoCrop {
  static let full = CGRect(x: 0, y: 0, width: 1, height: 1)

  enum Corner: CaseIterable {
    case topLeft, topRight, bottomLeft, bottomRight
    var left: Bool { self == .topLeft || self == .bottomLeft }
    var top: Bool { self == .topLeft || self == .topRight }

    func point(in rect: CGRect) -> CGPoint {
      CGPoint(x: left ? rect.minX : rect.maxX, y: top ? rect.minY : rect.maxY)
    }
  }

  static func centered(ratio: CGFloat, about point: CGPoint) -> CGRect {
    let width = min(1, ratio)
    let height = min(1, 1 / ratio)
    return CGRect(x: min(max(0, point.x - width / 2), 1 - width),
      y: min(max(0, point.y - height / 2), 1 - height), width: width, height: height)
  }

  static func move(_ rect: CGRect, by delta: CGSize) -> CGRect {
    CGRect(x: min(max(0, rect.minX + delta.width), max(0, 1 - rect.width)),
      y: min(max(0, rect.minY + delta.height), max(0, 1 - rect.height)),
      width: rect.width, height: rect.height)
  }

  static func resize(_ rect: CGRect, corner: Corner, by delta: CGSize, ratio: CGFloat?) -> CGRect {
    let anchor = CGPoint(x: corner.left ? rect.maxX : rect.minX, y: corner.top ? rect.maxY : rect.minY)
    let maxWidth = corner.left ? anchor.x : 1 - anchor.x
    let maxHeight = corner.top ? anchor.y : 1 - anchor.y
    let desiredWidth = rect.width + (corner.left ? -delta.width : delta.width)
    let desiredHeight = rect.height + (corner.top ? -delta.height : delta.height)
    let width: CGFloat
    let height: CGFloat
    if let ratio {
      let limit = min(maxHeight, maxWidth / ratio)
      let projection = (ratio * desiredWidth + desiredHeight) / (ratio * ratio + 1)
      height = min(limit, max(projection, min(0.025 / min(ratio, 1), limit)))
      width = min(maxWidth, height * ratio)
    } else {
      width = min(maxWidth, max(desiredWidth, 0.025))
      height = min(maxHeight, max(desiredHeight, 0.025))
    }
    return CGRect(x: corner.left ? anchor.x - width : anchor.x,
      y: corner.top ? anchor.y - height : anchor.y, width: width, height: height)
  }

  /// The crop uses screen coordinates. Core Image counts its rows from the bottom.
  static func pixelRect(_ crop: CGRect, size: CGSize) -> CGRect {
    let left = min(size.width - 1, max(0, (crop.minX * size.width).rounded()))
    let top = min(size.height - 1, max(0, (crop.minY * size.height).rounded()))
    let right = max(left + 1, min(size.width, (crop.maxX * size.width).rounded()))
    let bottom = max(top + 1, min(size.height, (crop.maxY * size.height).rounded()))
    return CGRect(x: left, y: size.height - bottom, width: right - left, height: bottom - top)
  }
}

struct PhotoCropOverlay: View {
  @Binding var crop: CGRect
  let size: CGSize
  let ratio: CGFloat?
  @State private var dragStart: CGRect?

  var body: some View {
    let box = CGRect(x: crop.minX * size.width, y: crop.minY * size.height,
      width: crop.width * size.width, height: crop.height * size.height)
    ZStack(alignment: .topLeading) {
      Canvas { context, canvas in
        let mask = Path { path in
          path.addRect(CGRect(origin: .zero, size: canvas))
          path.addRect(box)
        }
        context.fill(mask, with: .color(.black.opacity(0.57)), style: FillStyle(eoFill: true))
        let guides = Path { path in
          for line in 1...2 {
            let x = box.minX + box.width * CGFloat(line) / 3
            let y = box.minY + box.height * CGFloat(line) / 3
            path.move(to: CGPoint(x: x, y: box.minY))
            path.addLine(to: CGPoint(x: x, y: box.maxY))
            path.move(to: CGPoint(x: box.minX, y: y))
            path.addLine(to: CGPoint(x: box.maxX, y: y))
          }
        }
        context.stroke(guides, with: .color(.white.opacity(0.55)), lineWidth: 0.7)
        context.stroke(Path(box), with: .color(.white), lineWidth: 1)
      }
      .allowsHitTesting(false)
      Color.clear
        .contentShape(Rectangle())
        .frame(width: box.width, height: box.height)
        .position(x: box.midX, y: box.midY)
        .gesture(drag(corner: nil))
      ForEach(PhotoCrop.Corner.allCases, id: \.self) { corner in
        let point = corner.point(in: box)
        RoundedRectangle(cornerRadius: 2)
          .fill(.white)
          .frame(width: 11, height: 11)
          .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(.black.opacity(0.4)) }
          .frame(width: 26, height: 26).contentShape(Rectangle())
          .position(x: point.x, y: point.y)
          .gesture(drag(corner: corner))
      }
    }
    .frame(width: size.width, height: size.height)
    .coordinateSpace(name: "photo-crop-canvas")
    .accessibilityHidden(true)
  }

  private func drag(corner: PhotoCrop.Corner?) -> some Gesture {
    DragGesture(minimumDistance: 1, coordinateSpace: .named("photo-crop-canvas"))
      .onChanged { value in
        let original = dragStart ?? crop
        dragStart = original
        let delta = CGSize(width: value.translation.width / size.width,
          height: value.translation.height / size.height)
        crop = corner.map { PhotoCrop.resize(original, corner: $0, by: delta, ratio: ratio) }
          ?? PhotoCrop.move(original, by: delta)
      }
      .onEnded { _ in dragStart = nil }
  }
}
