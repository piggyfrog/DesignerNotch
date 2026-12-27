import AppKit
import IslandCore
import SwiftUI
import WorkbenchKit

/// A small, self-contained exercise. All coordinates and pixels belong to
/// the guide's illustration. It has no access to a workbench session.
@MainActor struct GuideToolPractice {
  enum Tool: String { case color = "取色", capture = "截图" }
  static let side: CGFloat = 146
  static let bounds = CGRect(x: 0, y: 0, width: side, height: side)
  static let sample = LibraryPracticeImage.stairs
  struct Poster: View {
    var body: some View { sample.artwork(side: side) }
  }

  private static let scale: CGFloat = 2
  private static let image: CGImage? = {
    let illustration = ImageRenderer(content: Poster())
    illustration.scale = scale
    return illustration.cgImage
  }()
  // Keep the colour space explicit. NSBitmapImageRep.colorAt can otherwise
  // interpret the sample as device RGB before it is converted to sRGB.
  private static let pixels: [UInt8] = {
    guard let image, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return [] }
    let stride = image.width * 4
    var rgba = [UInt8](repeating: 0, count: image.height * stride)
    rgba.withUnsafeMutableBytes { bytes in
      guard let target = CGContext(data: bytes.baseAddress, width: image.width, height: image.height,
        bitsPerComponent: 8, bytesPerRow: stride, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
      else { return }
      target.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return rgba
  }()

  var active: Tool?
  private(set) var history: [PickedColor] = []
  private(set) var copied: PickedColor?
  private(set) var area: CGRect?
  private(set) var missed = false

  mutating func show(_ tool: Tool?) {
    active = tool
    missed = false
    copied = nil
  }

  static func color(at point: CGPoint) -> PickedColor? {
    guard bounds.contains(point), let image else { return nil }
    let index = (Int(point.y * scale) * image.width + Int(point.x * scale)) * 4
    guard pixels.indices.contains(index + 3), pixels[index + 3] == 255 else { return nil }
    return PickedColor(red: Double(pixels[index]) / 255, green: Double(pixels[index + 1]) / 255,
      blue: Double(pixels[index + 2]) / 255)
  }

  static func selection(from start: CGPoint, to end: CGPoint) -> CGRect? {
    guard bounds.contains(start), end.x.isFinite, end.y.isFinite else { return nil }
    let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
      width: abs(end.x - start.x), height: abs(end.y - start.y)).integral.intersection(bounds)
    return rect.isEmpty ? nil : rect
  }

  mutating func finish(from start: CGPoint, to end: CGPoint) {
    switch active {
    case .color:
      guard let color = Self.color(at: end) else { return }
      history.removeAll { $0 == color }
      history.insert(color, at: 0)
      history = Array(history.prefix(3))
      copied = nil
    case .capture:
      guard let rect = Self.selection(from: start, to: end), min(rect.width, rect.height) >= 8 else {
        missed = true
        return
      }
      area = rect
      missed = false
    case nil: break
    }
  }

  mutating func tryCopy(_ color: PickedColor) {
    if active == .color, history.contains(color) { copied = color }
  }

  mutating func demonstrate() {
    let point = CGPoint(x: 44, y: 42)
    finish(from: CGPoint(x: 12, y: 10), to: active == .color ? point : CGPoint(x: 97, y: 75))
  }

  var preview: CGImage? {
    guard let area else { return nil }
    return Self.image?.cropping(to: area.applying(CGAffineTransform(scaleX: Self.scale, y: Self.scale)))
  }
}

struct GuideToolSample: View {
  typealias Practice = GuideToolPractice
  let tool: Practice.Tool
  @Binding var practice: Practice
  @State private var selection: CGRect?
  @State private var sampled: PickedColor?
  @State private var hovered: PickedColor?
  private static var side: CGFloat { Practice.side }

  var body: some View {
    HStack(spacing: 22) {
      poster
      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Text(tool.rawValue + "练习").font(.headline).fixedSize()
          Spacer(minLength: 0)
          if let sampled, !practice.history.isEmpty {
            swatch(sampled).fixedSize()
          }
          Button { practice.show(nil) } label: {
            Image(systemName: "xmark.circle.fill").font(.system(size: 16))
              .frame(width: 22, height: 22).contentShape(Rectangle())
          }
          .buttonStyle(.plain).accessibilityLabel("退出工具练习").help("退出练习  Esc")
        }
        if tool == .color { picker } else { capture }
      }
      .frame(width: 172, height: Self.side, alignment: .topLeading)
    }
    .padding(.horizontal, 14).padding(.vertical, 12)
    .background(.black.opacity(0.33), in: RoundedRectangle(cornerRadius: 14))
  }

  private var poster: some View {
    Practice.Poster()
      .overlay {
        if tool == .capture, let rect = selection ?? practice.area {
          Path { path in
            path.addRect(Practice.bounds)
            path.addRect(rect)
          }
          .fill(.black.opacity(0.48), style: FillStyle(eoFill: true))
          .clipShape(RoundedRectangle(cornerRadius: 7))
          Rectangle().strokeBorder(.white, lineWidth: 1.5)
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
        }
      }
      .overlay {
        GuideDragSurface(pressed: nil, cursor: .crosshair, moved: { delta, point in
          guard let point else { selection = nil; return }
          if tool == .capture {
            selection = Practice.selection(from: CGPoint(x: point.x - delta.width, y: point.y - delta.height), to: point)
          } else {
            sampled = Practice.color(at: point)
          }
        }) { start, end in
          practice.finish(from: start, to: end)
          sampled = nil
        }
      }
      .onContinuousHover { phase in
        if case .active(let point) = phase, tool == .color {
          sampled = Practice.color(at: point)
        } else { sampled = nil }
      }
      .accessibilityRepresentation {
        Button(tool == .color ? "从示例海报取橙色" : "框选示例海报的太阳") { practice.demonstrate() }
      }
  }

  @ViewBuilder private var picker: some View {
    Text(practice.history.isEmpty ? "点左图选一种颜色" : "点色块练习复制 HEX")
    if practice.history.isEmpty {
      Spacer(minLength: 0)
      if let sampled { swatch(sampled) } else { exampleButton }
      Spacer(minLength: 0)
    } else {
      VStack(spacing: 2) {
        ForEach(practice.history) { color in
          Button { practice.tryCopy(color) } label: {
            HStack {
              swatch(color)
              Spacer()
              if practice.copied == color { Image(systemName: "checkmark") }
              else if hovered == color { Image(systemName: "doc.on.doc") }
            }
            .padding(.horizontal, 6).frame(height: 22)
            .background(.white.opacity(hovered == color ? 0.15 : 0.06), in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain).onHover { hovered = $0 ? color : (hovered == color ? nil : hovered) }
          .accessibilityLabel("模拟复制 \(color.hex)")
          .accessibilityValue(practice.copied == color ? "已练习" : "")
        }
      }
      Spacer(minLength: 0)
    }
    Text(practice.copied.map { "已模拟复制 \($0.hex)" } ?? "练习不会更改剪贴板")
      .font(.caption).foregroundStyle(.white.opacity(0.8))
  }

  private func swatch(_ color: PickedColor) -> some View {
    let rgb = color.components
    return HStack(spacing: 8) {
      RoundedRectangle(cornerRadius: 4)
        .fill(Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(0.35), lineWidth: 0.5))
        .frame(width: 16, height: 16)
      Text(color.hex).font(.system(size: 12, design: .monospaced))
    }
  }

  @ViewBuilder private var capture: some View {
    Text(practice.missed ? "试试拖出更大的选区" : "在左图拖出一个选区")
    Spacer(minLength: 0)
    if let preview = practice.preview {
      Image(decorative: preview, scale: 2).resizable().scaledToFit()
        .frame(width: 120, height: 52, alignment: .leading)
        .accessibilityLabel("示例截图")
    } else {
      exampleButton
    }
    Spacer(minLength: 0)
    Text(practice.area == nil ? "仅练习，不会截取桌面" : "实际截图会存入灵感库")
      .font(.caption).foregroundStyle(.white.opacity(0.8))
  }

  private var exampleButton: some View {
    Button { practice.demonstrate() } label: {
      Label("查看演示", systemImage: "play.fill")
        .font(.system(size: 11, weight: .semibold))
        .padding(.horizontal, 11).frame(height: 24)
        .background(.white.opacity(0.12), in: Capsule())
    }
    .buttonStyle(.plain)
  }
}
