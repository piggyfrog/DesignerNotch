import IslandCore
import SwiftUI
import WorkbenchKit

struct ColorHistoryRange: Equatable {
  static let headerHeight: CGFloat = 25
  static let bottomInset: CGFloat = 3
  static let rowHeight: CGFloat = 32
  static let swatchSize: CGFloat = 20
  static let visibleLimit = 5
  let first: Int
  let last: Int
  let count: Int
  let fadeHeight: CGFloat

  static func height(count: Int) -> CGFloat {
    headerHeight + CGFloat(min(visibleLimit, max(1, count))) * rowHeight + bottomInset
  }

  init?(count: Int, offset: CGFloat, height: CGFloat) {
    let total = CGFloat(count) * Self.rowHeight
    guard (1...RecentColorStore.limit).contains(count), height.isFinite, height > 0,
      total > height, offset.isFinite else { return nil }
    let top = min(max(0, offset), total - height)
    first = Int(floor(top / Self.rowHeight)) + 1
    last = min(count, Int(ceil((top + height) / Self.rowHeight)))
    self.count = count
    // Feather partial rows only. A fully visible swatch stays true to its HEX value.
    func distanceToRowEdge(_ y: CGFloat) -> CGFloat {
      let part = y.truncatingRemainder(dividingBy: Self.rowHeight)
      return min(part, Self.rowHeight - part)
    }
    let margin = (Self.rowHeight - Self.swatchSize) / 2
    fadeHeight = min(margin, max(distanceToRowEdge(top), distanceToRowEdge(top + height)))
  }

  var text: String { first == last ? "\(first) / \(count)" : "\(first)–\(last) / \(count)" }
}

struct ColorSwatch: View {
  let color: PickedColor
  @Environment(\.pixelLength) private var pixelLength
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let rgb = color.components
    let shape = RoundedRectangle(cornerRadius: 5)
    shape
      .fill(Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue, opacity: 1))
      .overlay(shape.strokeBorder(.white.opacity(contrast == .increased ? 0.65 : 0.35),
        lineWidth: contrast == .increased ? 1 : pixelLength))
      .accessibilityHidden(true)
  }
}

struct RecentColorHistoryView: View {
  private struct CopyFeedback {
    let id = UUID()
    let color: PickedColor
    let succeeded: Bool
  }

  @ObservedObject var session: WorkbenchSession
  let hover: (Bool) -> Void
  let close: () -> Void
  @State private var hoveredColor: PickedColor?
  @State private var feedback: CopyFeedback?
  @State private var visibleRows: ColorHistoryRange?

  var body: some View {
    let surface = Color(white: 0.08)
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("最近颜色")
        Spacer(minLength: 4)
        if let visibleRows, visibleRows.count == session.recentColors.count {
          Text(visibleRows.text).font(.system(size: 10).monospacedDigit())
            .help("滚动查看最近取色")
            .accessibilityLabel("第 \(visibleRows.first) 到 \(visibleRows.last) 项，共 \(visibleRows.count) 项")
        }
      }
      .font(.system(size: 11, weight: .medium))
      .foregroundStyle(.secondary).padding(.horizontal, 12)
      .padding(.top, ColorHistoryRange.bottomInset)
      .frame(height: ColorHistoryRange.headerHeight)
      GeometryReader { viewport in
        let height = viewport.size.height
        let count = session.recentColors.count
        WorkbenchScrollView(surface: surface, inset: 5, reach: visibleRows?.fadeHeight ?? 0) {
          VStack(spacing: 0) {
            ForEach(session.recentColors) { color in
              colorRow(color)
            }
          }
          .onGeometryChange(for: ColorHistoryRange?.self) { content in
            ColorHistoryRange(count: count, offset: -content.frame(in: .named("color-history")).minY,
              height: height)
          } action: { visibleRows = $0 }
        }
        .coordinateSpace(name: "color-history")
        .scrollIndicators(.automatic)
        .id(session.recentColors.first?.id)
      }
      .padding(.bottom, ColorHistoryRange.bottomInset)
    }.foregroundStyle(.white).background(surface)
      .clipShape(IslandAccessoryShape.colorHistory)
      .overlay(IslandAccessoryShape.colorHistory.stroke(.white.opacity(0.12), lineWidth: 1)
        .allowsHitTesting(false))
      .modifier(IslandAccessoryHover(shape: .colorHistory) { inside in
        if !inside { hoveredColor = nil }
        hover(inside)
      })
      .task(id: feedback?.id) {
        guard let current = feedback else { return }
        do { try await Task.sleep(for: .milliseconds(current.succeeded ? 1200 : 2400)) }
        catch { return }
        if feedback?.id == current.id { feedback = nil }
      }
      .onDisappear { hoveredColor = nil; feedback = nil }
      .onExitCommand(perform: close).preferredColorScheme(.dark)
  }

  private func colorRow(_ color: PickedColor) -> some View {
    let copied = feedback?.color == color ? feedback?.succeeded : nil
    return ColorHistoryRow(color: color, highlighted: hoveredColor == color, copied: copied) {
      feedback = CopyFeedback(color: color, succeeded: session.copyColor(color, showNotice: false))
    }
    .onHover { inside in
      if inside { hoveredColor = color }
      else if hoveredColor == color { hoveredColor = nil }
    }
  }
}

struct ColorHistoryRow: View {
  let color: PickedColor
  let highlighted: Bool
  let copied: Bool?
  let copy: () -> Void
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let status = copied.map { $0 ? "已复制" : "复制失败" } ?? ""
    Button(action: copy) {
      HStack(spacing: 0) {
        ColorSwatch(color: color)
          .frame(width: ColorHistoryRange.swatchSize, height: ColorHistoryRange.swatchSize)
          .padding(.trailing, 8)
        Text(color.hex).font(.system(size: 12, design: .monospaced)).fixedSize()
        Spacer(minLength: 5)
        if let copied {
          ViewThatFits(in: .horizontal) {
            Text(status).font(.system(size: 11, weight: .medium)).fixedSize()
            WorkbenchGlyph(copied ? .selected : .warning, size: 12)
              .frame(width: 13, height: 13)
              .help(copied ? status : "复制失败，请重试")
          }
          .foregroundStyle(copied ? Color.white : .orange)
        } else if highlighted {
          WorkbenchGlyph(.copy, size: 12).frame(width: 13, height: 13)
            .foregroundStyle(.white.opacity(contrast == .increased ? 1 : 0.75))
        }
      }
      .lineLimit(1).padding(.horizontal, 12).frame(height: ColorHistoryRange.rowHeight)
      .background {
        RoundedRectangle(cornerRadius: 6)
          .fill(.white.opacity(highlighted ? (contrast == .increased ? 0.22 : 0.10) : 0))
          .padding(.horizontal, 5).padding(.vertical, 2)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("复制 \(color.hex)")
    .accessibilityValue(status)
  }
}
