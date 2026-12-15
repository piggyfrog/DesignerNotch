import Foundation
import UniformTypeIdentifiers
import IslandCore
import NaturalLanguage

struct ShelfGalleryQuery {
  let text: String
  let tagTerms: [String]
  let descriptionTerms: [String]

  private static let commonWords: Set<String> = [
    "找", "寻找", "帮", "我", "想", "要", "请", "搜索", "一", "张", "幅", "个", "的", "和", "与", "有",
    "带", "带有", "上", "里", "中", "用", "图片", "图像", "图", "素材", "画面", "参考",
    "find", "show", "me", "a", "an", "the", "of", "with", "on", "in", "and", "image", "picture", "please",
  ]

  init(_ input: String) {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    self.text = text
    tagTerms = text.split { $0.isWhitespace || $0 == "·" }.map(String.init)
    guard !text.isEmpty, text.count <= 200 else {
      descriptionTerms = []
      return
    }
    let tokenizer = NLTokenizer(unit: .word)
    tokenizer.string = text
    descriptionTerms = Array(Set(tokenizer.tokens(for: text.startIndex..<text.endIndex)
      .map { String(text[$0]).lowercased() }
      .filter { term in
        !Self.commonWords.contains(term) && term.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains)
      }))
  }
}

enum ShelfGalleryCategory: String, CaseIterable {
  case all, images, videos, links, notes, files

  private static let videoQueryWords: Set<String> = ["视频", "短片", "video", "clip"]
  static var visibleCategories: [Self] { allCases.filter(\.isVisible) }
  var isVisible: Bool { self != .links }
  var supportsTags: Bool { self == .images || self == .videos }
  var canFilterTags: Bool { self == .all || supportsTags }

  func availableTags(in items: [ShelfItem], byID: [UUID: [String]]) -> [String] {
    guard canFilterTags else { return [] }
    var tags = Set<String>()
    for item in items {
      guard let values = byID[item.id], !values.isEmpty else { continue }
      let kind = Self.kind(of: item)
      guard kind.supportsTags && (self == .all || self == kind) else { continue }
      tags.formUnion(values)
    }
    return tags.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
  }

  var title: String {
    switch self {
    case .all: "全部"
    case .images: "图片"
    case .videos: "视频"
    case .links: "链接"
    case .notes: "文本"
    case .files: "文件"
    }
  }

  static func kind(of item: ShelfItem) -> Self {
    if let filename = item.filename {
      let extensionName = (filename as NSString).pathExtension.lowercased()
      if ["webloc", "inetloc", "url"].contains(extensionName) { return .links }
      if ThumbnailLoader.supportedExtensions.contains(extensionName) { return .images }
      if ["mp4", "mov", "m4v"].contains(extensionName)
        || UTType(filenameExtension: extensionName)?.conforms(to: .movie) == true { return .videos }
      return .files
    }
    return webLink(for: item) == nil ? .notes : .links
  }

  static func webLink(for item: ShelfItem) -> URL? {
    guard item.filename == nil,
      let text = item.text?.trimmingCharacters(in: .whitespacesAndNewlines),
      !text.contains(where: \.isWhitespace),
      let url = URL(string: text), !url.isFileURL, ShortcutStore.isSupported(url)
    else { return nil }
    return url
  }

  func matches(
    _ item: ShelfItem, query: String, imageTags: [String] = [], legacyDescription: String? = nil,
    requiredTag: String? = nil
  ) -> Bool {
    matches(item, query: ShelfGalleryQuery(query), imageTags: imageTags,
      imageDescription: legacyDescription, requiredTag: requiredTag)
  }

  func matches(
    _ item: ShelfItem, query: ShelfGalleryQuery, imageTags: [String], imageDescription: String?,
    requiredTag: String?
  ) -> Bool {
    let kind = Self.kind(of: item)
    guard kind.isVisible, self == .all || self == kind else { return false }
    let tags = kind.supportsTags ? imageTags : []
    if let requiredTag, !tags.contains(requiredTag) { return false }

    if query.text.isEmpty || item.title.localizedStandardContains(query.text)
      || item.text?.localizedStandardContains(query.text) == true
    {
      return true
    }
    guard kind.supportsTags else { return false }
    let originalTitle = kind == .videos ? item.originalVideoTitle : item.originalImageTitle
    if tags.contains(where: { $0.localizedStandardContains(query.text) })
      || originalTitle?.localizedStandardContains(query.text) == true
      || imageDescription?.localizedStandardContains(query.text) == true
      || item.sourceURL?.absoluteString.localizedStandardContains(query.text) == true
      || item.originalImageURL?.absoluteString.localizedStandardContains(query.text) == true
    { return true }

    func hasTag(_ term: String) -> Bool { tags.contains { $0.localizedStandardContains(term) } }
    if query.tagTerms.count > 1 && query.tagTerms.allSatisfy(hasTag) { return true }
    let descriptionTerms = kind == .videos
      ? query.descriptionTerms.filter { !Self.videoQueryWords.contains($0) } : query.descriptionTerms
    guard let imageDescription, !descriptionTerms.isEmpty else { return false }
    return descriptionTerms.allSatisfy { imageDescription.localizedStandardContains($0) || hasTag($0) }
  }
}
