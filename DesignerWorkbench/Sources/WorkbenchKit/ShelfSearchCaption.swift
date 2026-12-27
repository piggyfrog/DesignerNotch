import IslandCore
import SwiftUI

/// A short explanation of a visible search result. Resolve it only for the
/// current card, not for every item the search visits.
struct ShelfSearchEvidence: Equatable {
  enum Field: String {
    case title = "名称", tag = "标签", description = "描述", original = "原名", source = "来源链接"
  }
  let field: Field
  let excerpt: String
  var summary: String { excerpt.isEmpty ? "匹配" + field.rawValue : field.rawValue + "  " + excerpt }

  init?(_ item: ShelfItem, kind: ShelfGalleryCategory, query: ShelfGalleryQuery,
    tags: [String], description: String?) {
    guard kind.supportsTags, !query.text.isEmpty,
      let subject = kind.subjectMatch(item, kind: kind, query: query, tags: tags, imageDescription: description),
      query.exclusions.isEmpty || !query.excludes(item, tags: tags, description: description)
    else { return nil }

    let original = kind == .videos ? item.originalVideoTitle : item.originalImageTitle
    func tagNames(_ terms: [String]) -> String {
      var used = Set<String>()
      var names: [String] = []
      for term in terms {
        guard let tag = tags.first(where: { $0.localizedStandardContains(term) }),
          used.insert(tag).inserted else { continue }
        names.append(tag.prefix(25).count <= 24 ? tag : Self.context(tag, around: term))
        if names.count == 3 { break }
      }
      return names.joined(separator: " · ")
    }
    switch subject {
    case .unfiltered, .text: return nil
    case .title:
      field = .title
      excerpt = Self.context(item.title, around: query.text)
    case .tag, .multipleTags:
      field = .tag
      excerpt = tagNames(subject == .tag ? [query.text] : query.tagTerms)
    case .original:
      field = .original
      excerpt = Self.context(original, around: query.text)
    case .description:
      field = .description
      excerpt = Self.context(description, around: query.text)
    case .source:
      // Never display a credential, signed parameter or path from a source URL.
      field = .source
      excerpt = ""
    case .terms:
      // The name remains visible on line one. Spend the second line on a word
      // not explained there, preferring an existing, concise tag.
      let remaining = query.searchTerms.filter { !item.title.localizedStandardContains($0) }
      let labels = tagNames(remaining)
      if !labels.isEmpty {
        field = .tag
        excerpt = labels
      } else if let term = remaining.first(where: { description?.localizedStandardContains($0) == true }) {
        field = .description
        excerpt = Self.context(description, around: term)
      } else if let term = remaining.first(where: { original?.localizedStandardContains($0) == true }) {
        field = .original
        excerpt = Self.context(original, around: term)
      } else {
        field = .title
        excerpt = ""
      }
    }
  }

  private static func context(_ value: String?, around word: String) -> String {
    guard let value, let range = value.localizedStandardRange(of: word), !range.isEmpty else { return "" }
    // Index in graphemes so an excerpt can't split an emoji or a combining mark.
    let left = value.prefix(13).count <= 12 ? value.startIndex :
      value.index(range.lowerBound, offsetBy: -2, limitedBy: value.startIndex) ?? value.startIndex
    let right = value.index(left, offsetBy: 42, limitedBy: value.endIndex) ?? value.endIndex
    let text = value[left..<right].split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return (left == value.startIndex ? "" : "…") + text + (right == value.endIndex ? "" : "…")
  }
}

/// A filename may match only in the part a one-line middle ellipsis hides.
/// Keep the original spelling and use character boundaries for nearby text.
struct ShelfTitleMatch {
  private let title: String
  private let range: Range<String.Index>

  init?(_ title: String, query: ShelfGalleryQuery) {
    guard !query.text.isEmpty, !title.isEmpty, title.utf8.count <= 65_536 else { return nil }
    func find(_ term: String) -> Range<String.Index>? {
      title.range(of: term, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
        locale: .current)
    }
    // A tokenizer can split words such as 雾蓝. Prefer a complete word typed
    // between spaces before falling back to individual search tokens.
    let phrases = query.tagTerms.lazy.filter { phrase in
      query.searchTerms.contains(where: phrase.localizedStandardContains)
    }
    guard let match = find(query.text) ?? phrases.compactMap(find).first
      ?? query.searchTerms.lazy.compactMap(find).first, !match.isEmpty else { return nil }
    self.title = title
    range = match
  }

  func excerpt(context: Int) -> String {
    let count = max(context, 0)
    let start = title.index(range.lowerBound, offsetBy: -count, limitedBy: title.startIndex) ?? title.startIndex
    let end = title.index(range.upperBound, offsetBy: count, limitedBy: title.endIndex) ?? title.endIndex
    let text = title[start..<end].split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return (start == title.startIndex ? "" : "…") + text + (end == title.endIndex ? "" : "…")
  }
}

private struct ShelfSearchTitle: View {
  let title: String
  let query: ShelfGalleryQuery

  var body: some View {
    if let match = ShelfTitleMatch(title, query: query) {
      ViewThatFits(in: .horizontal) {
        if !title.contains(where: \.isNewline) {
          query.label(title).fixedSize(horizontal: true, vertical: false)
        }
        query.label(match.excerpt(context: 5)).fixedSize(horizontal: true, vertical: false).help(title)
        query.label(match.excerpt(context: 3)).fixedSize(horizontal: true, vertical: false).help(title)
        query.label(match.excerpt(context: 1)).fixedSize(horizontal: true, vertical: false).help(title)
        query.label(match.excerpt(context: 0)).truncationMode(.tail).help(title)
      }
      .lineLimit(1)
      .accessibilityLabel(title)
    } else {
      WorkbenchFittingText(title)
    }
  }
}

struct ShelfSearchCaption {
  let query: ShelfGalleryQuery
  let kind: ShelfGalleryCategory
  let showsDetail: Bool
  let height: CGFloat

  init(query: ShelfGalleryQuery, kind: ShelfGalleryCategory, title: String,
    textWidth: CGFloat, mediaHeight: CGFloat, baseline: CGFloat, available: Bool) {
    self.query = query
    self.kind = kind
    // Keep the original video inset. The play mark and duration must stay
    // in the same place while searching or moving the pointer over the card.
    showsDetail = available && kind.supportsTags && !query.text.isEmpty && textWidth >= 90
      && mediaHeight >= (kind == .videos ? 88 : 102) && !title.localizedStandardContains(query.text)
    height = showsDetail && kind == .images ? 46 : baseline
  }

  @MainActor @ViewBuilder func label(
    _ item: ShelfItem, revealed: Bool, tags: @autoclosure () -> [String], description: @autoclosure () -> String?
  ) -> some View {
    if query.text.isEmpty || !kind.supportsTags {
      WorkbenchFittingText(item.title)
    } else if revealed {
      let match = ShelfSearchEvidence(item, kind: kind, query: query, tags: tags(), description: description())
      let title = ShelfSearchTitle(title: item.title, query: query)
      if let match, match.field != .title {
        VStack(alignment: .leading, spacing: kind == .videos ? 1 : 3) {
          title
          if showsDetail {
            HStack(spacing: 4) {
              if match.excerpt.isEmpty {
                Text(match.summary)
              } else {
                Text(match.field.rawValue).fixedSize().foregroundStyle(LibraryStyle.accent)
                query.label(match.excerpt).lineLimit(1)
              }
            }
            .font(.system(size: kind == .videos ? 10 : 11)).foregroundStyle(Color(white: 0.9))
          }
        }
        .help(item.title + "\n" + match.summary)
      } else {
        title
      }
    }
  }
}
