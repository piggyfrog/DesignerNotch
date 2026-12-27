import Foundation
import IslandCore

struct InspirationFolderMatcher {
  struct Candidate: Identifiable, Sendable {
    enum Field: String, CaseIterable, Sendable {
      case tag = "标签"
      case title = "名称"
      case description = "描述"
    }

    struct Match: Sendable {
      let term: String
      let field: Field
    }

    let item: ShelfItem
    let matches: [Match]
    fileprivate let relevance: Int
    var id: UUID { item.id }
    var terms: [String] { matches.map(\.term) }

    var summary: String {
      Field.allCases.compactMap { field in
        let terms = matches.filter { $0.field == field }.map(\.term)
        return terms.isEmpty ? nil : "\(field.rawValue) · " + terms.joined(separator: "、")
      }.joined(separator: "　")
    }
  }

  private static let instructionWords: Set<String> = [
    "适合", "适用于", "作为", "用于", "主题", "关于", "包含", "相关", "一些", "希望",
    "类型", "风格", "主要", "符合", "优先", "例如", "以及", "或者",
  ]

  let terms: [String]
  private let query: ShelfGalleryQuery

  init(description: String) {
    let query = ShelfGalleryQuery(description)
    self.query = query
    let keywords = query.searchTerms
      .filter { $0.count > 1 && !Self.instructionWords.contains($0) }
    let fallback = query.text
    terms = keywords.isEmpty && !fallback.isEmpty ? [fallback] : keywords.sorted()
  }

  func candidates(for images: [ShelfItem], tags: [UUID: [String]], descriptions: [UUID: String]) -> [Candidate] {
    guard !terms.isEmpty else { return [] }
    let required = min(terms.count, max(2, (terms.count + 1) / 2))
    var results: [Candidate] = []
    for item in images {
      guard !Task.isCancelled else { return [] }
      let labels = tags[item.id] ?? []
      let description = descriptions[item.id] ?? ""
      if !query.exclusions.isEmpty && query.excludes(item, tags: labels, description: description) { continue }
      var matched: [Candidate.Match] = []
      var relevance = 0
      for term in terms {
        let field: Candidate.Field
        if labels.contains(where: { $0.localizedStandardContains(term) }) {
          relevance += 3
          field = .tag
        } else if item.title.localizedStandardContains(term) {
          relevance += 2
          field = .title
        } else if description.localizedStandardContains(term) {
          relevance += 1
          field = .description
        } else { continue }
        matched.append(.init(term: term, field: field))
      }
      if matched.count >= required {
        results.append(Candidate(item: item, matches: matched, relevance: relevance))
      }
    }
    results.sort { left, right in
      if left.matches.count != right.matches.count { return left.matches.count > right.matches.count }
      if left.relevance != right.relevance { return left.relevance > right.relevance }
      if left.item.created != right.item.created { return left.item.created > right.item.created }
      return left.id.uuidString < right.id.uuidString
    }
    return results
  }
}
