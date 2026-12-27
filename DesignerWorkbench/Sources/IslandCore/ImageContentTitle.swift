import Foundation
import UniformTypeIdentifiers

public enum ImageContentTitle {
  private static let delimiters = CharacterSet.controlCharacters.union(.newlines)
    .union(CharacterSet(charactersIn: "/\\:<>*\"?|"))
  private static let genericTitles: Set<String> = [
    "image", "webimage", "untitled", "screenshot", "photo", "clipboard",
    "图片", "照片", "未命名", "无", "截图", "剪贴板图片", "拖入图片", "网页图片",
  ]
  static let imageExtensions: Set<String> = [
    "png", "jpg", "jpeg", "heic", "heif", "webp", "gif", "tif", "tiff", "bmp", "avif", "svg",
  ]
  private static let genericVideoTitles: Set<String> = ["视频", "短片", "影片", "video", "movie", "clip"]
  private static let videoExtensions: Set<String> = [
    "mp4", "mov", "m4v", "avi", "webm", "mkv", "mpeg", "mpg", "m2ts", "ts", "flv", "wmv", "3gp", "3g2",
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
    clean(raw, removingExtension: imageExtensions.contains)
  }

  public static func cleanVideo(_ raw: String) -> String? {
    guard let name = clean(raw, removingExtension: { imageExtensions.contains($0) || isVideoExtension($0) }),
      !genericVideoTitles.contains(name.lowercased()), !isVideoExtension(name.lowercased())
    else { return nil }
    return name
  }

  static func isVideoExtension(_ suffix: String) -> Bool {
    videoExtensions.contains(suffix) || UTType(filenameExtension: suffix)?.conforms(to: .movie) == true
  }

  private static func clean(_ raw: String, removingExtension: (String) -> Bool) -> String? {
    let line = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    let words = line.components(separatedBy: delimiters).joined(separator: " ").split(whereSeparator: \.isWhitespace)
    let edge = CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".。…，、；-–—「」『』《》“”`"))
    var name = String(words.joined(separator: " ").prefix(36)).trimmingCharacters(in: edge)
    while removingExtension((name as NSString).pathExtension.lowercased()) {
      name = (name as NSString).deletingPathExtension.trimmingCharacters(in: edge)
    }
    return needsReplacement(name) ? nil : name
  }

  public static func fallback(description: String?, tags: [String]?) -> String? {
    fallback(description: description, tags: tags, cleanTitle: clean)
  }

  public static func videoFallback(description: String?, tags: [String]?) -> String? {
    fallback(description: description, tags: tags, cleanTitle: cleanVideo)
  }

  private static func fallback(
    description: String?, tags: [String]?, cleanTitle: (String) -> String?
  ) -> String? {
    let candidate = subject(in: description ?? "")
    if let candidate, candidate.count <= 36, let title = cleanTitle(candidate) { return title }
    let labels = (tags ?? []).compactMap(cleanTitle).prefix(3).joined(separator: " · ")
    return cleanTitle(labels) ?? candidate.flatMap(cleanTitle)
  }

  /// A missing name may be recovered from the first sentence. A leading
  /// scene setting on its own ("灰色背景里，…") doesn't identify the subject.
  private static func subject(in description: String) -> String? {
    let line = description.trimmingCharacters(in: .whitespacesAndNewlines)
    let end = line.indices.first { index in
      let c = line[index]
      if c.isNewline || "。！？!?".contains(c) { return true }
      guard c == "." else { return false }
      let next = line.index(after: index)
      return index == line.startIndex || next == line.endIndex
        || !line[line.index(before: index)].isNumber || !line[next].isNumber
    } ?? line.endIndex
    let prefixes = ["这张照片展示了", "这张图片展示了", "这幅图展示了", "视频展示了",
      "画面中可以看到", "画面中有", "画面中是", "图中有", "图中是", "视频中有", "视频中是"]
    let settings = ["画面", "镜头", "图片", "视频", "照片", "图", "背景"]
    for part in line[..<end].split(whereSeparator: { "，；".contains($0) }) {
      var phrase = part.trimmingCharacters(in: .whitespaces)
      if let prefix = prefixes.first(where: phrase.hasPrefix) {
        phrase = String(phrase.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
      }
      guard !phrase.isEmpty else { continue }
      if let last = phrase.last, "中里上下前后".contains(last) {
        let stem = phrase.dropLast()
        if stem.hasPrefix("在") || settings.contains(where: stem.hasSuffix) { continue }
      }
      return phrase.replacingOccurrences(of: "：", with: " ")
    }
    return nil
  }
}
