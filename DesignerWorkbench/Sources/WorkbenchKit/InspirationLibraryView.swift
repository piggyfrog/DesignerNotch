import AppKit
import IslandCore
import SwiftUI

@MainActor struct InspirationLibraryView: View {
  @ObservedObject var model: WorkbenchModel
  @ObservedObject var prompts: ImagePromptCoordinator
  @ObservedObject var folders: InspirationFolders
  @ObservedObject var management: LibraryManagement

  @State private var section = Section.category(.all)
  @State private var listings = LibraryGalleryListing.Cache()
  @State private var selectedID: UUID?
  @State private var query = ""
  @State private var order = Order.newest
  @State private var thumbnailWidth = LibraryGallerySizing.defaultWidth
  @State private var showsInspector = true
  @State private var modal: Modal?
  @State private var draft = ""
  @State private var removing: ShelfItem?
  @State private var removingFolder: InspirationFolder?
  @State private var ratios: [String: CGFloat] = [:]
  @FocusState private var searchFocused: Bool

  private let sidebarWidth: CGFloat = 172
  private let inspectorWidth: CGFloat = 252
  private let toolbarHeight: CGFloat = 32

  private typealias Section = LibraryGalleryListing.Section
  private typealias Order = LibraryGalleryListing.Order

  private enum Modal: Hashable, Identifiable {
    case link, videoLink, note, preview(UUID), photoStudio(UUID), video(UUID, editing: Bool), tags(UUID)
    case convertFormat(UUID), removeBackground(UUID)
    case folderEditor(UUID?), folderReview(UUID), recentlyDeleted
    var id: Self { self }
  }

  private var currentFolder: InspirationFolder? {
    guard case .folder(let id) = section else { return nil }
    return folders.folder(id)
  }

  var body: some View {
    let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let listing = listings.listing(for: .init(
      items: model.items, pinnedIDs: Set(model.pinnedImages.map(\.id)), assignments: folders.assignments,
      presentation: .window(section, order), search: search,
      tags: search.isEmpty ? [:] : prompts.imageTags,
      descriptions: search.isEmpty ? [:] : prompts.savedImageDescriptions, revision: model.assetRevision))
    let selected = listing.visible.first { $0.id == selectedID }
    let request = listing.aspectRequest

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
        sidebar(counts: listing.counts, pinned: listing.pinnedCount, folderCounts: listing.folderCounts)
          .frame(width: sidebarWidth)
        LibraryStyle.divider
        VStack(spacing: 0) {
          if let currentFolder {
            folderControls(currentFolder)
            LibraryStyle.divider
          }
          gallery(listing)
        }
        .modifier(LibraryGalleryFooter(count: listing.visible.count, activity: galleryActivity,
          remaining: model.pendingImports, cancelImports: model.cancelPendingImports,
          thumbnailWidth: $thumbnailWidth))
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
    .onChange(of: listing.visibleIDs, initial: true) { _, ids in
      if selectedID.map(ids.contains) != true { selectedID = ids.first }
    }
    .task(id: request) {
      if let loaded = await request.load(from: model.store), !Task.isCancelled { ratios = loaded }
    }
    .sheet(item: $modal) { sheet($0) }
    .sheet(isPresented: $management.showing) {
      LibraryManagementView(management: management) { management.showing = false }
    }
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
    .alert("移入最近删除？", isPresented: Binding(
      get: { removing != nil }, set: { if !$0 { removing = nil } }),
      presenting: removing
    ) { item in
      Button("移入最近删除") {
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
      Text("「\(folder.name)」中的素材将留在全部素材中。")
    }
  }

  private var toolbar: some View {
    HStack(spacing: 0) {
      importControls
        .padding(.horizontal, LibraryStyle.sidebarInset)
        .frame(width: sidebarWidth)
      // Match both divider widths at either backing scale, even with details hidden.
      LibraryStyle.divider.hidden()
      search
        .padding(.horizontal, LibraryGallerySizing.padding)
      LibraryStyle.divider.hidden()
      HStack(spacing: 0) {
        Menu {
          Button("资料库管理…") { management.showing = true }
          packageActions(includeExport: true)
          Divider()
          Button("最近删除…") { modal = .recentlyDeleted }
        } label: {
          Image(systemName: "gearshape").frame(width: toolbarHeight, height: toolbarHeight)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .frame(width: toolbarHeight, height: toolbarHeight)
        .help("资料库管理").accessibilityLabel("资料库管理")
        Menu {
          Picker("排序", selection: $order) {
            ForEach(Order.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }
        } label: {
          Label(order.rawValue, systemImage: "arrow.up.arrow.down")
            .font(.subheadline.weight(.medium))
        }
        .menuStyle(.borderlessButton).fixedSize()
        .frame(maxWidth: .infinity)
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
      .padding(.horizontal, LibraryStyle.inspectorInset)
      .frame(width: inspectorWidth)
    }
    .frame(height: 48)
    .background(LibraryStyle.chrome)
  }

  @ViewBuilder private func packageActions(includeExport: Bool) -> some View {
    let reason = management.unavailableReason
    if let reason { Text("文件包操作暂不可用 · \(reason)") }
    Group {
      if includeExport {
        Button("打包导出灵感库…") { management.choosePackageDestination() }
          .help(reason ?? LibraryManagement.packageHelp)
          .accessibilityHint(reason ?? LibraryManagement.packageHelp)
      }
      Button("导入 Eagle 文件包…") { management.chooseEaglePackage() }
      if !includeExport {
        Button("导入设计岛文件包…") { management.chooseRestoreBackup(packagesOnly: true) }
      }
    }
    .disabled(reason != nil)
  }

  private var importControls: some View {
    HStack(spacing: 0) {
      Button { model.chooseFiles() } label: {
        Label("导入素材…", systemImage: "plus").lineLimit(1).frame(maxWidth: .infinity)
      }
      .buttonStyle(LibraryButtonStyle(emphasis: .primary, height: toolbarHeight, padding: 10, cornerRadius: 0))
      .keyboardShortcut("o")
      .help("从本机导入素材")
      Rectangle().fill(LibraryStyle.canvas.opacity(0.20))
        .frame(width: 1, height: toolbarHeight).accessibilityHidden(true)
      Menu {
        Button("粘贴图片") { model.pasteIntoInspiration() }
          .keyboardShortcut("v", modifiers: [.command, .shift])
        Button("从图片网址保存…") { draft = ""; modal = .link }
          .disabled(model.webImportUnavailableReason(video: false) != nil)
        Button("从视频网址导入…") { draft = ""; modal = .videoLink }
          .disabled(model.webImportUnavailableReason(video: true) != nil)
        Divider()
        packageActions(includeExport: false)
        Divider()
        Button("添加文本…") { draft = ""; modal = .note }
        Button(model.screenshotAction.rawValue) { model.screenshot(revealShelf: false) }
          .disabled(model.capturing || model.sampling)
      } label: {
        Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
          .frame(width: 28, height: toolbarHeight)
      }
      .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
      .frame(width: 30, height: toolbarHeight)
      .help("导入方式").accessibilityLabel("导入方式")
    }
    .fixedSize(horizontal: false, vertical: true)
    .background(LibraryStyle.selection.opacity(model.mayWrite ? 1 : 0.42))
    .clipShape(RoundedRectangle(cornerRadius: LibraryStyle.corner))
    .disabled(!model.mayWrite)
  }

  private var search: some View {
    HStack(spacing: 8) {
      Button { searchFocused = true } label: {
        Image(systemName: "magnifyingglass").foregroundStyle(LibraryStyle.muted)
      }
      .buttonStyle(.plain).keyboardShortcut("f").accessibilityLabel("聚焦搜索").help("搜索 ⌘F")
      TextField("搜索灵感", text: $query, prompt: Text(""))
        .textFieldStyle(.plain).focused($searchFocused)
        .accessibilityLabel("搜索灵感").accessibilityHint("可按名称、标签或素材描述搜索")
        .overlay(alignment: .leading) {
          if query.isEmpty {
            Text("搜索名称、标签或描述")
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
    .frame(minWidth: 210, idealWidth: 400, maxWidth: .infinity)
    .frame(height: toolbarHeight)
    .libraryField(focused: searchFocused)
  }

  private func sidebar(counts: [ShelfGalleryCategory: Int], pinned: Int, folderCounts: [UUID: Int]) -> some View {
    WorkbenchScrollView(surface: LibraryStyle.panel, inset: LibraryStyle.sidebarInset, reach: 9) {
      LazyVStack(alignment: .leading, spacing: 3) {
        sidebarRow("全部素材", icon: "square.grid.2x2.fill", count: counts.values.reduce(0, +),
          target: .category(.all))
        sidebarRow("已固定", icon: "pin.fill", count: pinned, target: .pinned)
        LibraryStyle.divider.padding(.horizontal, 8).padding(.vertical, 6)
        ForEach(ShelfGalleryCategory.visibleCategories.dropFirst(), id: \.self) { category in
          sidebarRow(category.title, icon: category.librarySymbol, count: counts[category] ?? 0,
            target: .category(category))
        }
        sidebarButton("最近删除", icon: "trash", count: model.deletedItems.count, active: false) {
          modal = .recentlyDeleted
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
      .padding(.horizontal, LibraryStyle.sidebarInset)
      .padding(.top, LibraryGallerySizing.padding)
      .padding(.bottom, 12)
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
        WorkbenchFittingText(folder.name).font(.headline).accessibilityAddTraits(.isHeader)
        if folder.description.isEmpty {
          Button("添加文件夹描述") { modal = .folderEditor(folder.id) }
            .buttonStyle(.link).disabled(!folders.canEdit)
        } else {
          WorkbenchFittingText(folder.description, lines: 2, truncation: .tail)
            .foregroundStyle(LibraryStyle.muted)
        }
      }
      Spacer(minLength: 4)
      HStack(spacing: 4) {
        Button("走查图库…", systemImage: reviewSymbol) { modal = .folderReview(folder.id) }
          .buttonStyle(LibraryButtonStyle(emphasis: .selected, height: 30)).fixedSize()
          .disabled(folder.description.isEmpty)
          .help(folder.description.isEmpty ? "添加文件夹描述后即可走查" : "按文件夹描述查找匹配图片")
        Menu { folderMenu(folder) } label: {
          Image(systemName: "ellipsis").frame(width: 30, height: 30)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("文件夹选项").accessibilityLabel("文件夹选项")
      }
    }
    .font(.caption).padding(.horizontal, LibraryGallerySizing.padding).padding(.vertical, 11)
    .background(LibraryStyle.panel)
  }

  @ViewBuilder private func folderMenu(_ folder: InspirationFolder) -> some View {
    Button("编辑文件夹…") { modal = .folderEditor(folder.id) }.disabled(!folders.canEdit)
    Button("移除文件夹…", role: .destructive) { removingFolder = folder }.disabled(!folders.canEdit)
  }

  private func sidebarRow(_ title: String, icon: String, count: Int, target: Section) -> some View {
    sidebarButton(title, icon: icon, count: count, active: section == target) {
      section = target
    }
  }

  private func sidebarButton(
    _ title: String, icon: String, count: Int, active: Bool, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      HStack(spacing: 9) {
        Image(systemName: icon).frame(width: 16)
          .foregroundStyle(active ? LibraryStyle.accent : LibraryStyle.muted)
          .accessibilityHidden(true)
        WorkbenchFittingText(title, truncation: .tail)
          .foregroundStyle(active ? LibraryStyle.accent : LibraryStyle.text)
          .frame(maxWidth: .infinity, alignment: .leading)
        Text(count, format: .number).font(.caption.monospacedDigit())
          .fixedSize()
          .foregroundStyle(active ? LibraryStyle.accent : LibraryStyle.muted).accessibilityHidden(true)
      }
      .padding(.horizontal, 8)
    }
    .buttonStyle(LibraryButtonStyle(emphasis: active ? .selected : .quiet, height: 30, padding: 0))
    .accessibilityLabel(title)
    .accessibilityValue(Text(count, format: .number))
    .accessibilityAddTraits(active ? .isSelected : [])
  }

  private func gallery(_ listing: LibraryGalleryListing) -> some View {
    GeometryReader { geometry in
      let items = listing.visible
      if items.isEmpty {
        emptyGallery(hasAssets: !listing.counts.isEmpty)
      } else {
        let aspects = listing.aspects(using: ratios)
        let spacing = LibraryGallerySizing.spacing
        let plan = LibraryGallerySizing(viewport: geometry.size.width).layout(aspects, preferred: thumbnailWidth)
        WorkbenchScrollView(surface: LibraryStyle.canvas, inset: LibraryGallerySizing.padding) {
          HStack(alignment: .top, spacing: spacing) {
            ForEach(plan.columns.indices, id: \.self) { column in
              LazyVStack(spacing: spacing) {
                ForEach(plan.tiles(in: column, items: items)) { tile in
                  card(tile.item, file: model.displayURL(for: tile.item), height: tile.mediaHeight)
                }
              }
              .frame(width: plan.columnWidth)
            }
          }
          .padding(LibraryGallerySizing.padding)
        }
      }
    }
    .modifier(LibraryGalleryDropTarget(model: model))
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
    let issue = LibraryMediaIssue.check(file, kind: kind)
    let selected = selectedID == item.id
    let pinned = model.isPinned(item.id)
    let showsCaptionOnHover = kind == .images || kind == .videos
    let shape = RoundedRectangle(cornerRadius: LibraryStyle.cardCorner)
    let content = ZStack {
      LibraryStyle.well
      if let issue {
        UnavailableGalleryThumbnail(kind: kind, help: issue.help)
      } else if kind == .images {
        GalleryThumbnail(file: file, revision: model.assetRevision)
      } else if kind == .videos {
        LibraryVideoPoster(file: file, revision: model.assetRevision, cropsToFill: true)
      } else {
        Image(systemName: kind.librarySymbol).font(.system(size: 23)).foregroundStyle(LibraryStyle.muted)
      }
    }
    .frame(height: height)
    .shelfCardCaption(onHoverOnly: showsCaptionOnHover, height: 32,
      imageHeight: kind == .images ? height : nil) {
      HStack(spacing: 5) {
        WorkbenchFittingText(item.title).frame(maxWidth: .infinity, alignment: .leading)
        if item.onlineImage != nil {
          Image(systemName: "link").font(.system(size: 10)).accessibilityLabel("在线收藏")
        }
        if pinned {
          Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(LibraryStyle.accent)
        }
      }
      .font(.caption.weight(.medium))
      .padding(.horizontal, 10)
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
    .accessibilityValue(issue?.help ?? "")
    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction { selectedID = item.id }
    .accessibilityAction(named: Text(issue == nil ? "预览" : "查看详情")) { open(item) }
    .contextMenu {
      if let issue {
        Text(issue.help)
        Divider()
      }
      Group {
        if kind == .videos {
          Button("预览视频") { open(item) }
          Button("裁剪视频…") { open(item, editVideo: true) }
        } else {
          Button(kind == .images ? "预览图片" : "打开") { open(item) }
        }
        if kind == .images {
          Button("复制图片") { model.copyImage(item) }
            .disabled(model.downloadingOriginals.contains(item.id))
          if item.onlineImage != nil {
            Button("保存原图到本地") { model.withLocalOriginal(item) }
              .disabled(!model.mayWrite || model.downloadingOriginals.contains(item.id))
          }
        }
        if kind.supportsTags {
          Button("转换格式…") { model.withLocalOriginal(item) { modal = .convertFormat($0.id) } }.disabled(!model.mayWrite)
        }
        if kind == .images {
          Button("编辑图片…") { editPhoto(item) }
          Button("去除背景…") { model.withLocalOriginal(item) { modal = .removeBackground($0.id) } }
        }
      }
      .disabled(issue != nil)
      if kind == .images {
        let pinIssue = model.pinActionUnavailableReason(for: item.id, imageIssue: issue?.help)
        Button(pinned ? "取消固定" : model.pinBarFull ? "固定到图钉栏（已满）" : "固定到图钉栏") {
          if pinned { model.unpin(item.id) } else { model.pin(item) }
        }.disabled(pinIssue != nil)
      }
      if kind.supportsTags {
        Button("编辑标签…") { modal = .tags(item.id) }.disabled(!prompts.mayEditTags || file == nil)
      }
      if kind.supportsTags && !folders.folders.isEmpty {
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
      if file != nil {
        Button("导出副本…") { model.export(item, move: false) }
          .disabled(model.exportUnavailableReason(for: item) != nil)
      }
      Divider()
      Button("移入最近删除…", role: .destructive) { removing = item }
        .disabled(!model.mayWrite || (item.filename != nil && file == nil))
    }
    return Group {
      if let file, issue != .unreadable {
        content.onDrag { ShelfDragProvider.make(item: item, file: file, pipeline: model.onlineImages) }
      }
      else { content }
    }
  }

  private var galleryActivity: String? {
    if model.capturing { return "截图中" }
    return prompts.isBusy && prompts.job != .download ? "分析素材中" : nil
  }

  private func open(_ item: ShelfItem, editVideo: Bool = false) {
    let kind = ShelfGalleryCategory.kind(of: item)
    if LibraryMediaIssue.check(model.displayURL(for: item), kind: kind) != nil {
      selectedID = item.id
      showsInspector = true
      return
    }
    switch kind {
    case .images:
      modal = .preview(item.id)
    case .videos:
      modal = .video(item.id, editing: editVideo)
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
    if model.displayURL(for: item) != nil {
      model.withLocalOriginal(item) { modal = .photoStudio($0.id) }
    }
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
        ImageKeywordEditor(item: item, model: model, file: model.displayURL(for: item), revision: model.assetRevision,
          tags: prompts.imageTags[item.id]) { tags, expected in
          try prompts.saveEditedTags(tags, for: id, expected: expected)
        }
      }
    case .recentlyDeleted:
      LibraryRecentlyDeletedView(model: model) { modal = nil }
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
    case .link, .videoLink:
      WebMediaImportSheet(model: model, draft: $draft, video: mode == .videoLink) { started in
        if started, mode == .videoLink {
          section = .category(.videos)
          query = ""
        }
        modal = nil
      }
    case .note:
      VStack(alignment: .leading, spacing: 14) {
        Text("添加文本").font(.title3.weight(.semibold))
        TextField("文本", text: $draft, axis: .vertical)
          .textFieldStyle(.roundedBorder).lineLimit(3...6)
        if let error = model.error { Text(error).font(.caption).foregroundStyle(.orange) }
        HStack {
          Spacer()
          Button("取消") { modal = nil; model.error = nil }.keyboardShortcut(.cancelAction)
          Button("保存") { if model.addText(draft) { modal = nil } }
            .keyboardShortcut(.defaultAction)
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
      .padding(22).frame(width: 400)
      .background(LibraryStyle.chrome)
    }
  }
}

// Keep pointer-only updates local so they do not re-filter, sort or resolve files for the library.
private struct LibraryGalleryFooter: ViewModifier {
  let count: Int
  let activity: String?
  let remaining: Int
  let cancelImports: () -> Void
  @Binding var thumbnailWidth: Double
  @State private var hovering = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func body(content: Content) -> some View {
    VStack(spacing: 0) {
      content
      LibraryStyle.divider
      GeometryReader { proxy in
        HStack(spacing: 8) {
          Text("\(count) 项素材").monospacedDigit()
            .opacity(hovering ? 1 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
            .accessibilityHidden(!hovering)
          if remaining > 0 {
            LibraryImportProgress(remaining: remaining, compact: true, cancel: cancelImports)
          } else if let activity {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text(activity)
          }
          Spacer(minLength: 0)
          LibraryThumbnailSlider(sizing: LibraryGallerySizing(viewport: proxy.size.width),
            preferred: $thumbnailWidth)
        }
        .font(.caption).foregroundStyle(LibraryStyle.muted)
        .padding(.horizontal, LibraryGallerySizing.padding).frame(height: 30)
      }
      .frame(height: 30)
      .background(LibraryStyle.panel)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onHover { hovering = $0 }
    .onDisappear { hovering = false }
  }
}

struct LibraryThumbnailSlider: View {
  let sizing: LibraryGallerySizing
  @Binding var preferred: Double
  @State private var hovering = false
  @State private var adjusting = false
  var position: Binding<Double> {
    let range = sizing.range
    return Binding<Double>(
      get: { Double(range.upperBound - sizing.columns(preferred: preferred).count) },
      set: { position in
        guard (0...Double(range.upperBound - range.lowerBound)).contains(position) else { return }
        let count = range.upperBound - Int(position.rounded())
        if count != sizing.columns(preferred: preferred).count {
          preferred = sizing.preferredWidth(for: count)
        }
      })
  }
  var body: some View {
    let columns = sizing.columns(preferred: preferred)
    let range = sizing.range
    let steps = range.upperBound - range.lowerBound
    let detail = "\(columns.count) 列，每列宽 \(Int(columns.width.rounded())) 点"
    HStack(spacing: 6) {
      Group {
        if hovering || adjusting {
          Text("\(columns.count) 列").monospacedDigit().foregroundStyle(LibraryStyle.text)
        } else {
          Image(systemName: "square.grid.2x2")
        }
      }
      .frame(width: 32, alignment: .trailing).accessibilityHidden(true)
      Slider(value: position, in: 0...Double(max(1, steps)), step: 1, onEditingChanged: { adjusting = $0 })
        .controlSize(.small).frame(width: 100)
        .disabled(steps == 0)
        .opacity(steps == 0 ? 0.50 : 1)
        .accessibilityLabel("缩略图大小").accessibilityValue(detail)
    }
    .frame(height: 26).contentShape(Rectangle())
    .help(steps == 0 ? "当前窗口宽度下仅能显示 \(columns.count) 列" : "缩略图大小 · \(detail)")
    .onHover { hovering = $0 }
    .onDisappear { hovering = false; adjusting = false }
  }
}

private struct LibraryGalleryDropTarget: ViewModifier {
  let model: WorkbenchModel
  @State private var targeted = false

  func body(content: Content) -> some View {
    content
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
      .onDisappear { targeted = false }
  }
}

extension ShelfGalleryCategory {
  var librarySymbol: String {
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
