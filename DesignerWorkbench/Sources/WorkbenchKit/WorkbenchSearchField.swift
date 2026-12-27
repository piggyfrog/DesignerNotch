import AppKit
import IslandCore
import SwiftUI

@MainActor final class WorkbenchSearchEditor {
  weak var anchor: NSView?

  func selectQuery(_ query: String) {
    guard let editor = anchor?.window?.firstResponder as? NSTextView, editor.isFieldEditor,
      !editor.hasMarkedText(), editor.string == query else { return }
    editor.selectAll(nil)
  }
}

/// Repeat Find replaces the last committed query. Resolve the editor in the
/// button's window so a sheet or the island cannot select another window's text.
@MainActor public struct WorkbenchSearchButton<Content: View>: View {
  @FocusState.Binding private var focused: Bool
  @Binding private var query: String
  private let label: Content
  @State private var owner = WorkbenchSearchEditor()

  public init(focused: FocusState<Bool>.Binding, query: Binding<String>, @ViewBuilder label: () -> Content) {
    _focused = focused
    _query = query
    self.label = label()
  }

  public var body: some View {
    Button {
      if focused {
        owner.selectQuery(query)
      } else {
        focused = true
      }
    } label: { label }
    .background(SearchAnchor(owner: owner).allowsHitTesting(false).accessibilityHidden(true))
  }

  private struct SearchAnchor: NSViewRepresentable {
    let owner: WorkbenchSearchEditor
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) { owner.anchor = view }
  }
}

/// Use the same action as the search exercise. No selection, folder, tag or
/// content changes are needed to bring the hidden matches back.
@MainActor struct LibraryExcludedResults: View {
  let results: LibraryGalleryListing.ExcludedResults
  let remaining: Int
  @Binding var query: String
  var compact = false

  private func restore() {
    if let subject = results.restoredQuery(for: query) { query = subject }
  }

  var body: some View {
    let kept = results.subject.isEmpty ? "标签「\(results.tag ?? "")」" : "「\(results.subject)」"
    let help = "保留\(kept)，不再排除「\(results.terms.joined(separator: "、"))」"
    if remaining == 0 {
      LibraryEmptyState(title: "已排除全部 \(results.count) 项结果", symbol: "line.3.horizontal.decrease.circle",
        action: .init("撤销排除", perform: restore))
        .help(help)
    } else {
      HStack(spacing: 7) {
        if !compact {
          ViewThatFits(in: .horizontal) {
            Text("找到 \(remaining) 项，已排除 \(results.count) 项").fixedSize()
            Text("已排除 \(results.count) 项").fixedSize()
          }
          .monospacedDigit()
        }
        let hint = compact ? "已排除 \(results.count) 项\n" + help : help
        Button("撤销排除", action: restore)
          .buttonStyle(LibraryButtonStyle(emphasis: .selected, height: compact ? 26 : 22, padding: 7))
          .fixedSize().help(hint).accessibilityHint(hint)
      }
      .font(.caption).foregroundStyle(LibraryStyle.muted)
    }
  }
}

/// The guide uses the gallery's search field and matching rules without
/// opening a library or creating a record on disk.
public struct LibrarySearchPractice: View {
  public struct Example: Sendable {
    let item: ShelfItem
    let tags: [String]
    let description: String

    public init(title: String, tags: [String], description: String) {
      item = ShelfItem(title: title, filename: "example.png")
      self.tags = tags
      self.description = description
    }
  }

  @Binding private var query: String
  @Binding private var tag: String?
  @FocusState private var focused: Bool
  private let examples: [Example]

  public init(query: Binding<String>, tag: Binding<String?>, examples: [Example]) {
    _query = query
    _tag = tag
    self.examples = examples
  }

  public var body: some View {
    HStack(spacing: 6) {
      WorkbenchSearchField(query: $query, focused: $focused, location: .library,
        example: "橙色，不要阶梯", tag: tag.map { .init(value: $0) { tag = nil } })
        .onChange(of: query) { _, value in
          if !value.isEmpty { focused = true }
        }
      LibraryTagFilterButton(activeTag: tag) {
        .init(items: examples.map(\.item), pinnedIDs: [], assignments: [:],
          presentation: .window(.category(.images), .newest, requiredTag: tag), search: query,
          tags: Dictionary(examples.map { ($0.item.id, $0.tags) }, uniquingKeysWith: { first, _ in first }),
          descriptions: Dictionary(examples.map { ($0.item.id, $0.description) }, uniquingKeysWith: { first, _ in first }),
          revision: 0)
      } select: { value in
        tag = value
      }
    }
  }

  public struct Results: Sendable {
    public let titles: Set<String>
    public let needsSubject: Bool
    public let excludedCount: Int
    public let restoredQuery: String?
  }

  public nonisolated static func results(
    _ input: String, examples: [Example], tag: String? = nil
  ) -> Results {
    let query = ShelfGalleryQuery(input)
    var titles = Set<String>()
    var excluded = 0
    for example in examples {
      switch ShelfGalleryCategory.images.match(example.item, query: query, imageTags: example.tags,
        imageDescription: example.description, requiredTag: tag, kind: .images)
      {
      case .visible: titles.insert(example.item.title)
      case .excluded: excluded += 1
      case .unrelated: break
      }
    }
    return Results(titles: titles, needsSubject: tag == nil && query.needsSubject, excludedCount: excluded,
      restoredQuery: excluded > 0 ? query.text : nil)
  }
}

/// Keep the same tap targets in the window and the narrower island. Only a
/// sustained search replaces the magnifier, so quick queries don't flash.
struct WorkbenchSearchField: View {
  struct TagFilter {
    let value: String
    let clear: @MainActor () -> Void
  }

  enum Location {
    case library, island, clipboard, eagle, deleted, duplicates, importIssues, tags

    var height: CGFloat {
      switch self {
      case .library: 32
      case .island, .eagle, .deleted, .duplicates, .importIssues, .tags: 28
      case .clipboard: 30
      }
    }
  }

  @Binding var query: String
  @FocusState.Binding var focused: Bool
  let location: Location
  var pending = false
  var searchesTags = true
  var example = "红色海报，不要人像"
  var tag: TagFilter?
  var onExit: (() -> Void)?
  @State private var showActivity = false

  private var title: String {
    switch location {
    case .clipboard: "搜索剪贴板"
    case .eagle: "筛选 Eagle 素材"
    case .deleted: "搜索最近删除"
    case .duplicates: "搜索重复项"
    case .tags: "搜索标签"
    case .importIssues: "搜索导入清单"
    default: "搜索灵感"
    }
  }
  private var prompt: String {
    switch location {
    case .library: tag == nil ? "搜索名称、标签或描述" : "在结果中搜索"
    case .eagle: "名称、标签或文件夹"
    case .deleted: "名称、原名、标签或描述"
    case .duplicates: "文件名或库中名称"
    case .importIssues: "文件名或原因"
    default: title
    }
  }
  private var hint: String {
    if location == .tags { return "数量按当前范围和搜索词统计，上下键选择，回车筛选" }
    if location == .eagle { return "可按名称、格式、标签、备注或文件夹筛选" }
    if location == .deleted { return "可按名称、原名、格式、标签、描述或正文搜索" }
    if location == .duplicates { return "可按本次导入的文件名或库中名称搜索" }
    if location == .importIssues { return "可用空格组合文件名、格式和原因，复制时只包含筛选结果" }
    if let tag { return "已筛选标签「\(tag.value)」，可继续按名称、标签或描述搜索" }
    return searchesTags ? "可按名称、标签或素材描述搜索" : ""
  }
  private var help: String {
    switch location {
    case .clipboard: title
    case .eagle: "筛选 Eagle 素材 ⌘F\n" + hint
    case .deleted: "搜索最近删除 ⌘F\n" + hint
    case .duplicates: "搜索重复项 ⌘F\n" + hint
    case .tags: "搜索标签 ⌘F\n" + hint
    case .importIssues: "搜索导入清单 ⌘F\n" + hint
    default: (location == .library ? "搜索 ⌘F" : title) + "\n" + (tag == nil ? "试试「\(example)」" : hint)
    }
  }

  var body: some View {
    HStack(spacing: 2) {
      WorkbenchSearchButton(focused: $focused, query: $query) {
        ZStack {
          WorkbenchGlyph(.search, size: 12).opacity(showActivity ? 0 : 1)
          if showActivity { ProgressView().controlSize(.mini) }
        }
        .frame(width: 24, height: 24)
      }
      .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 24, padding: 0, cornerRadius: 6))
      .keyboardShortcut(location == .island || location == .clipboard ? nil : KeyboardShortcut("f"))
      .accessibilityLabel(showActivity ? "正在筛选素材" : "聚焦" + title)
      .help(help)
      if let tag {
        let label = "取消「\(tag.value)」标签筛选"
        Button(action: tag.clear) {
          HStack(spacing: 5) {
            Image(systemName: "tag.fill").font(.system(size: 9))
            Text(verbatim: tag.value).font(.caption).lineLimit(1).truncationMode(.middle)
            Image(systemName: "xmark").font(.system(size: 8, weight: .semibold))
          }
        }
        .buttonStyle(LibraryButtonStyle(emphasis: .selected, height: 22, padding: 7, cornerRadius: 6))
        .frame(maxWidth: 112, alignment: .leading).fixedSize(horizontal: true, vertical: false)
        .padding(.trailing, 4)
        .help(label + (query.isEmpty ? "" : "，保留搜索词"))
        .accessibilityLabel(label)
      }
      TextField(title, text: $query, prompt: Text(prompt).foregroundColor(LibraryStyle.muted))
        .textFieldStyle(.plain).focused($focused)
        .accessibilityLabel(title)
        .accessibilityHint(hint)
        .onExitCommand {
          guard focused else { return }
          if !query.isEmpty { query = "" }
          else if let tag { tag.clear() }
          else if let onExit { onExit() }
          else { focused = false }
        }
        .onChange(of: focused) { _, active in
          if active, location != .library, location != .tags, !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        }
      if !query.isEmpty {
        Button {
          query = ""
          focused = true
        } label: {
          WorkbenchGlyph(.closeCircle, size: 12).frame(width: 24, height: 24)
        }
        .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 24, padding: 0, cornerRadius: 6))
        .help(tag == nil ? "清除搜索" : "清除搜索词，保留标签筛选")
        .accessibilityLabel(tag == nil ? "清除搜索" : "清除搜索词，保留标签筛选")
      }
    }
    .font(location == .clipboard ? .callout : .subheadline)
    .padding(.horizontal, location == .library ? 5 : 3)
    .frame(height: location.height)
    .libraryField(focused: focused, fill: location == .library ? LibraryStyle.well : .white.opacity(0.055))
    .task(id: pending) {
      guard pending else { showActivity = false; return }
      do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
      if !Task.isCancelled { showActivity = true }
    }
  }
}
