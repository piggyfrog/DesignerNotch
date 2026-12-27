import Foundation
import IslandCore

/// The immutable inputs to a review. A change in checkmarks, hover or preview
/// never invalidates the analysis, but a tag edit or a move to another folder does.
struct FolderReviewRequest: Equatable, Sendable {
  let folder: InspirationFolder
  let items: [ShelfItem]
  let assignments: [UUID: UUID]
  let tags: [UUID: [String]]
  let descriptions: [UUID: String]
  let revision: UInt64
  let canDescribe: Bool

  @MainActor func resolve(in model: WorkbenchModel) async -> FolderReviewResults? {
    guard !Task.isCancelled else { return nil }
    let work = Task.detached(priority: .userInitiated) {
      let images = items.filter {
        assignments[$0.id] != folder.id && ShelfGalleryCategory.kind(of: $0) == .images
      }
      let matcher = InspirationFolderMatcher(description: folder.description)
      let candidates = matcher.candidates(for: images, tags: tags, descriptions: descriptions)
      let missing = canDescribe ? images.filter { $0.onlineImage == nil && descriptions[$0.id] == nil } : []
      return (matcher.terms, candidates, missing)
    }
    let (terms, candidates, missing) = await withTaskCancellationHandler {
      await work.value
    } onCancel: { work.cancel() }
    guard !Task.isCancelled else { return nil }

    // Resolve just the files the user could act on. ShelfStore is main-actor
    // owned. Check it in short batches and never pass it to a detached task.
    var checked = Set<UUID>()
    var readable = Set<UUID>()
    let relevant = candidates.lazy.map(\.item)
    for batch in [Array(relevant), missing] {
      for (index, item) in batch.enumerated() {
        if index.isMultiple(of: 24) {
          if index > 0 { await Task.yield() }
          guard !Task.isCancelled else { return nil }
        }
        guard checked.insert(item.id).inserted else { continue }
        if item.onlineImage != nil || model.canPin(item) { readable.insert(item.id) }
      }
    }
    guard !Task.isCancelled else { return nil }
    return FolderReviewResults(request: self, terms: terms, candidates: candidates.filter { readable.contains($0.id) },
      missing: missing.compactMap { readable.contains($0.id) ? $0.id : nil })
  }
}

struct FolderReviewResults {
  let request: FolderReviewRequest
  let terms: [String]
  let candidates: [InspirationFolderMatcher.Candidate]
  let missing: [UUID]
  let ids: Set<UUID>
  let unfiled: Set<UUID>

  init(request: FolderReviewRequest, terms: [String], candidates: [InspirationFolderMatcher.Candidate],
    missing: [UUID]) {
    self.request = request
    self.terms = terms
    self.candidates = candidates
    self.missing = missing
    ids = Set(candidates.map(\.id))
    unfiled = ids.filter { request.assignments[$0] == nil }
  }

  /// If the user has chosen by hand, refreshing metadata must not add new
  /// items to their selection or move an item whose original folder changed.
  func selection(retaining selected: Set<UUID>?, from previous: Self?) -> Set<UUID> {
    guard let selected, let previous, previous.request.folder.id == request.folder.id else { return unfiled }
    return selected.filter { id in
      ids.contains(id) && previous.request.assignments[id] == request.assignments[id]
    }
  }

  func evidence(for candidate: InspirationFolderMatcher.Candidate) -> String {
    var details = [candidate.summary]
    if candidate.matches.contains(where: { $0.field == .description }),
      let description = request.descriptions[candidate.id] {
      details.append(description)
    }
    let unmatched = terms.filter { !candidate.terms.contains($0) }
    if !unmatched.isEmpty { details.append("未匹配 · " + unmatched.joined(separator: "、")) }
    return details.joined(separator: "\n")
  }
}
