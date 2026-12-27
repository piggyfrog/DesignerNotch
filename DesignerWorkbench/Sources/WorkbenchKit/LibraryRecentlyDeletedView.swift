import IslandCore
import SwiftUI

struct DeletedAssetSearch: Equatable, Sendable {
  let text: String
  let entries: [ShelfDeletedItem]
  let tags: [UUID: [String]]
  let descriptions: [UUID: String]

  struct Results: Sendable {
    let search: DeletedAssetSearch
    let query: ShelfGalleryQuery
    let entries: [ShelfDeletedItem]
    let excludedResults: LibraryGalleryListing.ExcludedResults?
  }

  func selection(_ id: UUID?, within matches: Results?) -> ShelfDeletedItem? {
    guard let id else { return nil }
    if text.isEmpty { return entries.first { $0.id == id } }
    guard let matches, matches.search == self else { return nil }
    return matches.entries.first { $0.id == id }
  }

  func results() async throws -> Results {
    try Task.checkCancellation()
    let query = ShelfGalleryQuery(text)
    if query.isEmpty { return Results(search: self, query: query, entries: entries, excludedResults: nil) }
    var matches: [ShelfDeletedItem] = []
    var excluded = 0
    for entry in entries {
      try Task.checkCancellation()
      let item = entry.item
      let kind = ShelfGalleryCategory.kind(of: item)
      // Older web links are recoverable in this sheet, even though the
      // gallery hides them. Only search their literal title and text.
      switch ShelfGalleryCategory.all.match(item, query: query, imageTags: tags[item.id] ?? [],
        imageDescription: descriptions[item.id], requiredTag: nil, kind: kind == .links ? .notes : kind,
        includeFileExtension: true)
      {
      case .visible: matches.append(entry)
      case .excluded: excluded += 1
      case .unrelated: break
      }
    }
    return Results(search: self, query: query, entries: matches,
      excludedResults: .init(search: text, query: query, count: excluded))
  }
}

@MainActor struct LibraryRecentlyDeletedView: View {
  @ObservedObject var model: WorkbenchModel
  @ObservedObject var prompts: ImagePromptCoordinator
  let dismiss: () -> Void
  let reveal: (UUID) -> Void
  @State private var selectedID: UUID?
  @State private var restored: (id: UUID, pinMissing: Bool)?
  @State private var failure: String?
  @State private var storage = ""
  @State private var query = ""
  @State private var matches: DeletedAssetSearch.Results?
  @FocusState private var focused: Bool
  @FocusState private var resultsFocused: Bool

  private var currentSearch: DeletedAssetSearch {
    DeletedAssetSearch(text: query.trimmingCharacters(in: .whitespacesAndNewlines), entries: model.deletedItems,
      tags: prompts.imageTags, descriptions: prompts.savedImageDescriptions)
  }

  var body: some View {
    let search = currentSearch
    let all = search.entries
    let filtering = !search.text.isEmpty && !all.isEmpty
    let pending = filtering && matches?.search != search
    let entries = filtering ? matches?.entries ?? all : all
    let excluded = filtering && !pending ? matches?.excludedResults : nil
    let selected = entries.first { $0.id == selectedID }
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 10) {
        Text("最近删除").font(.title3.weight(.semibold)).fixedSize().accessibilityAddTraits(.isHeader)
        if !all.isEmpty {
          WorkbenchSearchField(query: $query, focused: $focused, location: .deleted, pending: pending)
            .frame(minWidth: 150, maxWidth: 280)
            .onSubmit {
              focused = false
              resultsFocused = !entries.isEmpty
            }
          if let excluded, !entries.isEmpty {
            LibraryExcludedResults(results: excluded, remaining: entries.count, query: $query, compact: true)
          }
        }
        Spacer(minLength: 0)
        let count = filtering && !pending ? "\(entries.count) / \(all.count)" : "\(all.count)"
        Text(count + " 项" + storage).font(.caption.monospacedDigit()).foregroundStyle(LibraryStyle.muted)
          .fixedSize()
          .help("最近删除的全部素材占用空间")
      }
      LibraryStyle.divider
      if entries.isEmpty, !pending, let restoredItem {
        restoredPreview(restoredItem, showAll: filtering)
          .frame(maxWidth: .infinity)
          .frame(height: all.isEmpty ? 220 : listHeight)
      } else if all.isEmpty {
        LibraryEmptyState(title: "没有已删除的素材", symbol: "trash")
          .frame(height: 220)
      } else if entries.isEmpty, let excluded {
        LibraryExcludedResults(results: excluded, remaining: 0, query: $query)
          .frame(height: listHeight)
      } else {
        rows(entries, search: filtering ? matches?.query : nil, pending: pending)
          .frame(height: listHeight)
      }
      LibraryStyle.divider
      actions(selected, pending: pending)
    }
    .padding(20).frame(width: 570)
    .background(LibraryStyle.chrome)
    .preferredColorScheme(.dark)
    .task(id: search) {
      guard filtering else { matches = nil; return }
      do {
        if all.count > 400 { try await Task.sleep(for: .milliseconds(75)) }
        let result = try await search.results()
        if !Task.isCancelled { matches = result }
      } catch { return }
    }
    .onChange(of: query) { _, _ in
      failure = nil
      restored = nil
    }
    .onChange(of: entries.map(\.id), initial: true) { previous, ids in
      selectedID = Self.selection(after: previous, current: ids, selected: selectedID)
    }
    .task(id: all) {
      storage = ""
      guard let root = model.store?.root,
        let bytes = try? await ShelfStore.deletedBytes(for: all, in: root), !Task.isCancelled else { return }
      let size = bytes == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
      storage = " · " + size
    }
  }

  private var listHeight: CGFloat { CGFloat(min(5, max(3, model.deletedItems.count))) * 63 - 1 }

  // A restored import may finish naming while the sheet is still open.
  private var restoredItem: ShelfItem? {
    restored.flatMap { model.store?.item(withID: $0.id) }
  }

  private func restoredPreview(_ item: ShelfItem, showAll: Bool) -> some View {
    let kind = ShelfGalleryCategory.kind(of: item)
    return VStack(spacing: 10) {
      if kind.supportsTags {
        Group {
          if kind == .videos {
            LibraryVideoPoster(file: model.url(for: item), revision: model.assetRevision, cropsToFill: true)
          } else {
            GalleryThumbnail(file: model.displayURL(for: item), revision: model.assetRevision)
          }
        }
        .frame(width: 72, height: 72)
        .clipShape(RoundedRectangle(cornerRadius: LibraryStyle.corner))
        .accessibilityHidden(true)
      }
      Label(restored?.pinMissing == true ? "已恢复素材，未恢复图钉" : "已恢复到灵感库",
        systemImage: "checkmark.circle.fill")
        .font(.headline).foregroundStyle(LibraryStyle.accent)
      WorkbenchFittingText(item.title).font(.callout).foregroundStyle(LibraryStyle.text)
      HStack(spacing: 8) {
        if showAll {
          Button("清除搜索") { query = ""; focused = true }
            .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 28))
        }
        if kind.isVisible {
          Button("在灵感库中查看") { reveal(item.id) }
            .buttonStyle(LibraryButtonStyle(emphasis: .selected, height: 28))
        }
      }
    }
  }

  @ViewBuilder private func rows(_ entries: [ShelfDeletedItem], search: ShelfGalleryQuery?, pending: Bool) -> some View {
    if entries.isEmpty {
      LibraryEmptyState(title: search?.needsSubject == true ? "再加一个要找的关键词" : "没有匹配的素材",
        symbol: "magnifyingglass", action: .init("清除搜索") { query = ""; focused = true })
    } else {
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(spacing: 5) {
            ForEach(entries) { entry in
              row(entry, selected: entry.id == selectedID, search: search)
            }
          }
          .padding(2)
        }
        .disabled(pending)
        .focusable()
        .focusEffectDisabled()
        .focused($resultsFocused)
        .onChange(of: selectedID, initial: true) { _, id in
          if let id { proxy.scrollTo(id) }
        }
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
          guard !focused, !pending, let index = entries.firstIndex(where: { $0.id == selectedID }) else {
            return .ignored
          }
          let next = index + (press.key == .upArrow ? -1 : 1)
          if entries.indices.contains(next) { select(entries[next]) }
          return .handled
        }
      }
    }
  }

  private func actions(_ selected: ShelfDeletedItem?, pending: Bool) -> some View {
    let reason = pending ? nil : unavailableReason(selected)
    return HStack(spacing: 8) {
      if let failure {
        WorkbenchFittingText(failure, lines: 2, truncation: .tail)
          .font(.callout).foregroundStyle(.orange)
      } else if selected != nil, let restoredItem {
        Label {
          WorkbenchFittingText("已恢复「\(restoredItem.title)」" + (restored?.pinMissing == true ? "，未恢复图钉" : ""))
        } icon: {
          Image(systemName: "checkmark.circle")
        }
        .font(.caption).foregroundStyle(LibraryStyle.accent)
        if ShelfGalleryCategory.kind(of: restoredItem).isVisible {
          Button("查看") { reveal(restoredItem.id) }
            .buttonStyle(LibraryButtonStyle(emphasis: .selected, height: 26, padding: 9)).fixedSize()
            .help("在灵感库中查看「\(restoredItem.title)」")
        }
      } else if let reason {
        Text(reason).font(.caption).foregroundStyle(.orange)
      } else if selected?.wasPinned == true && !pending {
        Text(pinHint).font(.caption).foregroundStyle(LibraryStyle.muted)
      }
      Spacer(minLength: 8)
      Button("关闭", action: dismiss)
        .buttonStyle(LibraryButtonStyle()).keyboardShortcut(focused ? nil : .cancelAction)
      if let selected {
        Button("恢复", action: restoreSelection)
          .buttonStyle(LibraryButtonStyle(emphasis: .primary))
          .keyboardShortcut(focused || restored != nil ? nil : .defaultAction)
          .disabled(reason != nil || pending)
          .help(reason ?? "恢复「\(selected.item.title)」到灵感库")
          .accessibilityLabel("恢复「\(selected.item.title)」")
      }
    }
  }

  static func selection(after previous: [UUID], current: [UUID], selected: UUID?) -> UUID? {
    guard !current.isEmpty else { return nil }
    guard let selected else { return current.first }
    if current.contains(selected) { return selected }
    let index = previous.firstIndex(of: selected) ?? 0
    return current[min(index, current.count - 1)]
  }

  private var pinHint: String {
    guard model.pinsStore != nil else { return "图钉栏不可用，仅恢复素材" }
    return model.pinBarFull ? "图钉栏已满，仅恢复素材" : "同时恢复到图钉栏"
  }

  private func unavailableReason(_ selected: ShelfDeletedItem?) -> String? {
    guard let selected else { return nil }
    guard model.mayWrite else { return model.libraryOperationActive ? "资料库操作进行中" : "资料库不可写" }
    if selected.item.filename != nil && model.store?.fileURL(forDeleted: selected) == nil {
      return "找不到已删除的素材文件"
    }
    return nil
  }

  private func restoreSelection() {
    // A default key equivalent can retain an older Button action across
    // arrow-key navigation. Resolve the highlighted row at invocation time.
    guard let entry = currentSearch.selection(selectedID, within: matches),
      unavailableReason(entry) == nil else { return }
    focused = false
    restored = nil
    failure = nil
    if model.restoreDeleted(entry.id) {
      restored = (entry.id, entry.wasPinned && !model.isPinned(entry.id))
    } else {
      failure = model.error ?? "无法恢复这项素材，请重试。"
      model.error = nil
    }
  }

  private func select(_ entry: ShelfDeletedItem) {
    focused = false
    resultsFocused = true
    selectedID = entry.id
    restored = nil
    failure = nil
  }

  private func row(_ entry: ShelfDeletedItem, selected: Bool, search: ShelfGalleryQuery?) -> some View {
    Button { select(entry) } label: {
      HStack(spacing: 10) {
        DeletedAssetThumbnail(entry: entry, store: model.store)
        VStack(alignment: .leading, spacing: 4) {
          WorkbenchFittingText(entry.item.title)
            .font(.subheadline.weight(.medium)).foregroundStyle(LibraryStyle.text)
          HStack(spacing: 6) {
            if entry.wasPinned {
              Image(systemName: "pin.fill").foregroundStyle(LibraryStyle.accent)
                .help("删除前已固定到图钉栏")
            }
            Text(entry.deletedAt.formatted(date: .abbreviated, time: .shortened))
              .help("删除时间 \(entry.deletedAt.formatted(date: .complete, time: .standard))")
            if let original = search?.matchingOriginalName(entry.item, tags: prompts.imageTags[entry.id] ?? [],
              description: prompts.savedImageDescriptions[entry.id]) {
              Text("·")
              WorkbenchFittingText("原名 " + original)
            }
          }
          .font(.caption).foregroundStyle(LibraryStyle.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Image(systemName: "checkmark.circle.fill").foregroundStyle(LibraryStyle.accent)
          .opacity(selected ? 1 : 0).accessibilityHidden(true)
      }
    }
    .buttonStyle(LibraryButtonStyle(emphasis: selected ? .selected : .quiet, height: 58, padding: 8))
    .background(selected ? .clear : LibraryStyle.card, in: RoundedRectangle(cornerRadius: LibraryStyle.corner))
    .imageCopyMenu(when: ShelfGalleryCategory.kind(of: entry.item) == .images,
      enabled: !model.downloadingOriginals.contains(entry.id) && model.store?.fileURL(forDeleted: entry) != nil) {
      model.copyImage(entry.item, deleted: entry)
    }
    .accessibilityLabel(entry.item.title)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityValue("删除于 \(entry.deletedAt.formatted())" + (entry.wasPinned ? "，原图钉" : ""))
  }
}

private struct DeletedAssetThumbnail: View {
  let entry: ShelfDeletedItem
  let store: ShelfStore?
  @State private var file: URL?

  var body: some View {
    let kind = ShelfGalleryCategory.kind(of: entry.item)
    Group {
      if let file, kind == .images {
        GalleryThumbnail(file: file, pipeline: .deletedImages)
      } else if let file, kind == .videos {
        LibraryVideoPoster(file: file, revision: 0, cropsToFill: true,
          originalExtension: entry.item.filename.map { ($0 as NSString).pathExtension })
      } else {
        Image(systemName: symbol(for: kind))
          .font(.system(size: 20)).foregroundStyle(LibraryStyle.muted)
      }
    }
    .frame(width: 42, height: 42)
    .background(LibraryStyle.well).clipShape(RoundedRectangle(cornerRadius: 6))
    .accessibilityHidden(true)
    .task(id: entry.deletedAt) {
      file = kind.supportsTags ? store?.fileURL(forDeleted: entry) : nil
    }
  }

  private func symbol(for kind: ShelfGalleryCategory) -> String {
    switch kind {
    case .images: "photo"
    case .videos: "film"
    case .notes: "text.alignleft"
    case .links: "link"
    case .all, .files: "doc"
    }
  }
}
