import AppKit
import IslandCore
import SwiftUI

@MainActor struct InspirationLibraryView: View {
  @ObservedObject var model: WorkbenchModel
  @ObservedObject var prompts: ImagePromptCoordinator
  @ObservedObject var folders: InspirationFolders

  @State private var section = Section.category(.all)
  @State private var selectedID: UUID?
  @State private var query = ""
  @State private var order = Order.newest
  @State private var thumbnailWidth = 155.0
  @State private var showsInspector = true
  @State private var targeted = false
  @State private var hoveringGallery = false
  @State private var modal: Modal?
  @State private var draft = ""
  @State private var removing: ShelfItem?
  @State private var removingFolder: InspirationFolder?
  @State private var ratios: [URL: CGFloat] = [:]
  @FocusState private var searchFocused: Bool

  private enum Section: Hashable {
    case category(ShelfGalleryCategory), pinned, folder(UUID)
  }

  private enum Order: String, CaseIterable {
    case newest = "最近添加"
    case oldest = "最早添加"
    case name = "名称"

    func precedes(_ left: ShelfItem, _ right: ShelfItem) -> Bool {
      switch self {
      case .newest: left.created > right.created
      case .oldest: left.created < right.created
      case .name: left.title.localizedStandardCompare(right.title) == .orderedAscending
      }
    }
  }

  private enum Modal: Hashable, Identifiable {
    case link, note, preview(UUID), tags(UUID)
    case folderEditor(UUID?), folderReview(UUID)
    var id: Self { self }
  }

  private struct MetadataRequest: Equatable {
    let files: [URL]
    let revision: UInt64
  }

  private var address: URL? {
    URL(string: draft.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap(ShelfImageOrigin.webURL)
  }
  private var currentFolder: InspirationFolder? {
    guard case .folder(let id) = section else { return nil }
    return folders.folder(id)
  }

  var body: some View {
    let pinnedIDs = Set(model.pinnedImages.map(\.id))
    let assets = model.galleryItems
    let kinds = assets.map(ShelfGalleryCategory.kind)
    let counts = Dictionary(grouping: kinds, by: { $0 }).mapValues(\.count)
    let assignments = assets.compactMap { folders.folderID(for: $0.id) }
    let folderCounts = Dictionary(grouping: assignments, by: { $0 }).mapValues(\.count)
    let libraryQuery = ShelfGalleryQuery(query)
    let visible = assets.filter { matches($0, query: libraryQuery, pinnedIDs: pinnedIDs) }
      .sorted(by: order.precedes)
    let selected = visible.first { $0.id == selectedID }
    let request = MetadataRequest(files: assets.lazy.filter { ShelfGalleryCategory.kind(of: $0) == .images }
      .compactMap { model.url(for: $0) }, revision: model.assetRevision)

    VStack(spacing: 0) {
      toolbar
      Divider()
      HStack(spacing: 0) {
        sidebar(counts: counts, pinned: assets.filter { pinnedIDs.contains($0.id) }.count,
          folderCounts: folderCounts)
          .frame(width: 175)
        Divider()
        VStack(spacing: 0) {
          if let currentFolder {
            folderControls(currentFolder)
            Divider()
          }
          gallery(visible, hasAssets: !assets.isEmpty)
          Divider()
          footer(visible.count)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onHover { hoveringGallery = $0 }
        if showsInspector {
          Divider()
          if let selected {
            InspirationLibraryInspector(
              item: selected, model: model, prompts: prompts,
              preview: { open(selected) }, editTags: { modal = .tags(selected.id) },
              filter: { section = .category(.all); query = $0 })
              .id(selected.id)
              .frame(width: 252)
          } else {
            ContentUnavailableView("未选择素材", systemImage: "sidebar.right")
              .frame(width: 252).frame(maxHeight: .infinity)
              .background(LibraryStyle.chrome)
          }
        }
      }
    }
    .background(LibraryStyle.canvas)
    .tint(LibraryStyle.accent)
    .preferredColorScheme(.dark)
    .onChange(of: visible.map(\.id), initial: true) { _, ids in
      if selectedID.map(ids.contains) != true { selectedID = ids.first }
    }
    .task(id: request) {
      var loaded: [URL: CGFloat] = [:]
      for file in request.files {
        guard !Task.isCancelled else { return }
        loaded[file] = await ThumbnailPipeline.shared.metadata(file)?.aspectRatio
      }
      if !Task.isCancelled { ratios = loaded }
    }
    .sheet(item: $modal) { sheet($0) }
    .sheet(isPresented: prompts.descriptionPresentation(inLibraryWindow: true)) {
      ImageDescriptionView(coordinator: prompts)
    }
    .alert("无法完成操作", isPresented: Binding(
      get: { model.error != nil && modal == nil },
      set: { if !$0 { model.error = nil } })
    ) {
      Button("关闭") { model.error = nil }
    } message: {
      Text(model.error ?? "")
    }
    .alert("移除素材？", isPresented: Binding(
      get: { removing != nil }, set: { if !$0 { removing = nil } }),
      presenting: removing
    ) { item in
      Button("移除", role: .destructive) {
        if let current = model.items.first(where: { $0.id == item.id }) { model.remove(current) }
        removing = nil
      }
      Button("取消", role: .cancel) { removing = nil }
    } message: { item in
      Text(item.title)
    }
    .alert("移除文件夹？", isPresented: Binding(
      get: { removingFolder != nil }, set: { if !$0 { removingFolder = nil } }),
      presenting: removingFolder
    ) { folder in
      Button("移除文件夹", role: .destructive) {
        removingFolder = nil
        do {
          try folders.remove(folder)
          if section == .folder(folder.id) { section = .category(.all) }
        } catch { model.error = error.localizedDescription }
      }
      Button("取消", role: .cancel) { removingFolder = nil }
    } message: { folder in
      Text("「\(folder.name)」中的图片将留在全部素材中。")
    }
  }

  private func matches(_ item: ShelfItem, query: ShelfGalleryQuery, pinnedIDs: Set<UUID>) -> Bool {
    let matches: (ShelfGalleryCategory) -> Bool = { category in
      category.matches(item, query: query, imageTags: prompts.imageTags[item.id] ?? [],
        imageDescription: prompts.savedImageDescriptions[item.id], requiredTag: nil)
    }
    switch section {
    case let .category(category): return matches(category)
    case .pinned: return pinnedIDs.contains(item.id) && matches(.all)
    case let .folder(id): return folders.folderID(for: item.id) == id && matches(.images)
    }
  }

  private var toolbar: some View {
    HStack(spacing: 12) {
      Button("导入…", systemImage: "plus") { model.chooseFiles() }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut("o")
        .disabled(!model.mayWrite)
      Menu {
        Button("粘贴图片") { model.pasteIntoInspiration() }
          .keyboardShortcut("v", modifiers: [.command, .shift])
        Button("从图片网址保存…") { draft = ""; modal = .link }
          .disabled(!model.webImageImports.isEmpty)
        Button("添加文本…") { draft = ""; modal = .note }
        Button("区域截图") { model.screenshot(revealShelf: false) }
          .disabled(model.capturing || model.sampling)
      } label: {
        Image(systemName: "chevron.down").frame(width: 15)
      }
      .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
      .accessibilityLabel("导入方式").disabled(!model.mayWrite)
      Spacer(minLength: 5)
      search
      Spacer(minLength: 5)
      Menu {
        Picker("排序", selection: $order) {
          ForEach(Order.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
      } label: {
        Label(order.rawValue, systemImage: "arrow.up.arrow.down")
      }
      .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("排序")
      Button {
        showsInspector.toggle()
      } label: {
        Image(systemName: "sidebar.right")
          .foregroundStyle(showsInspector ? LibraryStyle.accent : Color.secondary)
          .frame(width: 26, height: 26)
      }
      .buttonStyle(.plain)
      .help(showsInspector ? "隐藏详情" : "显示详情")
      .accessibilityLabel(showsInspector ? "隐藏详情" : "显示详情")
    }
    .padding(.horizontal, 16)
    .frame(height: 49)
    .background(LibraryStyle.chrome)
  }

  private var search: some View {
    HStack(spacing: 8) {
      Button { searchFocused = true } label: {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
      }
      .buttonStyle(.plain).keyboardShortcut("f").accessibilityLabel("聚焦搜索")
      TextField("搜索名称、标签或图片描述", text: $query)
        .textFieldStyle(.plain).focused($searchFocused).accessibilityLabel("搜索灵感")
      if !query.isEmpty {
        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
          .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("清除搜索")
      }
    }
    .padding(.horizontal, 10)
    .frame(minWidth: 200, idealWidth: 330, maxWidth: 380)
    .frame(height: 28)
    .background(.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 7))
    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(LibraryStyle.stroke).allowsHitTesting(false))
  }

  private func sidebar(counts: [ShelfGalleryCategory: Int], pinned: Int, folderCounts: [UUID: Int]) -> some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 3) {
        sidebarRow("全部素材", icon: "square.grid.2x2", count: counts.values.reduce(0, +), target: .category(.all))
        sidebarRow("已固定", icon: "pin.fill", count: pinned, target: .pinned)
        Divider().padding(.vertical, 8)
        ForEach(ShelfGalleryCategory.visibleCategories.dropFirst(), id: \.self) { category in
          sidebarRow(category.title, icon: category.librarySymbol, count: counts[category] ?? 0,
            target: .category(category))
        }
        HStack {
          Text("文件夹").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
          Spacer()
          Button { modal = .folderEditor(nil) } label: {
            Image(systemName: "plus").frame(width: 22, height: 22).contentShape(Rectangle())
          }
          .buttonStyle(.plain).help("新建文件夹").accessibilityLabel("新建文件夹")
          .disabled(!folders.canEdit)
        }
        .padding(.leading, 8).padding(.top, 12)
        if !folders.readable {
          Text("无法读取文件夹").font(.caption).foregroundStyle(.secondary).padding(.leading, 8)
        }
        ForEach(folders.folders) { folder in
          sidebarRow(folder.name, icon: "folder", count: folderCounts[folder.id] ?? 0,
            target: .folder(folder.id))
          .contextMenu { folderMenu(folder) }
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 14)
    }
    .frame(maxHeight: .infinity)
    .background(LibraryStyle.chrome)
  }

  private func folderControls(_ folder: InspirationFolder) -> some View {
    HStack(spacing: 10) {
      if folder.description.isEmpty {
        Button("添加文件夹描述") { modal = .folderEditor(folder.id) }
          .buttonStyle(.link).disabled(!folders.canEdit)
      } else {
        Text(folder.description).foregroundStyle(.secondary).lineLimit(2).help(folder.description)
      }
      Spacer(minLength: 4)
      Button("走查图库…", systemImage: "magnifyingglass") { modal = .folderReview(folder.id) }
        .buttonStyle(.bordered).fixedSize()
        .disabled(folder.description.isEmpty)
      Menu { folderMenu(folder) } label: {
        Image(systemName: "ellipsis").frame(width: 20)
      }
      .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
      .accessibilityLabel("文件夹选项")
    }
    .font(.callout).padding(.horizontal, 14).padding(.vertical, 8)
    .background(LibraryStyle.chrome)
  }

  @ViewBuilder private func folderMenu(_ folder: InspirationFolder) -> some View {
    Button("编辑文件夹…") { modal = .folderEditor(folder.id) }.disabled(!folders.canEdit)
    Button("移除文件夹…", role: .destructive) { removingFolder = folder }.disabled(!folders.canEdit)
  }

  private func sidebarRow(_ title: String, icon: String, count: Int, target: Section) -> some View {
    let active = section == target
    return Button {
      section = target
    } label: {
      HStack(spacing: 8) {
        Image(systemName: icon).frame(width: 16)
          .foregroundStyle(active ? LibraryStyle.accent : Color.secondary)
          .accessibilityHidden(true)
        Text(title).lineLimit(1)
        Spacer(minLength: 3)
        Text(count, format: .number).font(.caption.monospacedDigit())
          .foregroundStyle(.secondary).accessibilityHidden(true)
      }
      .font(.subheadline)
      .padding(.horizontal, 8).frame(height: 30)
      .background(active ? LibraryStyle.accent.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 7))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(title)
    .accessibilityValue(Text(count, format: .number))
    .accessibilityAddTraits(active ? .isSelected : [])
  }

  private func gallery(_ items: [ShelfItem], hasAssets: Bool) -> some View {
    GeometryReader { geometry in
      if items.isEmpty {
        if currentFolder != nil, query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          ContentUnavailableView("文件夹为空", systemImage: "folder")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          ContentUnavailableView(hasAssets ? "未找到素材" : "灵感库为空",
            systemImage: hasAssets ? "magnifyingglass" : "photo.on.rectangle",
            description: hasAssets ? nil : Text("拖入图片或使用导入按钮"))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      } else {
        let files = items.map { model.url(for: $0) }
        let aspects: [CGFloat?] = items.indices.map { index in
          guard ShelfGalleryCategory.kind(of: items[index]) == .images else { return nil }
          return files[index].flatMap { ratios[$0] } ?? 1
        }
        let spacing: CGFloat = 13
        let padding: CGFloat = 16
        let plan = ShelfGalleryLayout.plan(width: max(1, geometry.size.width - 2 * padding),
          aspectRatios: aspects, minimumColumnWidth: thumbnailWidth,
          spacing: spacing, maximumColumns: 10, chromeHeight: 32)
        let placements = Dictionary(uniqueKeysWithValues: plan.placements.map { (items[$0.index].id, $0) })
        ScrollView {
          HStack(alignment: .top, spacing: spacing) {
            ForEach(plan.columns.indices, id: \.self) { column in
              LazyVStack(spacing: spacing) {
                ForEach(plan.columns[column].map { items[$0.index] }) { item in
                  if let place = placements[item.id] {
                    card(item, file: files[place.index], height: place.mediaHeight)
                  }
                }
              }
              .frame(width: plan.columnWidth)
            }
          }
          .padding(padding)
        }
      }
    }
    .onDrop(of: WorkbenchSession.acceptedDropTypes, isTargeted: $targeted) {
      WorkbenchDropReceiver.accept($0, model: model)
    }
    .overlay(Rectangle().strokeBorder(targeted ? LibraryStyle.accent : .clear, lineWidth: 2)
      .allowsHitTesting(false))
  }

  private func card(_ item: ShelfItem, file: URL?, height: CGFloat) -> some View {
    let kind = ShelfGalleryCategory.kind(of: item)
    let selected = selectedID == item.id
    let pinned = model.isPinned(item.id)
    let shape = RoundedRectangle(cornerRadius: 8)
    let content = ZStack {
      Color.black.opacity(0.28)
      if kind == .images {
        GalleryThumbnail(file: file, revision: model.assetRevision)
      } else {
        Image(systemName: kind.librarySymbol).font(.system(size: 21)).foregroundStyle(.secondary)
      }
    }
    .frame(height: height)
    .shelfCardCaption(onHoverOnly: kind == .images) {
      HStack(spacing: 5) {
        Text(item.title).lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 0)
        if pinned {
          Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(LibraryStyle.accent)
        }
      }
      .font(.caption.weight(.medium))
      .padding(.horizontal, 8).frame(height: 32)
      .background(kind == .images ? .clear : selected ? LibraryStyle.accent.opacity(0.16) : LibraryStyle.card)
    }
    .clipShape(shape)
    .overlay(shape.strokeBorder(selected ? LibraryStyle.accent : LibraryStyle.stroke,
      lineWidth: selected ? 1.5 : 1).allowsHitTesting(false))
    .contentShape(shape)
    .onTapGesture(count: 2) { selectedID = item.id; open(item) }
    .onTapGesture { selectedID = item.id }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(item.title)
    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction { selectedID = item.id }
    .accessibilityAction(named: Text("预览")) { open(item) }
    .help(item.title)
    .contextMenu {
      Button(kind == .images ? "预览图片" : "打开") { open(item) }
      if kind == .images {
        Button(pinned ? "取消固定" : "固定到图钉栏") {
          if pinned { model.unpin(item.id) } else { model.pin(item) }
        }.disabled(!model.mayWrite || !model.canPin(item))
        Button("编辑标签…") { modal = .tags(item.id) }.disabled(!prompts.mayEditTags)
        if !folders.folders.isEmpty {
          let current = folders.folderID(for: item.id)
          Menu("移动到文件夹") {
            ForEach(folders.folders) { folder in
              Button(folder.name) { move(item, into: folder) }.disabled(current == folder.id)
            }
            if current != nil {
              Divider()
              Button("移出文件夹") { move(item, into: nil) }
            }
          }.disabled(!folders.canEdit || file == nil)
        }
      }
      if file != nil { Button("导出副本…") { model.export(item, move: false) } }
      Divider()
      Button("移除素材…", role: .destructive) { removing = item }.disabled(!model.mayWrite)
    }
    return Group {
      if let file { content.onDrag { ShelfDragProvider.make(file: file, title: item.title) } }
      else { content }
    }
  }

  private func footer(_ count: Int) -> some View {
    HStack(spacing: 8) {
      Text("\(count) 项素材").monospacedDigit()
        .opacity(hoveringGallery ? 1 : 0)
      if model.pendingImports > 0 || prompts.isBusy || model.capturing {
        ProgressView().controlSize(.small)
        Text(model.pendingImports > 0 ? "导入中" : model.capturing ? "截图中" : "识图中")
      }
      Spacer(minLength: 0)
      Image(systemName: "square.grid.3x3").accessibilityHidden(true)
      Slider(value: $thumbnailWidth, in: 110...230, step: 15)
        .controlSize(.small).frame(width: 112)
        .accessibilityLabel("缩略图大小")
      Image(systemName: "square.grid.2x2").accessibilityHidden(true)
    }
    .font(.caption).foregroundStyle(.secondary)
    .padding(.horizontal, 14).frame(height: 34)
    .background(LibraryStyle.chrome)
  }

  private func open(_ item: ShelfItem) {
    if ShelfGalleryCategory.kind(of: item) == .images { modal = .preview(item.id) }
    else if let url = model.url(for: item) { model.open(url) }
    else { showsInspector = true }
  }

  private func move(_ item: ShelfItem, into folder: InspirationFolder?) {
    do { try folders.move([item.id], into: folder) }
    catch { model.error = error.localizedDescription }
  }

  @ViewBuilder private func sheet(_ mode: Modal) -> some View {
    switch mode {
    case .preview(let id):
      if let item = model.items.first(where: { $0.id == id }) {
        PinnedImagePreview(model: model, prompts: prompts, item: item, dismissPreview: { modal = nil },
          size: CGSize(width: 664, height: 470))
      }
    case .tags(let id):
      if let item = model.items.first(where: { $0.id == id }) {
        ImageKeywordEditor(item: item, file: model.url(for: item), revision: model.assetRevision,
          tags: prompts.imageTags[item.id]) { tags, expected in
          try prompts.saveEditedTags(tags, for: id, expected: expected)
        }
      }
    case .folderEditor(let id):
      InspirationFolderEditor(original: id.flatMap(folders.folder), folderStore: folders) { folder in
        section = .folder(folder.id)
        query = ""
        modal = nil
      } cancel: { modal = nil }
    case .folderReview(let id):
      if let folder = folders.folder(id) {
        InspirationFolderReview(folder: folder, model: model, prompts: prompts, folders: folders) {
          query = ""
          modal = nil
        } cancel: { modal = nil }
      }
    case .link, .note:
      let isLink = mode == .link
      VStack(alignment: .leading, spacing: 14) {
        Text(isLink ? "从图片网址保存" : "添加文本").font(.headline)
        TextField(isLink ? "图片网址" : "文本", text: $draft, axis: isLink ? .horizontal : .vertical)
          .textFieldStyle(.roundedBorder).lineLimit(isLink ? 1...1 : 3...6)
        if let error = model.error { Text(error).font(.caption).foregroundStyle(.orange) }
        HStack {
          Spacer()
          Button("取消") { modal = nil; model.error = nil }.keyboardShortcut(.cancelAction)
          Button("保存") {
            if isLink, let address { modal = nil; model.saveWebImage(address) }
            else if !isLink, model.addText(draft) { modal = nil }
          }
          .keyboardShortcut(.defaultAction)
          .disabled(isLink ? address == nil : draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
      .padding(22).frame(width: 400)
    }
  }
}

enum LibraryStyle {
  static let chrome = Color(red: 0.131, green: 0.132, blue: 0.153)
  static let canvas = Color(red: 0.094, green: 0.096, blue: 0.112)
  static let card = Color(red: 0.152, green: 0.155, blue: 0.183)
  static let accent = Color(red: 0.74, green: 0.66, blue: 0.99)
  static let stroke = Color.white.opacity(0.10)
}

extension ShelfGalleryCategory {
  fileprivate var librarySymbol: String {
    switch self {
    case .all: "square.grid.2x2"
    case .images: "photo.on.rectangle"
    case .links: "link"
    case .notes: "text.alignleft"
    case .files: "doc"
    }
  }
}
