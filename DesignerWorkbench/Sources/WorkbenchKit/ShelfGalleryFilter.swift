import Foundation
import UniformTypeIdentifiers
import IslandCore
import NaturalLanguage

struct ShelfGalleryQuery {
  let text: String
  let tagTerms: [String]
  let searchTerms: [String]
  let medium: ShelfGalleryCategory?
  let isRequest: Bool
  let exclusions: [String]

  var isEmpty: Bool { text.isEmpty && exclusions.isEmpty }
  var needsSubject: Bool { text.isEmpty && !exclusions.isEmpty }

  // Parse only explicit phrases. A hyphen or a minus sign in a filename,
  // a year or a camera setting must keep its ordinary meaning.
  private static let exclusion = try? NSRegularExpression(
    pattern: #"(?:也?(?:不要(?:带有|出现|有)?|排除|不含)|(?<!\S)without\s+(?:(?:any|an|a|the)\s+)?)\s*"#
      + #"([\p{L}\p{N}]+?(?:(?:\s*、\s*|\s+(?:和|与|或|或者|以及|跟|and|or)\s+)[\p{L}\p{N}]+?)*)"#
      + #"(?:的(?![^\s，,。；;！!？?]*\.[\p{L}\p{N}])|(?=也(?:不要|排除|不含)|[\s，,。；;！!？?]|$))"#,
    options: .caseInsensitive)

  // In “排除高饱和度和人像”, just the second 和 is a conjunction.
  // Cut at whole conjunction tokens, preserving the original compound names.
  private static func exclusionTerms(_ part: Substring) -> [String] {
    let value = part.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty else { return [] }
    let tokenizer = NLTokenizer(unit: .word)
    tokenizer.string = value
    var terms: [String] = []
    var start = value.startIndex
    for range in tokenizer.tokens(for: start..<value.endIndex) {
      guard range.lowerBound > start, range.upperBound < value.endIndex,
        ["和", "与", "或", "或者", "以及", "跟", "and", "or"].contains(value[range].lowercased())
      else { continue }
      let term = value[start..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
      guard !term.isEmpty else { continue }
      terms.append(term)
      start = range.upperBound
    }
    terms.append(value[start...].trimmingCharacters(in: .whitespacesAndNewlines))
    return terms
  }

  private static func split(_ raw: String) -> (String, [String]) {
    guard !raw.isEmpty, raw.count <= 200, !raw.contains("://"), let exclusion else { return (raw, []) }
    let matches = exclusion.matches(in: raw, range: NSRange(raw.startIndex..., in: raw))
    guard !matches.isEmpty else { return (raw, []) }
    let positive = NSMutableString(string: raw)
    var excluded: [String] = []
    for match in matches.reversed() {
      guard let range = Range(match.range(at: 1), in: raw) else { continue }
      let terms = raw[range].split(separator: "、").flatMap(exclusionTerms)
      guard !terms.isEmpty else { continue }
      excluded.insert(contentsOf: terms, at: 0)
      positive.replaceCharacters(in: match.range, with: " ")
    }
    let trim = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,。；;！!？?"))
    return (positive.trimmingCharacters(in: trim), excluded)
  }

  func excludes(_ item: ShelfItem, tags: [String], description: String?) -> Bool {
    exclusions.contains { term in
      item.title.localizedStandardContains(term) || description?.localizedStandardContains(term) == true
        || tags.contains { $0.localizedStandardContains(term) }
    }
  }

  func matchingOriginalName(_ item: ShelfItem, tags: [String], description: String?) -> String? {
    guard !text.isEmpty, let original = item.originalImageTitle ?? item.originalVideoTitle,
      original != item.title else { return nil }
    func needed(_ term: String) -> Bool {
      original.localizedStandardContains(term) && !item.title.localizedStandardContains(term)
        && description?.localizedStandardContains(term) != true
        && !tags.contains { $0.localizedStandardContains(term) }
    }
    return needed(text) || searchTerms.contains(where: needed) ? original : nil
  }

  private static let imageWords: Set<String> = [
    "照片", "图片", "图像", "相片", "参考图", "photo", "photos", "image", "images", "picture", "pictures",
  ]
  private static let videoWords: Set<String> = ["视频", "短片", "video", "videos", "clip", "clips"]

  private static let commonWords: Set<String> = [
    "找", "寻找", "帮", "我", "想", "要", "请", "搜索", "一", "张", "幅", "个", "的", "和", "与", "有",
    "带", "带有", "上", "里", "中", "用", "图片", "图像", "图", "素材", "画面", "参考",
    "find", "show", "me", "a", "an", "the", "of", "with", "on", "in", "and", "image", "picture", "please",
  ]

  init(_ input: String) {
    let (text, exclusions) = Self.split(input.trimmingCharacters(in: .whitespacesAndNewlines))
    self.exclusions = exclusions
    self.text = text
    guard !text.isEmpty, text.count <= 200 else {
      tagTerms = []
      searchTerms = []
      medium = nil
      isRequest = false
      return
    }
    tagTerms = text.split { $0.isWhitespace || $0 == "·" }.map(String.init)
    let tokenizer = NLTokenizer(unit: .word)
    tokenizer.string = text
    let tokens = tokenizer.tokens(for: text.startIndex..<text.endIndex)
      .map { String(text[$0]).lowercased() }
      .filter { $0.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) }
    var seen = Set<String>()
    let descriptionTerms = tokens.filter { !Self.commonWords.contains($0) && seen.insert($0).inserted }
    let wantsVideo = !Self.videoWords.isDisjoint(with: tokens)
    let wantsImage = !Self.imageWords.isDisjoint(with: tokens)
    let countsImages = ["一张", "几张", "一幅", "几幅"].contains(where: text.contains)
    medium = wantsVideo ? .videos : (wantsImage || countsImages ? .images : nil)

    // A natural-language request can mention the medium and a measure
    // word. Keep literal titles, filenames and tags searchable as entered.
    var filler: Set<String> = ["一下", "一些", "几张", "一张", "几幅", "一幅", "一本", "一段", "几段"]
    if text.contains("一本") { filler.insert("本") }
    if text.contains("一段") || text.contains("几段") { filler.insert("段") }
    if text.contains("几张") || text.contains("几幅") || text.contains("几段") { filler.insert("几") }
    if text.contains("想看") || text.contains("看看") { filler.formUnion(["看", "想看", "看看"]) }
    searchTerms = descriptionTerms.filter {
      !filler.contains($0) && !Self.imageWords.contains($0) && !Self.videoWords.contains($0)
    }
    isRequest = medium != nil || tokens.contains { ["找", "寻找", "搜索", "find", "show"].contains($0) }
  }
}

enum ShelfGalleryCategory: String, CaseIterable {
  case all, images, videos, links, notes, files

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
    match(item, query: query, imageTags: imageTags, imageDescription: imageDescription,
      requiredTag: requiredTag, kind: Self.kind(of: item)) == .visible
  }

  enum Match { case visible, excluded, unrelated }

  // Only count results that undoing the exclusions would actually restore.
  // Keep this in the normal search pass even when the gallery has many items.
  func match(
    _ item: ShelfItem, query: ShelfGalleryQuery, imageTags: [String], imageDescription: String?,
    requiredTag: String?, kind: Self, includeFileExtension: Bool = false
  ) -> Match {
    guard kind.isVisible, self == .all || self == kind, !query.needsSubject || requiredTag != nil
    else { return .unrelated }
    let tags = kind.supportsTags ? imageTags : []
    if let requiredTag, !tags.contains(requiredTag) { return .unrelated }
    guard subjectMatch(item, kind: kind, query: query, tags: tags, imageDescription: imageDescription) != nil
      || (includeFileExtension && (item.filename as NSString?)?.pathExtension.caseInsensitiveCompare(query.text) == .orderedSame)
    else { return .unrelated }
    if !query.exclusions.isEmpty && query.excludes(item, tags: tags,
      description: kind.supportsTags ? imageDescription : item.text) { return .excluded }
    return .visible
  }

  // Keep the ordinary gallery pass allocation-free for the match reason.
  // Only a revealed caption needs the matching tag or a text excerpt.
  enum Subject {
    case unfiltered, title, text, tag, original, description, source, multipleTags, terms
  }

  func subjectMatch(
    _ item: ShelfItem, kind: Self, query: ShelfGalleryQuery, tags: [String], imageDescription: String?
  ) -> Subject? {
    if query.text.isEmpty { return .unfiltered }
    if item.title.localizedStandardContains(query.text) { return .title }
    if item.text?.localizedStandardContains(query.text) == true { return .text }
    guard kind.supportsTags else { return nil }
    let originalTitle = kind == .videos ? item.originalVideoTitle : item.originalImageTitle
    if tags.contains(where: { $0.localizedStandardContains(query.text) }) { return .tag }
    if originalTitle?.localizedStandardContains(query.text) == true { return .original }
    if imageDescription?.localizedStandardContains(query.text) == true { return .description }
    if item.sourceURL?.absoluteString.localizedStandardContains(query.text) == true
      || item.originalImageURL?.absoluteString.localizedStandardContains(query.text) == true
    { return .source }

    func hasTag(_ term: String) -> Bool { tags.contains { $0.localizedStandardContains(term) } }
    if query.tagTerms.count > 1 && query.tagTerms.allSatisfy(hasTag) { return .multipleTags }
    guard query.medium == nil || query.medium == kind, !query.searchTerms.isEmpty,
      query.isRequest || imageDescription != nil else { return nil }
    if query.searchTerms.count == 1 && query.searchTerms[0] == query.text { return nil }
    let matches = query.searchTerms.allSatisfy { term in
      imageDescription?.localizedStandardContains(term) == true
        || item.title.localizedStandardContains(term) || hasTag(term)
        || originalTitle?.localizedStandardContains(term) == true
    }
    return matches ? .terms : nil
  }
}
