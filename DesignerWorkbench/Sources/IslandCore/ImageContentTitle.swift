import Foundation

public enum ImageContentTitle {
  private static let delimiters = CharacterSet.controlCharacters.union(.newlines)
    .union(CharacterSet(charactersIn: "/\\:<>*\"?|"))
  private static let genericTitles: Set<String> = [
    "image", "webimage", "untitled", "screenshot", "photo", "clipboard",
    "图片", "照片", "未命名", "无", "截图", "剪贴板图片", "拖入图片", "网页图片",
  ]
  private static let imageExtensions: Set<String> = [
    "png", "jpg", "jpeg", "heic", "heif", "webp", "gif", "tif", "tiff", "bmp", "avif", "svg",
  ]
  private static let generatedPattern =
    #"^(?:[0-9a-f]{16,}|[a-z0-9_\-]{20,}|(?:image|img|dsc|pxl|dscn|screenshot|screen shot|截图|照片|剪贴板图片|拖入图片|网页图片)[_ -]*[0-9][0-9a-z_. -]*|designer-(?:island|web|image)-.*)$"#

  public static func needsReplacement(_ raw: String) -> Bool {
    let title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let suffix = (title as NSString).pathExtension.lowercased()
    let stem: String
    if suffix.range(of: "^[a-z0-9]{1,10}$", options: .regularExpression) != nil {
      stem = (title as NSString).deletingPathExtension.lowercased()
    } else {
      stem = title.lowercased()
    }
    return stem.isEmpty || genericTitles.contains(stem) || stem.contains("�") || stem.contains("锟斤拷")
      || UUID(uuidString: stem) != nil
      || stem.range(of: generatedPattern, options: .regularExpression) != nil
      || stem.range(of: #"(?:(?:%[0-9a-f]{2}){2,}|[ãâåæçèé][\u0080-\u00bf])"#,
        options: .regularExpression) != nil
  }

  public static func clean(_ raw: String) -> String? {
    let line = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    let words = line.components(separatedBy: delimiters).joined(separator: " ").split(whereSeparator: \.isWhitespace)
    let edge = CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".。…，、；-–—「」『』《》“”`"))
    var name = String(words.joined(separator: " ").prefix(36)).trimmingCharacters(in: edge)
    while imageExtensions.contains((name as NSString).pathExtension.lowercased()) {
      name = (name as NSString).deletingPathExtension.trimmingCharacters(in: edge)
    }
    return needsReplacement(name) ? nil : name
  }

  public static func fallback(description: String?, tags: [String]?) -> String? {
    let clause = description?.split(whereSeparator: { $0.isNewline || "。！？.!?，；".contains($0) }).first
    if let clause, clause.count <= 36, let title = clean(String(clause)) { return title }
    let labels = (tags ?? []).compactMap(clean).prefix(3).joined(separator: " · ")
    return clean(labels) ?? clause.flatMap { clean(String($0)) }
  }
}
