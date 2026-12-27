import IslandCore
import SwiftUI

/// Each badge predicts the size of the grid after *replacing* its tag.
struct LibraryTagIndex: Sendable {
  struct Choice: Equatable, Sendable {
    let tag: String
    var count: Int
  }

  let choices: [Choice]

  init(_ input: LibraryGalleryListing.Input) throws {
    guard case .window(let section, _, let selected) = input.presentation,
      section.supportsTagFiltering else { choices = []; return }
    let query = ShelfGalleryQuery(input.search)
    var positions = [String: Int]()
    var rows = [Choice]()
    var checkedCount = 0
    for item in input.items {
      try Task.checkCancellation()
      guard let tags = input.tags[item.id], !tags.isEmpty else { continue }
      let kind = ShelfGalleryCategory.kind(of: item)
      guard kind.supportsTags,
        section.contains(kind, folder: input.assignments[item.id], pinned: input.pinnedIDs.contains(item.id),
          online: item.onlineImage != nil) else { continue }
      // For "不要人像" each possible choice supplies the missing subject.
      if !query.isEmpty, ShelfGalleryCategory.all.match(item, query: query, imageTags: tags,
        imageDescription: input.descriptions[item.id], requiredTag: query.needsSubject ? tags.first : nil,
        kind: kind) != .visible { continue }
      var seen = Set<String>()
      for tag in tags where !tag.isEmpty && seen.insert(tag).inserted {
        if tag == selected { checkedCount += 1 }
        else if let index = positions[tag] { rows[index].count += 1 }
        else {
          positions[tag] = rows.count
          rows.append(Choice(tag: tag, count: 1))
        }
      }
    }
    // A stable sort keeps the original order of equally common labels, including
    // the order chosen by the user on each item. No collation of rare tags.
    try Task.checkCancellation()
    rows.sort { $0.count > $1.count }
    if let selected { rows.insert(Choice(tag: selected, count: checkedCount), at: 0) }
    choices = rows
  }

  func matching(_ term: String) throws -> [Choice] {
    guard !term.isEmpty else { return choices }
    var exact = [Choice](), matches = [Choice]()
    for row in choices {
      try Task.checkCancellation()
      if row.tag == term { exact.append(row) }
      else if row.tag.localizedStandardContains(term) { matches.append(row) }
    }
    return exact + matches
  }
}

/// The guide and the library share the picker. Take a snapshot only when opened.
@MainActor struct LibraryTagFilterButton: View {
  let activeTag: String?
  let input: () -> LibraryGalleryListing.Input
  let select: (String?) -> Void
  @State private var presented = false

  var body: some View {
    Button { presented.toggle() } label: {
      Image(systemName: "tag").font(.system(size: 14))
    }
    .buttonStyle(LibraryButtonStyle(
      emphasis: presented || activeTag != nil ? .tinted : .quiet, height: 32, padding: 0, cornerRadius: 16))
    .help("按标签筛选").accessibilityLabel("按标签筛选")
    .accessibilityValue(activeTag ?? "所有标签")
    .popover(isPresented: $presented, arrowEdge: .bottom) {
      LibraryTagBrowser(input: input(), select: select)
    }
  }
}

@MainActor struct LibraryTagBrowser: View {
  let input: LibraryGalleryListing.Input
  let select: (String?) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var query = ""
  @State private var cursor: Int?
  @State private var submitted: String?
  @State private var index: (input: LibraryGalleryListing.Input, value: LibraryTagIndex)?
  @State private var filtered: (request: Request, choices: [LibraryTagIndex.Choice])?
  @FocusState private var focused: Bool

  private struct Request: Equatable {
    let input: LibraryGalleryListing.Input
    let term: String
  }

  private var selected: String? {
    if case .window(_, _, let tag) = input.presentation { return tag }
    return nil
  }

  private var request: Request {
    .init(input: input, term: query.trimmingCharacters(in: .whitespacesAndNewlines))
  }

  private var readyRows: [LibraryTagIndex.Choice]? {
    guard index?.input == input else { return nil }
    let current = request
    if current.term.isEmpty { return index?.value.choices }
    return filtered?.request == current ? filtered?.choices : nil
  }

  var body: some View {
    let rows = readyRows
    let pending = rows == nil
    VStack(spacing: 6) {
      WorkbenchSearchField(query: $query, focused: $focused, location: .tags,
        pending: pending, onExit: { dismiss() })
        .onSubmit { submitted = query }
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
          guard focused, let choices = readyRows, !choices.isEmpty,
            press.modifiers.intersection([.command, .control, .shift, .option]).isEmpty,
            (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return .ignored }
          let step = press.key == .downArrow ? 1 : -1
          let current = cursor ?? (step == 1 ? -1 : choices.count)
          if choices.indices.contains(current + step) { cursor = current + step }
          return .handled
        }
      Group {
        if rows?.isEmpty == true {
          Text(request.term.isEmpty ? "当前范围内暂无标签" : "没有匹配的标签")
            .foregroundStyle(LibraryStyle.muted).font(.subheadline)
        } else {
          results(rows ?? filtered?.choices ?? index?.value.choices ?? []).disabled(pending)
        }
      }
      .frame(maxWidth: .infinity)
      .frame(height: CGFloat(min(9, max(3, index?.value.choices.count ?? 9))) * 30)
    }
    .padding(2).frame(width: 252)
    .background(LibraryStyle.chrome).preferredColorScheme(.dark)
    .onAppear { focused = true }
    .onChange(of: input) { _, _ in submitted = nil }
    .onChange(of: query) { _, text in if submitted != text { submitted = nil } }
    // Return can arrive before the worker has published the last keystroke.
    // Consume it once, against the rows for that exact search and folder.
    .onChange(of: submitted != nil && !pending) { _, ready in
      guard ready else { return }
      defer { submitted = nil }
      let position = cursor ?? 0
      guard submitted == query, let rows, rows.indices.contains(position) else { return }
      choose(rows[position].tag)
    }
    .task(id: input) {
      let worker = Task.detached(priority: .userInitiated) { try LibraryTagIndex(input) }
      let result = try? await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
      guard !Task.isCancelled, let result else { return }
      index = (input, result)
      cursor = nil
    }
    .task(id: index?.input == input ? request : nil) {
      let key = request
      cursor = nil
      guard let index, index.input == input, !key.term.isEmpty else { filtered = nil; return }
      let worker = Task.detached(priority: .userInitiated) { try index.value.matching(key.term) }
      let found = try? await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
      guard !Task.isCancelled, let found else { return }
      filtered = (key, found)
      cursor = found.indices.first
    }
  }

  private func choose(_ tag: String) {
    guard readyRows?.contains(where: { $0.tag == tag }) == true else { return }
    select(selected == tag ? nil : tag)
    dismiss()
  }

  private func results(_ choices: [LibraryTagIndex.Choice]) -> some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 0) {
          // All rows have the same height. Indexing by position avoids diffing
          // thousands of tag strings on every edit to the search field.
          ForEach(choices.indices, id: \.self) { position in
            let choice = choices[position]
            let tag = choice.tag
            let checked = selected == tag
            let help = checked ? "取消「\(tag)」标签筛选" : "筛选「\(tag)」"
            Button {
              choose(tag)
            } label: {
              HStack(spacing: 8) {
                Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold))
                  .foregroundStyle(LibraryStyle.accent).frame(width: 12).opacity(checked ? 1 : 0)
                WorkbenchFittingText(tag).foregroundStyle(checked ? LibraryStyle.accent : LibraryStyle.text)
                Spacer(minLength: 4)
                Text(String(choice.count)).font(.caption.monospacedDigit()).foregroundStyle(LibraryStyle.muted)
              }
              .frame(maxWidth: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(LibraryButtonStyle(emphasis: cursor == position ? .selected : .quiet, height: 30, padding: 8))
            .help(help + " · \(choice.count) 项素材")
            .accessibilityLabel(help).accessibilityValue("\(choice.count) 项素材")
            .accessibilityAddTraits(checked ? .isSelected : [])
          }
        }
      }
      .onChange(of: cursor) { _, value in
        if let target = value ?? choices.indices.first { proxy.scrollTo(target) }
      }
    }
  }
}
