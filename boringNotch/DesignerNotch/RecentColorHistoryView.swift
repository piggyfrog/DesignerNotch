import IslandCore
import SwiftUI
import WorkbenchKit

struct ColorSwatch: View {
  let color: PickedColor
  var body: some View {
    let rgb = color.components
    RoundedRectangle(cornerRadius: 4)
      .fill(Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue, opacity: 1))
      .overlay(RoundedRectangle(cornerRadius: 4).stroke(.white.opacity(0.45), lineWidth: 1))
      .accessibilityHidden(true)
  }
}
struct RecentColorHistoryView: View {
  @ObservedObject var session: WorkbenchSession
  let hover: (Bool) -> Void
  let close: () -> Void
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("最近颜色").font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary).padding(.horizontal, 12).frame(height: 28)
      ScrollView {
        VStack(spacing: 0) {
          ForEach(session.recentColors) { color in
            let copied = session.colorNotice == "已复制 \(color.hex)"
            Button {
              session.copyColor(color)
            } label: {
              HStack(spacing: 10) {
                ColorSwatch(color: color).frame(width: 18, height: 18)
                Text(color.hex).font(.system(size: 12, design: .monospaced))
                Spacer()
                WorkbenchGlyph(copied ? .selected : .copy, size: 12).frame(width: 13, height: 13).foregroundStyle(
                  .secondary)
              }.padding(.horizontal, 12).frame(height: 32).contentShape(Rectangle())
            }.buttonStyle(.plain).help("复制 \(color.hex)").accessibilityLabel("复制 \(color.hex)")
              .accessibilityValue(copied ? "已复制" : "")
          }
        }
      }.scrollIndicators(.automatic)
    }.foregroundStyle(.white).background(Color(white: 0.08))
      .clipShape(RoundedRectangle(cornerRadius: 10))
      .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.12), lineWidth: 1))
      .onHover(perform: hover).onExitCommand(perform: close).preferredColorScheme(.dark)
  }
}
