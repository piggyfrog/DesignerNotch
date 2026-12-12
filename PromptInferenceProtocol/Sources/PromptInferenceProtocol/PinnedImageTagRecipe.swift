import Foundation

/// Interprets keywords stored by earlier versions.
public enum PinnedImageTagRecipe {
  private struct Term: Sendable {
    let chinese: String
    let english: String
    let aliases: [String]

    init(_ chinese: String, _ english: String, _ aliases: String...) {
      self.chinese = chinese
      self.english = english
      self.aliases = aliases
    }

    func matches(_ token: String) -> Bool {
      token == chinese.lowercased() || token == english || aliases.contains(token)
    }
  }

  private static let categories: [Term] = [
    .init("插画", "illustration", "插图", "illustrations"),
    .init("摄影", "photography", "照片", "photo", "photograph"),
    .init("平面设计", "graphic design", "graphics"),
    .init("3D渲染", "3d render", "3d渲染", "3d rendering", "三维渲染"),
    .init("拼贴", "collage", "拼贴画"),
    .init("海报", "poster"),
    .init("界面设计", "interface design", "ui design"),
    .init("文档", "document"),
  ]
  private static let styles: [Term] = [
    .init("酸性", "acid design", "酸性设计", "acid graphic"),
    .init("平面几何", "flat geometric", "平面几何风格", "flat geometry", "flat geometric design"),
    .init("极简", "minimalism", "极简主义", "minimal", "minimalist"),
    .init("复古", "retro", "vintage"),
    .init("超现实", "surrealism", "surreal", "超现实主义"),
    .init("像素", "pixel art", "像素艺术"),
    .init("线描", "line art", "线稿", "line drawing"),
    .init("水墨", "ink wash"),
    .init("水彩", "watercolor", "watercolour"),
    .init("手绘", "hand drawn", "hand-drawn"),
    .init("黑白", "black and white", "monochrome"),
    .init("高对比", "high contrast", "高反差", "high-contrast"),
    .init("低多边形", "low poly", "low-poly"),
    .init("写实", "realism", "realistic"),
    .init("抽象", "abstract", "abstraction"),
    .init("波普", "pop art", "波普艺术"),
    .init("故障艺术", "glitch art"),
    .init("颗粒", "grainy", "grain"),
    .init("赛博朋克", "cyberpunk"),
  ]

  /// Parses a whole response as standalone vocabulary terms, with no salvage of prose.
  public static func tags(from raw: String) -> [String]? {
    guard raw.utf8.count <= 512 else { return nil }
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if let prefix = ["标签：", "标签:", "tags:"].first(where: { text.lowercased().hasPrefix($0) }) {
      text = String(text.dropFirst(prefix.count))
    }
    let separators = CharacterSet(charactersIn: ",，、;；\n\r|｜·")
    let boundaries = CharacterSet(charactersIn: "[]【】「」\"“”'‘’#•-.。")
      .union(.whitespacesAndNewlines)
    let pieces = text.components(separatedBy: separators)
      .map { $0.trimmingCharacters(in: boundaries).lowercased() }
      .filter { !$0.isEmpty }
    guard (1...4).contains(pieces.count) else { return nil }

    var category: String?
    var appearance: [String] = []
    for token in pieces {
      if let label = categories.first(where: { $0.matches(token) })?.chinese {
        guard category == nil || category == label else { return nil }
        category = label
      } else if let label = styles.first(where: { $0.matches(token) })?.chinese {
        if !appearance.contains(label) { appearance.append(label) }
      } else {
        return nil
      }
    }
    guard appearance.count <= 2 else { return nil }
    return (category.map { [$0] } ?? []) + appearance
  }

  public static func normalize(_ raw: String) -> String? {
    tags(from: raw)?.joined(separator: " · ")
  }
}
