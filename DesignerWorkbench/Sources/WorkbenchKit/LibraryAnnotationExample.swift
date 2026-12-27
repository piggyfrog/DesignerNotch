import SwiftUI

/// Static artwork and captions shared by the first-run practice and the model
/// panel. Opening an example needs no shelf, model, network or pasteboard.
public enum LibraryPracticeImage: String, CaseIterable, Sendable {
  case sun = "橙色落日", stairs = "蓝色阶梯", wave = "绿色海浪"

  public var details: String {
    switch self {
    case .sun: "橙色的太阳落在深色水平线后，像海边的夕阳。"
    case .stairs: "蓝色楼梯旁有一轮橙色的太阳，右侧是三角形的阴影。"
    case .wave: "绿色背景上有米色的波浪线，像层层起伏的海水。"
    }
  }

  public var searchDetails: String {
    "\(rawValue) · \(tags.joined(separator: "、"))\n\(details)"
  }

  public var tags: [String] {
    switch self {
    case .sun: ["日落", "圆形", "几何", "海报"]
    case .stairs: ["台阶", "建筑", "几何", "海报"]
    case .wave: ["大海", "曲线", "水波", "海报"]
    }
  }

  public static let examples = allCases.map {
    LibrarySearchPractice.Example(title: $0.rawValue, tags: $0.tags, description: $0.details)
  }

  public static func results(for query: String, tag: String? = nil) -> LibrarySearchPractice.Results {
    LibrarySearchPractice.results(query, examples: examples, tag: tag)
  }

  var originalName: String {
    switch self {
    case .sun: "IMG_3041.png"
    case .stairs: "IMG_3042.png"
    case .wave: "IMG_3043.png"
    }
  }

  var searchTerm: String {
    switch self {
    case .sun: "落日"
    case .stairs: "三角形"
    case .wave: "水波"
    }
  }

  func example(annotated: Bool) -> LibrarySearchPractice.Example {
    annotated ? .init(title: rawValue + ".png", tags: tags, description: details)
      : .init(title: originalName, tags: [], description: "")
  }

  @MainActor public func artwork(side: CGFloat) -> some View {
    Canvas { context, size in
      context.scaleBy(x: size.width / 100, y: size.height / 100)
      let paper = CGRect(x: 0, y: 0, width: 100, height: 100)
      // Use the same 8-bit sRGB palette that the guide displays when sampling.
      let ink = Color(.sRGB, red: 18 / 255, green: 23 / 255, blue: 64 / 255)
      let lava = Color(.sRGB, red: 1, green: 87 / 255, blue: 31 / 255)
      let ivory = Color(.sRGB, red: 1, green: 232 / 255, blue: 184 / 255)
      context.fill(Path(paper), with: .color(ivory))
      switch self {
      case .stairs:
        context.fill(Path(ellipseIn: .init(x: 14, y: 13, width: 32, height: 32)), with: .color(lava))
        for index in 0...6 {
          let offset = CGFloat(index) * 14
          context.fill(Path(CGRect(x: offset, y: 85 - offset * 0.86, width: 16, height: 100)),
            with: .color(Color(.sRGB, red: 26 / 255, green: 69 / 255, blue: 242 / 255)))
        }
        var shadow = Path()
        shadow.move(to: CGPoint(x: 4, y: 100))
        shadow.addLine(to: .init(x: 100, y: 44))
        shadow.addLine(to: .init(x: 100, y: 100))
        shadow.closeSubpath()
        context.fill(shadow, with: .color(ink))
      case .sun:
        context.fill(Path(ellipseIn: .init(x: 13, y: 12, width: 74, height: 74)), with: .color(lava))
        for index in 0...7 {
          context.fill(Path(CGRect(x: 0, y: 54 + CGFloat(index) * 6, width: 100, height: 2 + CGFloat(index) * 0.57)),
            with: .color(ink))
        }
      case .wave:
        context.fill(Path(paper), with: .color(Color(red: 0.04, green: 0.50, blue: 0.39)))
        for index in 0...8 {
          let y = CGFloat(index) * 9 + 21
          var curve = Path()
          curve.move(to: .init(x: -5, y: y))
          curve.addCurve(to: .init(x: 110, y: y - 11), control1: .init(x: 58, y: y + 36),
            control2: .init(x: 52, y: y - 49))
          context.stroke(curve, with: .color(ivory), lineWidth: 3)
        }
      }
    }
    .frame(width: side, height: side)
    .clipShape(RoundedRectangle(cornerRadius: min(side * 0.16, 7)))
  }
}

extension LibrarySearchPractice.Example {
  // Explain the example with the exact same fields as a real media card.
  func matchingField(for term: String) -> String? {
    ShelfSearchEvidence(item, kind: .images, query: ShelfGalleryQuery(term),
      tags: tags, description: description)?.field.rawValue
  }
}

/// An illustration of what a name, tag or description contributes to search.
/// Nothing in this view can start the installer or edit the user's metadata.
public struct LibraryAnnotationExample: View {
  @State private var selected: LibraryPracticeImage = .stairs
  @State private var annotated = true
  @State private var hovering: LibraryPracticeImage?

  public init() {}

  public var body: some View {
    let entry = selected.example(annotated: annotated)
    let field = entry.matchingField(for: selected.searchTerm)
    VStack(alignment: .leading, spacing: 11) {
      HStack {
        Text("标注示例").font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
        Spacer(minLength: 5)
        Picker("对比标注", selection: $annotated) {
          Text("标注前").tag(false)
          Text("标注后").tag(true)
        }
        .labelsHidden().pickerStyle(.segmented).frame(width: 142)
      }
      HStack(spacing: 12) {
        ForEach(LibraryPracticeImage.allCases, id: \.self) { image in
          choice(image)
        }
      }
      .frame(maxWidth: .infinity)
      VStack(alignment: .leading, spacing: 7) {
        Text(entry.item.title)
          .font(.system(size: 14, weight: .semibold))
        HStack(spacing: 6) {
          if entry.tags.isEmpty {
            Text("无标签").foregroundStyle(LibraryStyle.muted)
          } else {
            ForEach(entry.tags, id: \.self) { tag in
              Text(tag).foregroundStyle(LibraryStyle.accent)
                .padding(.horizontal, 7).frame(height: 21)
                .background(LibraryStyle.selection, in: RoundedRectangle(cornerRadius: 5))
            }
          }
        }
        .frame(height: 21)
        Text(annotated ? entry.description : "无描述")
          .foregroundStyle(annotated ? LibraryStyle.text : LibraryStyle.muted)
          .lineSpacing(3).lineLimit(2, reservesSpace: true)
          .fixedSize(horizontal: false, vertical: true)
      }
      .accessibilityElement(children: .combine)
      HStack(spacing: 5) {
        Label("搜「\(selected.searchTerm)」", systemImage: "magnifyingglass")
        Spacer(minLength: 0)
        if let field {
          Label("在\(field)中找到", systemImage: "checkmark.circle.fill")
            .foregroundStyle(LibraryStyle.accent)
        } else {
          Text("找不到这张图").foregroundStyle(LibraryStyle.muted)
        }
      }
      .fontWeight(.medium)
      .padding(.horizontal, 10).frame(height: 31)
      .background(LibraryStyle.well, in: RoundedRectangle(cornerRadius: 7))
      .accessibilityElement(children: .combine)
      Text("图文已预设，无需下载或运行 Qwen。")
        .font(.system(size: 11)).foregroundStyle(LibraryStyle.muted)
    }
    .font(.system(size: 12)).foregroundStyle(LibraryStyle.text)
    .fixedSize(horizontal: false, vertical: true)
  }

  private func choice(_ image: LibraryPracticeImage) -> some View {
    let chosen = selected == image
    return Button { selected = image } label: {
      image.artwork(side: 62)
        .padding(4)
        .overlay {
          RoundedRectangle(cornerRadius: 10).strokeBorder(chosen ? LibraryStyle.accent :
            .white.opacity(hovering == image ? 0.4 : 0), lineWidth: 2)
        }
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { inside in
      if inside { hovering = image }
      else if hovering == image { hovering = nil }
    }
    .accessibilityLabel(image.rawValue)
    .accessibilityAddTraits(chosen ? .isSelected : [])
    .help("查看\(image.rawValue)的标注示例")
  }
}
