import Foundation

public enum OpenImageTagRecipe {
  public static let instruction = """
    请根据这张图提炼可用于设计素材库检索的中文关键词。优先写能够确认的图片类型和清晰可见的视觉风格，再补充有辨识度的主体、形式、色彩或视觉效果。
    生成三到六个独立标签，每个标签为两到六字的名词或短词组。避免近义重复和笼统评价；没有视觉依据的风格、材质、制作方式和品牌不要猜。不足三个就少写，完全不确定时只写无。
    只输出一行标签，用顿号分隔。不加标题、编号、句子或解释。
    """

  private static let separators = CharacterSet(charactersIn: "、，,；;·\n")
  private static let vague = ["无", "未知", "不确定", "风格", "设计感", "材质质感"]
  private static let speculation = ["疑似", "可能", "看起来", "似乎", "像是", "呈现", "展示", "画面中", "图中", "矢量"]

  public static func tags(from output: String) -> [String] {
    guard output.utf8.count <= 512 else { return [] }
    var tags: [String] = []
    var seen: Set<String> = []
    var parts = output.components(separatedBy: separators)
    // Qwen sometimes emits a single line of short Chinese labels separated by spaces.
    // Do not split mixed-language phrases or arbitrary prose into single words.
    if parts.count == 1 {
      let words = output.split(whereSeparator: \.isWhitespace)
      if words.count >= 3, words.allSatisfy({ word in
        (2...6).contains(word.count) && word.unicodeScalars.allSatisfy { (0x3400...0x9FFF).contains($0.value) }
      }) {
        parts = words.map(String.init)
      }
    }
    for part in parts {
      let tag = part.trimmingCharacters(in: .whitespacesAndNewlines)
      guard (2...6).contains(tag.count), tag.unicodeScalars.allSatisfy(CharacterSet.alphanumerics.contains),
        tag.unicodeScalars.contains(where: { (0x3400...0x9FFF).contains($0.value) }),
        !vague.contains(tag), !speculation.contains(where: tag.contains)
      else { continue }
      // A repeated beginning and ending makes a keyword like “渐变蓝白渐变” unusable.
      guard tag.count < 4 || tag.prefix(2) != tag.suffix(2) else { continue }
      let identity = tag.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
      if seen.insert(identity).inserted { tags.append(tag) }
      if tags.count == 6 { break }
    }
    return tags
  }
}
