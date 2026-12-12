import Foundation

public enum ImageMetadataRecipe {
  public static let maxTokens = 320
  public static let instruction = """
    为设计灵感库描述这张图，供之后用自然语言找到它。只写可见事实。描述主体、构图、位置、色彩、光线、材质与风格中足以识别这张图的特征。不要猜品牌、作者或制作方式。
    按以下格式输出四行，保留原样前缀。名称是用于文件名的简短中文名词短语，约六到十六字，用主体和最醒目的特征区分图片，不写文件后缀。随后写具体的中文描述、对应的简短英文图像提示词和三到六个中文短标签。标签每个二到六字，用顿号分隔。无可靠标签则填无。不要添加编号、Markdown 或解释。
    名称：<名称>
    中文：<描述>
    English prompt: <prompt>
    标签：<标签>
    """

  public struct Result: Equatable, Sendable {
    public let title: String?
    public let description: String?
    public let tags: [String]?
  }

  public static func parse(_ text: String) -> Result {
    enum Section { case title, chinese, english, tags }
    var section: Section?
    var fields: [Section: [String]] = [:]
    let decoration = CharacterSet.whitespaces.union(.init(charactersIn: "*"))
    for line in text.split(whereSeparator: \.isNewline) {
      let parts = line.split(maxSplits: 1, omittingEmptySubsequences: false) { $0 == ":" || $0 == "：" }
      let heading = parts[0].trimmingCharacters(in: decoration).lowercased()
      let next: Section? = switch heading {
      case "名称", "图片名称", "文件名", "title": .title
      case "中文", "中文描述": .chinese
      case "english prompt", "英文提示词": .english
      case "标签", "tags", "关键词": .tags
      default: nil
      }
      if parts.count == 2, let next {
        section = next
        fields[next, default: []].append(parts[1].trimmingCharacters(in: decoration))
      } else if let section {
        fields[section, default: []].append(line.trimmingCharacters(in: .whitespaces))
      }
    }
    let paragraphs = [Section.chinese, .english].compactMap { fields[$0]?.joined(separator: " ") }
      .filter { !$0.isEmpty && $0 != "无" }
    let tagText = fields[.tags]?.joined(separator: "\n") ?? ""
    let tags = OpenImageTagRecipe.tags(from: tagText)
    return Result(title: fields[.title]?.first,
      description: paragraphs.isEmpty ? nil : paragraphs.joined(separator: "\n\n"),
      tags: tags.isEmpty && tagText != "无" ? nil : tags)
  }
}
