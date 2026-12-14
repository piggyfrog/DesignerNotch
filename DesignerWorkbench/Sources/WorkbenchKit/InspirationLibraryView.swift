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

  private let sidebarWidth: CGFloat = 172
  private let inspectorWidth: CGFloat = 252
  private let toolbarHeight: CGFloat = 32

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
    case link, videoLink, note, preview(UUID), photoStudio(UUID), video(UUID, editing: Bool), tags(UUID)
    case convertFormat(UUID), removeBackground(UUID)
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
      LibraryStyle.divider
      if prompts.showsModelInstallation {
        PromptModelInstallationView(coordinator: prompts)
          .padding(.horizontal, 16).padding(.vertical, 6)
          .background(LibraryStyle.panel)
        LibraryStyle.divider
      }
      HStack(spacing: 0) {
        sidebar(counts: counts, pinned: assets.filter { pinnedIDs.contains($0.id) }.count,
          folderCounts: folderCounts)
          .frame(width: sidebarWidth)
        LibraryStyle.divider
        VStack(spacing: 0) {
          if let currentFolder {
            folderControls(currentFolder)
            LibraryStyle.divider
          }
          gallery(visible, hasAssets: !assets.isEmpty)
          LibraryStyle.divider
          footer(visible.count)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onHover { hoveringGallery = $0 }
        if showsInspector {
          LibraryStyle.divider
          if let selected {
            InspirationLibraryInspector(
              item: selected, model: model, prompts: prompts,
              preview: { open(selected) }, editPhoto: { editPhoto(selected) },
              editVideo: { open(selected, editVideo: true) },
              editTags: { modal = .tags(selected.id) },
              filter: { section = .category(.all); query = $0 })
              .id(selected.id)
              .frame(width: inspectorWidth)
          } else {
            LibraryEmptyState(title: "未选择素材", symbol: "sidebar.right")
              .frame(width: inspectorWidth)
              .background(LibraryStyle.panel)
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
    HStack(spacing: 14) {
      importControls.frame(width: sidebarWidth - 14, alignment: .leading)
      search
      Spacer(minLength: 0)
      HStack(spacing: 5) {
        Menu {
          Picker("排序", selection: $order) {
            ForEach(Order.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }
        } label: {
          Label(order.rawValue, systemImage: "arrow.up.arrow.down")
            .font(.subheadline.weight(.medium))
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help("排序").accessibilityLabel("排序").accessibilityValue(order.rawValue)
        Button {
          showsInspector.toggle()
        } label: {
          Image(systemName: "sidebar.right")
        }
        .buttonStyle(LibraryButtonStyle(
          emphasis: showsInspector ? .selected : .quiet, height: toolbarHeight, padding: 0))
        .help(showsInspector ? "隐藏详情" : "显示详情")
        .accessibilityLabel(showsInspector ? "隐藏详情" : "显示详情")
      }
    }
    .padding(.horizontal, 18)
    .frame(height: 48)
    .background(LibraryStyle.chrome)
  }

  private var importControls: some View {
    HStack(spacing: 0) {
      Button("导入素材…", systemImage: "plus") { model.chooseFiles() }
        .buttonStyle(LibraryButtonStyle(emphasis: .primary, height: toolbarHeight, padding: 10, cornerRadius: 0))
        .keyboardShortcut("o")
        .help("从本机导入素材")
      Rectangle().fill(LibraryStyle.canvas.opacity(0.20))
        .frame(width: 1, height: toolbarHeight).accessibilityHidden(true)
      Menu {
        Button("粘贴图片") { model.pasteIntoInspiration() }
          .keyboardShortcut("v", modifiers: [.command, .shift])
        Button("从图片网址保存…") { draft = ""; modal = .link }
          .disabled(!model.webImageImports.isEmpty)
        Button("从视频网址导入…") { draft = ""; modal = .videoLink }
          .disabled(!model.webVideoImports.isEmpty)
        Button("添加文本…") { draft = ""; modal = .note }
        Button("区域截图") { model.screenshot(revealShelf: false) }
          .disabled(model.capturing || model.sampling)
      } label: {
        Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
          .frame(width: 28, height: toolbarHeight)
      }
      .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
      .frame(width: 30, height: toolbarHeight)
      .help("导入方式").accessibilityLabel("导入方式")
    }
    .fixedSize()
    .background(LibraryStyle.selection.opacity(model.mayWrite ? 1 : 0.42))
    .clipShape(RoundedRectangle(cornerRadius: LibraryStyle.corner))
    .disabled(!model.mayWrite)
  }

  private var search: some View {
    HStack(spacing: 8) {
      Button { searchFocused = true } label: {
        Image(systemName: "magnifyingglass").foregroundStyle(LibraryStyle.muted)
      }
      .buttonStyle(.plain).keyboardShortcut("f").accessibilityLabel("聚焦搜索")
      TextField("搜索灵感", text: $query, prompt: Text(""))
        .textFieldStyle(.plain).focused($searchFocused)
        .accessibilityLabel("搜索灵感").accessibilityHint("可按名称、标签或图片描述搜索")
        .overlay(alignment: .leading) {
          if query.isEmpty {
            Text("搜索名称、标签或图片描述")
              .foregroundStyle(LibraryStyle.muted).lineLimit(1)
              .allowsHitTesting(false).accessibilityHidden(true)
          }
        }
      if !query.isEmpty {
        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
          .buttonStyle(.plain).foregroundStyle(LibraryStyle.muted)
          .help("清除搜索").accessibilityLabel("清除搜索")
      }
    }
    .font(.subheadline)
    .padding(.horizontal, 11)
    .frame(minWidth: 210, idealWidth: 400, maxWidth: 460)
    .frame(height: toolbarHeight)
    .libraryField(focused: searchFocused)
  }

  private func sidebar(counts: [ShelfGalleryCategory: Int], pinned: Int, folderCounts: [UUID: Int]) -> some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 3) {
        sidebarRow("全部素材", icon: "square.grid.2x2.fill", count: counts.values.reduce(0, +),
          target: .category(.all))
        sidebarRow("已固定", icon: "pin.fill", count: pinned, target: .pinned)
        LibraryStyle.divider.padding(.horizontal, 8).padding(.vertical, 6)
        ForEach(ShelfGalleryCategory.visibleCategories.dropFirst(), id: \.self) { category in
          sidebarRow(category.title, icon: category.librarySymbol, count: counts[category] ?? 0,
            target: .category(category))
        }
        HStack {
          Text("文件夹").font(.caption.weight(.semibold)).foregroundStyle(LibraryStyle.muted)
            .accessibilityAddTraits(.isHeader)
          Spacer()
          Button("新建文件夹", systemImage: "plus") { modal = .folderEditor(nil) }
          .labelStyle(.iconOnly)
          .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 26, padding: 0))
          .help("新建文件夹").accessibilityLabel("新建文件夹")
          .disabled(!folders.canEdit)
        }
        .padding(.leading, 8).padding(.top, 11)
        if !folders.readable {
          Text("无法读取文件夹").font(.caption).foregroundStyle(.secondary).padding(.leading, 8)
        }
        ForEach(folders.folders) { folder in
          sidebarRow(folder.name, icon: section == .folder(folder.id) ? "folder.fill" : "folder",
            count: folderCounts[folder.id] ?? 0,
            target: .folder(folder.id))
          .contextMenu { folderMenu(folder) }
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 12)
    }
    .frame(maxHeight: .infinity)
    .background(LibraryStyle.panel)
  }

  private func folderControls(_ folder: InspirationFolder) -> some View {
    let reviewSymbol: String
    if #available(macOS 15.1, *) {
      reviewSymbol = "photo.badge.magnifyingglass"
    } else {
      reviewSymbol = WorkbenchSymbol.search.rawValue
    }
    return HStack(spacing: 10) {
      Image(systemName: "folder.fill")
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(LibraryStyle.accent)
        .frame(width: 34, height: 34)
        .background(LibraryStyle.selection, in: RoundedRectangle(cornerRadius: LibraryStyle.corner))
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        Text(folder.name).font(.headline).lineLimit(1).accessibilityAddTraits(.isHeader)
        if folder.description.isEmpty {
          Button("添加文件夹描述") { modal = .folderEditor(folder.id) }
            .buttonStyle(.link).disabled(!folders.canEdit)
        } else {
          Text(folder.description).foregroundStyle(LibraryStyle.muted).lineLimit(2).help(folder.description)
        }
      }
      Spacer(minLength: 4)
      HStack(spacing: 4) {
        Button("走查图库…", systemImage: reviewSymbol) { modal = .folderReview(folder.id) }
          .buttonStyle(LibraryButtonStyle(emphasis: .selected, height: 30)).fixedSize()
          .disabled(folder.description.isEmpty)
        Menu { folderMenu(folder) } label: {
          Image(systemName: "ellipsis").frame(width: 30, height: 30)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("文件夹选项").accessibilityLabel("文件夹选项")
      }
    }
    .font(.caption).padding(.horizontal, 18).padding(.vertical, 11)
    .background(LibraryStyle.panel)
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
      HStack(spacing: 9) {
        Image(systemName: icon).frame(width: 16)
          .foregroundStyle(active ? LibraryStyle.accent : LibraryStyle.muted)
          .accessibilityHidden(true)
        Text(title).lineLimit(1)
          .foregroundStyle(active ? LibraryStyle.accent : LibraryStyle.text)
        Spacer(minLength: 3)
        Text(count, format: .number).font(.caption.monospacedDigit())
          .foregroundStyle(active ? LibraryStyle.accent : LibraryStyle.muted).accessibilityHidden(true)
      }
      .padding(.horizontal, 8)
    }
    .buttonStyle(LibraryButtonStyle(emphasis: active ? .selected : .quiet, height: 30, padding: 0))
    .accessibilityLabel(title)
    .accessibilityValue(Text(count, format: .number))
    .accessibilityAddTraits(active ? .isSelected : [])
  }

  private func gallery(_ items: [ShelfItem], hasAssets: Bool) -> some View {
    GeometryReader { geometry in
      if items.isEmpty {
        emptyGallery(hasAssets: hasAssets)
      } else {
        let files = items.map { model.url(for: $0) }
        let aspects: [CGFloat?] = items.indices.map { index in
          switch ShelfGalleryCategory.kind(of: items[index]) {
          case .images: files[index].flatMap { ratios[$0] } ?? 1
          case .videos: 16.0 / 9
          default: nil
          }
        }
        let spacing: CGFloat = 12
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
    .overlay {
      if targeted {
        RoundedRectangle(cornerRadius: LibraryStyle.cardCorner)
          .strokeBorder(LibraryStyle.accent, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
          .padding(5).allowsHitTesting(false)
      }
    }
  }

  @ViewBuilder private func emptyGallery(hasAssets: Bool) -> some View {
    if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      LibraryEmptyState(title: "未找到匹配的素材", symbol: "magnifyingglass")
    } else {
      switch section {
      case .folder:
        LibraryEmptyState(title: "文件夹为空", symbol: "folder")
      case .pinned:
        LibraryEmptyState(title: "暂无固定素材", symbol: "pin")
      case .category(.all) where !hasAssets:
        LibraryEmptyState(title: "灵感库为空", symbol: "photo.on.rectangle", detail: "拖入图片或使用导入按钮")
      default:
        LibraryEmptyState(title: "暂无素材", symbol: "square.grid.2x2")
      }
    }
  }

  private func card(_ item: ShelfItem, file: URL?, height: CGFloat) -> some View {
    let kind = ShelfGalleryCategory.kind(of: item)
    let selected = selectedID == item.id
    let pinned = model.isPinned(item.id)
    let showsCaptionOnHover = kind == .images || kind == .videos
    let shape = RoundedRectangle(cornerRadius: LibraryStyle.cardCorner)
    let content = ZStack {
      LibraryStyle.well
      if kind == .images {
        GalleryThumbnail(file: file, revision: model.assetRevision)
      } else if kind == .videos {
        LibraryVideoPoster(file: file, revision: model.assetRevision, cropsToFill: true)
      } else {
        Image(systemName: kind.librarySymbol).font(.system(size: 23)).foregroundStyle(LibraryStyle.muted)
      }
    }
    .frame(height: height)
    .shelfCardCaption(onHoverOnly: showsCaptionOnHover) {
      HStack(spacing: 5) {
        Text(item.title).lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 0)
        if pinned {
          Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(LibraryStyle.accent)
        }
      }
      .font(.caption.weight(.medium))
      .padding(.horizontal, 10).frame(height: 32)
      .background(showsCaptionOnHover ? .clear : selected ? LibraryStyle.selection : LibraryStyle.card)
    }
    .clipShape(shape)
    .overlay(shape.strokeBorder(selected ? LibraryStyle.accent : LibraryStyle.stroke,
      lineWidth: selected ? 2 : 1).allowsHitTesting(false))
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
      if kind == .videos {
        Button("预览视频") { open(item) }
        Button("裁剪视频…") { open(item, editVideo: true) }
      } else {
        Button(kind == .images ? "预览图片" : "打开") { open(item) }
      }
      if kind == .images {
        Button("复制图片") { model.copyImage(item) }.disabled(file == nil)
      }
      if kind == .images || kind == .videos {
        Button("转换格式…") { modal = .convertFormat(item.id) }
          .disabled(file == nil || !model.mayWrite)
      }
      if kind == .images {
        Button("编辑图片…") { editPhoto(item) }.disabled(file == nil)
        Button("去除背景…") { modal = .removeBackground(item.id) }.disabled(file == nil)
        Button(pinned ? "取消固定" : "固定到图钉栏") {
          if pinned { model.unpin(item.id) } else { model.pin(item) }
        }.disabled(!model.mayWrite || !model.canPin(item))
      }
      if kind.supportsTags {
        Button("编辑标签…") { modal = .tags(item.id) }.disabled(!prompts.mayEditTags || file == nil)
      }
      if kind == .images && !folders.folders.isEmpty {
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
        .accessibilityHidden(!hoveringGallery)
      if model.pendingImports > 0 || (prompts.isBusy && prompts.job != .download) || model.capturing {
        ProgressView().controlSize(.small)
        Text(model.pendingImports > 0 ? "导入中" : model.capturing ? "截图中" : "分析素材中")
      }
      Spacer(minLength: 0)
      Image(systemName: "square.grid.2x2").accessibilityHidden(true)
      Slider(value: $thumbnailWidth, in: 110...230, step: 15)
        .controlSize(.small).frame(width: 100)
        .accessibilityLabel("缩略图大小")
    }
    .font(.caption).foregroundStyle(LibraryStyle.muted)
    .padding(.horizontal, 16).frame(height: 30)
    .background(LibraryStyle.panel)
  }

  private func open(_ item: ShelfItem, editVideo: Bool = false) {
    switch ShelfGalleryCategory.kind(of: item) {
    case .images:
      modal = .preview(item.id)
    case .videos:
      if model.url(for: item) != nil { modal = .video(item.id, editing: editVideo) }
      else { model.error = "找不到视频文件。" }
    default:
      if let url = model.url(for: item) { model.open(url) }
      else { showsInspector = true }
    }
  }

  private func move(_ item: ShelfItem, into folder: InspirationFolder?) {
    do { try folders.move([item.id], into: folder) }
    catch { model.error = error.localizedDescription }
  }

  private func editPhoto(_ item: ShelfItem) {
    if model.url(for: item) != nil { modal = .photoStudio(item.id) }
    else { model.error = "找不到图片文件。" }
  }

  @ViewBuilder private func sheet(_ mode: Modal) -> some View {
    switch mode {
    case .preview(let id):
      if let item = model.items.first(where: { $0.id == id }) {
        PinnedImagePreview(model: model, prompts: prompts, item: item, dismissPreview: { modal = nil },
          size: CGSize(width: 664, height: 470))
      }
    case .photoStudio(let id):
      if let item = model.items.first(where: { $0.id == id }), let file = model.url(for: item) {
        PhotoStudioView(item: item, file: file, model: model) {
          modal = nil
        } didSave: { copy in
          section = .category(.images)
          query = ""
          selectedID = copy.id
          modal = nil
        }
      }
    case .removeBackground(let id):
      if let item = model.items.first(where: { $0.id == id }), let file = model.url(for: item) {
        PhotoBackgroundRemovalSheet(item: item, file: file, model: model) {
          modal = nil
        } didSave: { copy in
          section = .category(.images)
          query = ""
          selectedID = copy.id
          modal = nil
        }
      }
    case .video(let id, let editing):
      if let item = model.items.first(where: { $0.id == id }), let file = model.url(for: item) {
        LibraryVideoEditor(item: item, file: file, model: model, startsEditing: editing) {
          modal = nil
        } didSave: { clip in
          section = .category(.videos)
          query = ""
          selectedID = clip.id
          modal = nil
        }
      }
    case .convertFormat(let id):
      if let item = model.items.first(where: { $0.id == id }), let file = model.url(for: item) {
        MediaFormatConversionSheet(item: item, file: file, model: model) {
          modal = nil
        } didConvert: { converted, destination in
          if destination == .copy {
            section = .category(ShelfGalleryCategory.kind(of: converted))
          }
          query = ""
          selectedID = converted.id
          modal = nil
        }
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
    case .link, .videoLink, .note:
      let isLink = mode != .note
      let isVideo = mode == .videoLink
      let title = isVideo ? "从视频网址导入" : isLink ? "从图片网址保存" : "添加文本"
      let placeholder = isVideo ? "MP4、MOV 或 M4V 直链" : isLink ? "图片网址" : "文本"
      VStack(alignment: .leading, spacing: 14) {
        Text(title).font(.title3.weight(.semibold))
        TextField(placeholder, text: $draft, axis: isLink ? .horizontal : .vertical)
          .textFieldStyle(.roundedBorder).lineLimit(isLink ? 1...1 : 3...6)
        if let error = model.error { Text(error).font(.caption).foregroundStyle(.orange) }
        HStack {
          Spacer()
          Button("取消") { modal = nil; model.error = nil }.keyboardShortcut(.cancelAction)
          Button(isVideo ? "导入" : "保存") {
            if isVideo, let address {
              modal = nil
              section = .category(.videos)
              query = ""
              model.saveWebVideo(address)
            } else if isLink, let address { modal = nil; model.saveWebImage(address) }
            else if !isLink, model.addText(draft) { modal = nil }
          }
          .keyboardShortcut(.defaultAction)
          .disabled(isLink ? address == nil : draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
      .padding(22).frame(width: 400)
      .background(LibraryStyle.chrome)
    }
  }
}

extension ShelfGalleryCategory {
  fileprivate var librarySymbol: String {
    switch self {
    case .all: "square.grid.2x2"
    case .images: "photo.on.rectangle"
    case .videos: "film"
    case .links: "link"
    case .notes: "text.alignleft"
    case .files: "doc"
    }
  }
}
