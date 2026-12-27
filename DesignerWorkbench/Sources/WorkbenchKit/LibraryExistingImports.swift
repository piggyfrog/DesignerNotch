import IslandCore
import SwiftUI

/// A short-lived footer is easy to miss during a large import. Keep the
/// last result in the import menu until another local import starts.
struct LocalImportResultMenuItems: View {
  @ObservedObject var selections: SelectedFileImports
  let review: ([SelectedFileImports.Existing]) -> Void
  let showFailures: (SelectedFileImports.Receipt) -> Void

  var body: some View {
    if let receipt = selections.receipt, !receipt.existing.isEmpty || receipt.failed > 0 {
      if receipt.failed > 0 {
        Button("上次导入的失败项…") { showFailures(receipt) }
      }
      if !receipt.existing.isEmpty {
        Button("上次导入的重复项…") { review(receipt.existing) }
      }
      Divider()
    }
  }
}

struct ExistingImportSearch: Equatable, Sendable {
  let term: String
  let entries: [SelectedFileImports.Existing]
  let items: [ShelfItem]

  func results() async throws -> [SelectedFileImports.Existing] {
    guard !term.isEmpty else { return entries }
    let titles = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.title) })
    return try entries.filter { entry in
      try Task.checkCancellation()
      return entry.matches(term, currentTitle: titles[entry.id])
    }
  }
}

@MainActor struct LibraryExistingImports: View {
  @ObservedObject var model: WorkbenchModel
  let entries: [SelectedFileImports.Existing]
  let reveal: (UUID) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var query = ""
  @State private var selectedID: UUID?
  @FocusState private var focused: Bool
  @FocusState private var resultsFocused: Bool
  @State private var matches: (search: ExistingImportSearch, rows: [SelectedFileImports.Existing])?

  private var currentSearch: ExistingImportSearch {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return ExistingImportSearch(term: term, entries: entries, items: term.isEmpty ? [] : model.items)
  }

  var body: some View {
    let search = currentSearch
    let term = search.term
    let pending = !term.isEmpty && matches?.search != search
    let rows = term.isEmpty ? entries : (matches?.rows ?? entries)
    VStack(spacing: 12) {
      HStack(spacing: 14) {
        Text("已在库中").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
        if entries.count > 5 {
          WorkbenchSearchField(query: $query, focused: $focused, location: .duplicates, pending: pending)
            .frame(maxWidth: 220)
            .onSubmit(submitSearch)
        }
        Spacer(minLength: 0)
        let count = !pending && !term.isEmpty ? "\(rows.count) / \(entries.count)" : "\(entries.count)"
        Text(count + " 项素材").font(.caption.monospacedDigit()).foregroundStyle(LibraryStyle.muted)
      }
      LibraryStyle.divider
      Group {
        if rows.isEmpty {
          LibraryEmptyState(title: "没有匹配的素材", symbol: "magnifyingglass",
            action: .init("清除搜索") { query = ""; focused = true })
        } else {
          results(rows, term: term, pending: pending)
        }
      }
      .frame(height: CGFloat(min(5, entries.count)) * 63 - 1)
      LibraryStyle.divider
      HStack {
        Spacer()
        Button("关闭") { dismiss() }
          .buttonStyle(LibraryButtonStyle()).keyboardShortcut(focused ? nil : .cancelAction)
      }
    }
    .padding(20).frame(width: 520)
    .background(LibraryStyle.chrome)
    .preferredColorScheme(.dark)
    .task(id: search) {
      guard !term.isEmpty else { matches = nil; return }
      if entries.count > 400 {
        do { try await Task.sleep(for: .milliseconds(75)) } catch { return }
      }
      guard let result = try? await search.results(), !Task.isCancelled else { return }
      matches = (search, result)
    }
  }

  // A key or click can arrive between an edit and SwiftUI redrawing the list.
  // Check the current search and library before dismissing this sheet.
  private var readyRows: [SelectedFileImports.Existing] {
    let search = currentSearch
    if search.term.isEmpty { return entries }
    guard let matches, matches.search == search else { return [] }
    return matches.rows
  }

  private func canOpen(_ id: UUID) -> Bool {
    guard let item = model.store?.item(withID: id) else { return false }
    return ShelfGalleryCategory.kind(of: item).isVisible
  }

  private func open(_ id: UUID) {
    guard canOpen(id), readyRows.contains(where: { $0.id == id }) else { return }
    reveal(id)
  }

  private func submitSearch() {
    let rows = readyRows
    guard let first = rows.first(where: { canOpen($0.id) }) else { return }
    if rows.count == 1 { open(first.id); return }
    selectedID = first.id
    focused = false
    resultsFocused = true
  }

  private func results(_ rows: [SelectedFileImports.Existing], term: String, pending: Bool) -> some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 5) {
          ForEach(rows) { entry in
            row(entry, term: term)
          }
        }
        .padding(2)
      }
      .disabled(pending)
      .focusable()
      .focusEffectDisabled()
      .focused($resultsFocused)
      .onChange(of: resultsFocused) { _, active in
        if active, selectedID == nil { selectedID = rows.first(where: { canOpen($0.id) })?.id }
      }
      .onChange(of: term) { _, _ in selectedID = nil }
      .onChange(of: selectedID) { _, id in
        if let id { proxy.scrollTo(id) }
      }
      .onKeyPress(keys: [.upArrow, .downArrow]) { press in
        guard !focused, !pending else { return .ignored }
        let step = press.key == .upArrow ? -1 : 1
        var index = rows.firstIndex(where: { $0.id == selectedID }) ?? (step == 1 ? -1 : rows.count)
        while rows.indices.contains(index + step) {
          index += step
          if canOpen(rows[index].id) { selectedID = rows[index].id; break }
        }
        return .handled
      }
      .onKeyPress(.return, phases: .down) { _ in
        guard !focused, !pending, let selectedID else { return .ignored }
        open(selectedID)
        return .handled
      }
    }
  }

  private func row(_ entry: SelectedFileImports.Existing, term: String) -> some View {
    let item = model.store?.item(withID: entry.id)
    let kind = item.map(ShelfGalleryCategory.kind)
    let original = entry.names.first { !term.isEmpty && $0.localizedStandardContains(term) } ?? entry.names.first
    let title = item?.title ?? original ?? "已移除"
    let available = kind?.isVisible == true
    let selected = available && resultsFocused && selectedID == entry.id
    let help = available ? "在灵感库中查看「\(title)」" : item == nil ? "已从灵感库移除" : "灵感库已隐藏网页链接"
    return Button {
      open(entry.id)
    } label: {
      HStack(spacing: 10) {
        Group {
          if let item, kind == .images {
            GalleryThumbnail(file: model.displayURL(for: item), revision: model.assetRevision)
          } else if let item, kind == .videos {
            LibraryVideoPoster(file: model.url(for: item), revision: model.assetRevision, cropsToFill: true)
          } else {
            Image(systemName: item == nil ? "trash" : "doc").foregroundStyle(LibraryStyle.muted)
          }
        }
        .frame(width: 42, height: 42)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 4) {
          WorkbenchFittingText(title).font(.subheadline.weight(.medium)).foregroundStyle(LibraryStyle.text)
          HStack(spacing: 6) {
            if !available { Text(help) }
            else if let original, original != title { WorkbenchFittingText("导入文件 " + original) }
            if entry.names.count > 1 { Text("重复 \(entry.names.count) 次").fixedSize() }
          }
          .font(.caption).foregroundStyle(LibraryStyle.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if available {
          Image(systemName: "chevron.right").font(.caption.weight(.semibold))
            .foregroundStyle(LibraryStyle.muted).accessibilityHidden(true)
        }
      }
    }
    .buttonStyle(LibraryButtonStyle(emphasis: selected ? .selected : .quiet, height: 58, padding: 8))
    .background(LibraryStyle.card, in: RoundedRectangle(cornerRadius: LibraryStyle.corner))
    .disabled(!available)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .help(help)
    .accessibilityHint(help)
    .imageCopyMenu(when: kind == .images, enabled: !model.downloadingOriginals.contains(entry.id)) {
      if let item { model.copyImage(item) }
    }
  }
}
