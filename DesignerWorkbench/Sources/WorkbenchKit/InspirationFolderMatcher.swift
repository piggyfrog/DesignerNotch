import Foundation
import IslandCore

struct InspirationFolderMatcher {
  struct Candidate: Identifiable {
    let item: ShelfItem
    let terms: [String]
    fileprivate let relevance: Int
    var id: UUID { item.id }
  }

  private static let instructionWords: Set<String> = [
    "适合", "适用于", "作为", "用于", "主题", "关于", "包含", "相关", "一些", "希望",
    "类型", "风格", "主要", "符合", "优先", "例如", "以及", "或者",
  ]

  let terms: [String]

  init(description: String) {
    let keywords = ShelfGalleryQuery(description).descriptionTerms
      .filter { $0.count > 1 && !Self.instructionWords.contains($0) }
    let fallback = description.trimmingCharacters(in: .whitespacesAndNewlines)
    terms = keywords.isEmpty && !fallback.isEmpty ? [fallback] : keywords.sorted()
  }

  func candidates(for images: [ShelfItem], tags: [UUID: [String]], descriptions: [UUID: String]) -> [Candidate] {
    guard !terms.isEmpty else { return [] }
    let required = min(terms.count, max(2, (terms.count + 1) / 2))
    return images.compactMap { item -> Candidate? in
      let labels = tags[item.id] ?? []
      let description = descriptions[item.id] ?? ""
      var matched: [String] = []
      var relevance = 0
      for term in terms {
        if labels.contains(where: { $0.localizedStandardContains(term) }) {
          relevance += 3
        } else if item.title.localizedStandardContains(term) {
          relevance += 2
        } else if description.localizedStandardContains(term) {
          relevance += 1
        } else { continue }
        matched.append(term)
      }
      guard matched.count >= required else { return nil }
      return Candidate(item: item, terms: matched, relevance: relevance)
    }.sorted { left, right in
      if left.terms.count != right.terms.count { return left.terms.count > right.terms.count }
      if left.relevance != right.relevance { return left.relevance > right.relevance }
      if left.item.created != right.item.created { return left.item.created > right.item.created }
      return left.id.uuidString < right.id.uuidString
    }
  }
}
