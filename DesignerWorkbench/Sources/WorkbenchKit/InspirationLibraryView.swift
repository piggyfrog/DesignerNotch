import AppKit
import IslandCore
import SwiftUI

@MainActor struct InspirationLibraryView: View {
  @ObservedObject var model: WorkbenchModel
  @ObservedObject var prompts: ImagePromptCoordinator
  @ObservedObject var folders: InspirationFolders
  @ObservedObject var management: LibraryManagement
  var openGuide: (@MainActor (WorkbenchSession.GuideDestination) -> Void)?

  @State private var section = Section.category(.all)
  @StateObject private var listings = LibraryGalleryListing.Cache()
  @State private var selectedID: UUID?
  @State private var savedOriginalID: UUID?
  @State private var lastEdit: LibraryManualEdit?
  @State private var pendingDescriptionEdit: ImagePromptCoordinator.MetadataEdit?
  @State private var initialImport = false
  @State private var settledResults: LibraryGalleryListing.Results?
  @State private var galleryDestination: LibraryGalleryListing.Destination?
  @State private var gridFocus = LibraryGalleryKeys.Focus()
  @State private var query = ""
  @State private var requiredTag: String?
  @State private var order = Order.newest
  @State private var orderReset = 0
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
    case link, videoLink, note, preview(UUID), photoStudio(UUID), tags(UUID)
    case rename(LibraryRenameTarget)
    case generationComparison(UUID)
    case video(UUID, editing: Bool, frame: ShelfItem.VideoFrame? = nil)
    case convertFormat(UUID), removeBackground(UUID)
    case folderEditor(UUID?), folderReview(UUID), recentlyDeleted, localModel
    case existingImports([SelectedFileImports.Existing])
    case failedImports(SelectedFileImports.Receipt)
    var id: Self { self }
  }

  private var currentFolder: InspirationFolder? {
    guard case .folder(let id) = section else { return nil }
    return folders.folder(id)
  }

  private var activeTag: String? { section.supportsTagFiltering ? requiredTag : nil }
  private var presentation: LibraryGalleryListing.Presentation {
    .window(section, order, requiredTag: activeTag)
  }

  private func chooseTag(_ next: String?, keeping id: UUID?) {
    requiredTag = next
    galleryDestination = id.map {
      .init(action: .saved($0), scope: .init(presentation: .window(section, order, requiredTag: next),
        query: query.trimmingCharacters(in: .whitespacesAndNewlines)))
    }
  }

  // Keep the grid's first responder alive while reordering a user's selection.
  // An explicit filter change should still start a fresh grid.
  private struct GridIdentity: Hashable {
    let section: Section
    let tag: String?
    let query: String
    let orderReset: Int
  }

  private var sortOrder: Binding<Order> {
    Binding(get: { order }, set: { next in
      guard next != order else { return }
      let browsing = gridFocus.isBrowsing
      order = next
      // Preserve deliberate selections. With no active grid, start at the
      // top so the new first item is visible after changing the order.
      guard browsing, let selectedID else {
        orderReset += 1
        return
      }
      galleryDestination = .init(action: .reordered(selectedID),
        scope: .init(presentation: .window(section, next, requiredTag: activeTag),
          query: query.trimmingCharacters(in: .whitespacesAndNewlines)))
    })
  }

  private var searchTag: WorkbenchSearchField.TagFilter? {
    activeTag.map { value in
      .init(value: value) { chooseTag(nil, keeping: selectedID) }
    }
  }

  var body: some View {
    let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let current = LibraryGalleryListing.Input(
      items: model.items, pinnedIDs: Set(model.pinnedImages.map(\.id)), assignments: folders.assignments,
      presentation: presentation, search: search,
      tags: search.isEmpty && activeTag == nil ? [:] : prompts.imageTags,
      descriptions: search.isEmpty ? [:] : prompts.savedImageDescriptions, revision: model.assetRevision)
    let input = listings.inputForDisplay(current,
      importing: model.pendingImports > 0 && model.selectedFiles.importing && galleryDestination == nil)
    let display = listings.display(for: input)
    let listing = display.listing
    let selected = listing.visible.first { $0.id == selectedID } ?? listing.visible.first
    let savedOriginal = savedOriginalID.flatMap { model.store?.item(withID: $0) }
    let edit = lastEdit.flatMap { $0.isCurrent(in: model, prompts: prompts) ? $0 : nil }
    let request = listing.aspectRequest

    VStack(spacing: 0) {
      toolbar(input: current, display: display, hasSelection: selected != nil)
      LibraryStyle.paneDivider
      if prompts.showsModelInstallation {
        PromptModelInstallationView(coordinator: prompts, isBanner: true)
          .padding(.horizontal, 16).padding(.vertical, 6)
          .background(LibraryStyle.panel)
        LibraryStyle.paneDivider
      }
      HStack(spacing: 0) {
        sidebar(counts: listing.counts, pinned: listing.pinnedCount, online: listing.onlineCount,
          folderCounts: listing.folderCounts)
          .frame(width: sidebarWidth)
        LibraryStyle.paneDivider
        VStack(spacing: 0) {
          if let currentFolder {
            folderControls(currentFolder)
            LibraryStyle.paneDivider
          }
          gallery(listing, selected: selected, pending: display.pending)
        }
        .modifier(LibraryGalleryFooter(count: listing.visible.count, query: $query,
          excludedResults: listing.excludedResults, capturing: model.capturing, prompts: prompts,
          selections: model.selectedFiles, showImported: showImported, showExisting: showExisting,
          showFailures: { modal = .failedImports($0) }, selectedID: selected?.id,
          savedOriginal: savedOriginal,
          edit: edit, undoEdit: undoEdit,
          compare: compareGeneration, undoRegeneration: undoRegeneration,
          move: folders.lastMove, undo: undo,
          remaining: model.pendingImports, cancelImports: model.cancelPendingImports,
          thumbnailWidth: $thumbnailWidth))
        if showsInspector, let selected {
          LibraryStyle.paneDivider
          InspirationLibraryInspector(
            item: selected, query: listing.query, model: model, prompts: prompts,
            preview: { open(selected) }, editPhoto: { editPhoto(selected) },
            editVideo: { open(selected, editVideo: true) },
            previewSource: { frame in
              guard let video = model.sourceVideo(for: frame) else {
                model.error = "原视频已移除或替换，无法定位到这一帧。"
                return
              }
              // Keep the selected still, folder and search when the viewer closes.
              modal = .video(video.id, editing: false, frame: frame)
            },
            saveOriginal: { saveOriginal(selected) }, editTags: { modal = .tags(selected.id) },
            rename: { modal = .rename(.init(item: selected)) },
            compare: compareGeneration,
            activeTag: activeTag,
            filter: { chooseTag(activeTag == $0 ? nil : $0, keeping: selected.id) },
            searchAll: { requiredTag = nil; section = .category(.all); query = $0 })
            .id(selected.id)
            .frame(width: inspectorWidth)
        }
      }
    }
    .background(LibraryStyle.canvas)
    .tint(LibraryStyle.accent)
    .preferredColorScheme(.dark)
    .task(id: input) { await listings.resolve(input) }
    .onChange(of: section) { _, value in
      if !value.supportsTagFiltering { requiredTag = nil }
    }
    .onChange(of: edit?.id) { _, id in
      if id == nil { lastEdit = nil }
    }
    .onChange(of: savedOriginal?.id) { _, id in
      if id == nil { savedOriginalID = nil }
    }
    .onReceive(model.selectedFiles.$importing.dropFirst()) { active in
      if active {
        initialImport = listing.counts.isEmpty
      } else {
        defer { initialImport = false }
        guard initialImport, section == .category(.all), order == .newest, query.isEmpty, activeTag == nil,
          !searchFocused, modal == nil, !management.showing,
          let first = model.items.first(where: { ShelfGalleryCategory.kind(of: $0).isVisible })
        else { return }
        showSaved(first, in: .category(.all))
      }
    }
    .onChange(of: display.pending ? nil : listing.results, initial: true) { _, results in
      guard let results else { return }
      selectedID = results.selection(after: settledResults, current: selectedID, destination: galleryDestination)
      if let target = galleryDestination {
        if target.scope != results.scope || selectedID == nil {
          galleryDestination = nil
        } else if let id = target.itemID, id != selectedID {
          galleryDestination = nil
        }
      }
      settledResults = results
    }
    .task(id: request) {
      let loaded = await request.load(from: model.store, cache: model.galleryAspectCache,
        prioritizing: listing.visibleIDs) { page in
        if page.contains(where: { ratios[$0.key] != $0.value }) { ratios.merge(page) { _, new in new } }
      }
      if let loaded, !Task.isCancelled, ratios != loaded { ratios = loaded }
    }
    .sheet(item: $modal) { sheet($0) }
    .sheet(isPresented: $management.showing) {
      LibraryManagementView(management: management, dismiss: { management.showing = false }, reviewOnline: {
        searchFocused = false
        requiredTag = nil
        query = ""
        section = .online
      }, reviewItem: showImported)
    }
    .sheet(isPresented: prompts.descriptionPresentation(inLibraryWindow: true), onDismiss: {
      // Start the undo interval only once the user is back in the gallery.
      if let edit = pendingDescriptionEdit, prompts.matchesMetadataEdit(edit) { lastEdit = .metadata(edit) }
      pendingDescriptionEdit = nil
    }) {
      MediaDescriptionView(coordinator: prompts) { pendingDescriptionEdit = $0 }
    }
    .modifier(WorkbenchErrorAlert(model: model, enabled: modal == nil))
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

  private func toolbar(
    input: LibraryGalleryListing.Input, display: LibraryGalleryListing.Display, hasSelection: Bool
  ) -> some View {
    HStack(spacing: 0) {
      importControls
        .padding(.horizontal, LibraryStyle.sidebarInset)
        .frame(width: sidebarWidth)
      // Match both divider widths at either backing scale, even with details hidden.
      LibraryStyle.paneDivider.hidden()
      HStack(spacing: 6) {
        WorkbenchSearchField(query: $query, focused: $searchFocused, location: .library,
          pending: display.showsSearchActivity(for: query), tag: searchTag)
          .frame(minWidth: 210, idealWidth: 400, maxWidth: .infinity)
          .onSubmit {
            guard hasSelection || display.pending else { return }
            let scope = LibraryGalleryListing.Scope(presentation: presentation,
              query: query.trimmingCharacters(in: .whitespacesAndNewlines))
            galleryDestination = .init(action: .searchResults, scope: scope)
          }
        if section.supportsTagFiltering && (!prompts.imageTags.isEmpty || activeTag != nil) {
          LibraryTagFilterButton(activeTag: activeTag) {
            .init(items: input.items, pinnedIDs: input.pinnedIDs,
              assignments: input.assignments, presentation: input.presentation, search: input.search,
              tags: prompts.imageTags, descriptions: input.descriptions, revision: input.revision)
          } select: { tag in
            chooseTag(tag, keeping: selectedID)
          }
        }
      }
      .padding(.horizontal, LibraryGallerySizing.padding)
      LibraryStyle.paneDivider.hidden()
      HStack(spacing: 0) {
        Menu {
          Button("资料库管理…") { management.showing = true }
          Button("本地模型…") { modal = .localModel }
          packageActions(includeExport: true)
          Divider()
          Button("最近删除…") { modal = .recentlyDeleted }
          if let openGuide {
            Divider()
            Button("使用指南…") { openGuide(.overview) }
              .disabled(model.capturing || model.sampling || model.presentingDialog)
          }
        } label: {
          Image(systemName: "gearshape").font(.system(size: 14))
        }
        .libraryMenuButton(height: toolbarHeight)
        .help(openGuide == nil ? "资料库管理" : "资料库管理、本地模型与使用指南")
        .accessibilityLabel("资料库管理")
        Menu {
          Picker("排序", selection: sortOrder) {
            ForEach(Order.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }
          .pickerStyle(.inline)
          .labelsHidden()
        } label: {
          HStack(spacing: 6) {
            Image(systemName: "arrow.up.arrow.down")
            Text(order.rawValue)
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
          }
        }
        .libraryMenuButton(height: toolbarHeight, padding: 9)
        .frame(maxWidth: .infinity)
        .help("排序").accessibilityLabel("排序").accessibilityValue(order.rawValue)
        Button {
          showsInspector.toggle()
        } label: {
          Image(systemName: "sidebar.right")
        }
        .buttonStyle(LibraryButtonStyle(
          emphasis: showsInspector && hasSelection ? .tinted : .quiet, height: toolbarHeight, padding: 0,
          cornerRadius: toolbarHeight / 2))
        .disabled(!hasSelection)
        .help(!hasSelection ? "选择素材后查看详情" : showsInspector ? "隐藏详情" : "显示详情")
        .accessibilityLabel(showsInspector ? "隐藏详情" : "显示详情")
      }
      .padding(.horizontal, LibraryStyle.inspectorInset)
      .frame(width: inspectorWidth)
    }
    .frame(height: 48)
    .background(LinearGradient(colors: [LibraryStyle.chrome, LibraryStyle.panel],
      startPoint: .top, endPoint: .bottom))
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
      Button { model.chooseFiles(revealShelf: false) } label: {
        Label("导入素材…", systemImage: "plus").lineLimit(1).frame(maxWidth: .infinity)
      }
      .buttonStyle(LibraryButtonStyle(emphasis: .primary, height: toolbarHeight, padding: 10, cornerRadius: 0))
      .keyboardShortcut("o")
      .help(model.fileImportCapacityHint.map { "从本机导入素材\n" + $0 } ?? "从本机导入素材")
      Rectangle().fill(Color.white.opacity(model.mayWrite ? 0.23 : 0))
        .frame(width: 1, height: toolbarHeight - 14).accessibilityHidden(true)
      Menu {
        LocalImportResultMenuItems(selections: model.selectedFiles, review: { modal = .existingImports($0) },
          showFailures: { modal = .failedImports($0) })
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
      }
      .menuStyle(.button).menuIndicator(.hidden)
      .buttonStyle(LibraryButtonStyle(emphasis: .primary, height: toolbarHeight, padding: 0, cornerRadius: 0))
      .fixedSize()
      .help("导入方式").accessibilityLabel("导入方式")
    }
    .fixedSize(horizontal: false, vertical: true)
    .clipShape(Capsule(style: .continuous))
    .background(WorkbenchButtonGlass(in: Capsule(style: .continuous), tone: .primary))
    .disabled(!model.mayWrite)
  }

  private func sidebar(counts: [ShelfGalleryCategory: Int], pinned: Int, online: Int,
    folderCounts: [UUID: Int]) -> some View {
    WorkbenchScrollView(surface: LibraryStyle.panel, inset: LibraryStyle.sidebarInset, reach: 9) {
      LazyVStack(alignment: .leading, spacing: 3) {
        sidebarRow("全部素材", icon: "square.grid.2x2.fill", count: counts.values.reduce(0, +),
          target: .category(.all))
        sidebarRow("已固定", icon: "pin.fill", count: pinned, target: .pinned)
        if online > 0 || section == .online {
          sidebarRow("在线收藏", icon: "link", count: online, target: .online)
            .help("本地保留缩略图，需要联网取回原图")
        }
        LibraryStyle.paneDivider.padding(.horizontal, 8).padding(.vertical, 6)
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
          .modifier(LibraryFolderTarget(folders: folders, folder: folder))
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
          .buttonStyle(LibraryButtonStyle(emphasis: .tinted, height: 30)).fixedSize()
          .disabled(folder.description.isEmpty)
          .help(folder.description.isEmpty ? "添加文件夹描述后即可走查" : "按文件夹描述查找匹配图片")
        Menu { folderMenu(folder) } label: {
          Image(systemName: "ellipsis").font(.system(size: 13, weight: .medium))
        }
        .libraryMenuButton(height: 30)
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
        Image(systemName: icon).font(.system(size: 13, weight: .medium)).frame(width: 16)
          .foregroundStyle(active ? LibraryStyle.accent : LibraryStyle.muted)
          .accessibilityHidden(true)
        WorkbenchFittingText(title, truncation: .tail)
          .font(.system(size: 13, weight: active ? .semibold : .regular))
          .foregroundStyle(LibraryStyle.text)
          .frame(maxWidth: .infinity, alignment: .leading)
        Text(count, format: .number).font(.caption.monospacedDigit())
          .fixedSize()
          .frame(minWidth: 20, minHeight: 18)
          .padding(.horizontal, 2)
          .background(active ? LibraryStyle.selection : .clear, in: Capsule())
          .foregroundStyle(active ? LibraryStyle.accent : LibraryStyle.muted).accessibilityHidden(true)
      }
      .padding(.horizontal, 8)
    }
    .buttonStyle(LibraryButtonStyle(emphasis: active ? .selected : .quiet, height: 30, padding: 0))
    .accessibilityLabel(title)
    .accessibilityValue(Text(count, format: .number))
    .accessibilityAddTraits(active ? .isSelected : [])
  }

  private func gallery(_ listing: LibraryGalleryListing, selected: ShelfItem?, pending: Bool) -> some View {
    GeometryReader { geometry in
      let items = listing.visible
      if items.isEmpty && pending {
        ProgressView().controlSize(.small).accessibilityLabel("正在筛选素材")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if items.isEmpty, let removed = listing.excludedResults, removed.restoredQuery(for: query) != nil {
        LibraryExcludedResults(results: removed, remaining: 0, query: $query)
      } else if items.isEmpty {
        emptyGallery(counts: listing.counts, search: listing.query)
      } else {
        let grid = listings.grid(for: listing, ratios: ratios,
          size: .window(viewport: geometry.size.width, preferred: thumbnailWidth))
        let plan = grid.plan
        let height = geometry.size.height
        ScrollViewReader { proxy in
          WorkbenchScrollView(surface: LibraryStyle.canvas, inset: LibraryGallerySizing.padding - 4, reach: 22) {
            LibraryMasonryGrid(grid: grid, viewportHeight: height, ids: listing.visibleIDs,
              selectedID: selectedID, reposition: { anchor in
                proxy.scrollTo(ShelfGalleryLayout.Plan.Marker.canvas, anchor: anchor)
              }) { tile, priority in
              let item = items[tile.index]
              return card(item, file: model.displayURL(for: item), search: listing.query,
                width: plan.columnWidth, height: tile.mediaHeight, priority: priority)
            }
            .background {
              LibraryGalleryKeys(focus: gridFocus, canCopy: canCopy(selected)) { action in
                handle(action, listing: listing, plan: plan, scroll: proxy, viewport: height)
              }
            }
            .id(ShelfGalleryLayout.Plan.Marker.canvas)
          }
          .task(id: pending ? nil : galleryDestination) {
            guard !pending, let target = galleryDestination, target.scope == listing.scope else { return }
            // Allow the new scroll view to lay out, particularly when saving
            // a copy clears a search or changes the category.
            await Task.yield()
            guard !Task.isCancelled, galleryDestination == target else { return }
            galleryDestination = nil
            guard let selectedID, let index = listing.visibleIDs.firstIndex(of: selectedID) else { return }
            switch target.action {
            case .saved(let id):
              guard selectedID == id else { return }
            case .reordered(let id):
              guard selectedID == id, !searchFocused, modal == nil, !management.showing else { return }
              guard gridFocus.isBrowsing else { return }
              proxy.scrollTo(ShelfGalleryLayout.Plan.Marker.canvas,
                anchor: plan.anchor(for: index, viewport: height))
              return
            case .searchResults:
              guard searchFocused, modal == nil, !management.showing else { return }
              gridFocus.select()
            }
            if !gridFocus.reveal(plan.placements[index].frame) {
              proxy.scrollTo(ShelfGalleryLayout.Plan.Marker.canvas,
                anchor: plan.anchor(for: index, viewport: height))
            }
          }
        }
        .id(GridIdentity(section: section, tag: activeTag,
          query: listing.scope.query, orderReset: orderReset))
      }
    }
    .overlay {
      if model.libraryDropTargeted {
        RoundedRectangle(cornerRadius: LibraryStyle.cardCorner)
          .strokeBorder(LibraryStyle.accent, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
          .padding(5).allowsHitTesting(false)
      }
    }
  }

  private func canCopy(_ item: ShelfItem?) -> Bool {
    guard let item else { return false }
    switch ShelfGalleryCategory.kind(of: item) {
    case .images: return !model.downloadingOriginals.contains(item.id)
    case .notes: return item.text != nil
    default: return false
    }
  }

  private func handle(_ action: LibraryGalleryKeys.Action, listing: LibraryGalleryListing,
    plan: ShelfGalleryLayout.Plan, scroll: ScrollViewProxy, viewport: CGFloat) {
    guard modal == nil, !management.showing, !searchFocused, !model.presentingDialog,
      let selectedID, let index = listing.visibleIDs.firstIndex(of: selectedID)
    else { return }
    let item = listing.visible[index]
    initialImport = false
    switch action {
    case .move(let direction):
      guard let next = plan.neighbor(of: index, toward: direction) else { return }
      let id = listing.visibleIDs[next]
      galleryDestination = nil
      self.selectedID = id
      if !gridFocus.reveal(plan.placements[next].frame) {
        scroll.scrollTo(ShelfGalleryLayout.Plan.Marker.canvas, anchor: plan.anchor(for: next, viewport: viewport))
      }
    case .preview:
      if ShelfGalleryCategory.kind(of: item).supportsTags { open(item) }
      else { showsInspector = true }
    case .open: open(item)
    case .copy:
      guard canCopy(item) else { return }
      if let text = item.text {
        if !ClipboardWriter.write(text) { model.error = "无法复制文字，请重试。" }
      } else { model.copyImage(item) }
    }
  }

  private func selectCard(_ item: ShelfItem) {
    initialImport = false
    galleryDestination = nil
    selectedID = item.id
    gridFocus.select()
  }

  private var openImportGuide: (@MainActor () -> Void)? {
    guard let openGuide else { return nil }
    return { openGuide(.importHelp) }
  }

  @ViewBuilder private func emptyGallery(counts: [ShelfGalleryCategory: Int], search: ShelfGalleryQuery) -> some View {
    if let activeTag {
      LibraryEmptyState(title: "没有符合筛选的素材", symbol: "tag",
        detail: "标签「\(activeTag)」",
        action: .init("取消标签筛选") { chooseTag(nil, keeping: nil) },
        secondaryAction: section == .category(.all) ? nil :
          .init("在全部素材中查找") { section = .category(.all) })
    } else if search.needsSubject {
      LibraryEmptyState(title: "请补充想找的内容", symbol: "magnifyingglass", detail: "例如「海报，不要人像」",
        action: .init("继续输入") { searchFocused = true })
    } else if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      if section == .category(.all) || counts.isEmpty {
        LibraryEmptyState(title: "未找到匹配的素材", symbol: "magnifyingglass",
          action: .init("清除搜索") { query = ""; searchFocused = true })
      } else {
        LibraryEmptyState(title: "当前范围内没有匹配的素材", symbol: "magnifyingglass",
          action: .init("在全部素材中搜索") { section = .category(.all) })
      }
    } else {
      switch section {
      case .folder:
        LibraryEmptyState(title: "文件夹为空", symbol: "folder",
          detail: "从全部素材拖到左侧文件夹，或右键移入图片和视频",
          action: .init("浏览全部素材") { section = .category(.all) })
      case .pinned:
        LibraryEmptyState(title: "暂无固定图片", symbol: "pin",
          action: counts[.images] == nil ? nil : .init("浏览图片") { section = .category(.images) })
      case .online:
        LibraryEmptyState(title: "暂无在线收藏", symbol: "link",
          action: .init("浏览全部图片") { section = .category(.images) })
      case .category(.notes):
        LibraryEmptyState(title: "暂无文本", symbol: "text.alignleft",
          action: model.mayWrite ? .init("添加文本…") { draft = ""; modal = .note } : nil)
      case .category(.all):
        LibraryEmptyState.emptyLibrary(model: model, inWindow: true, manage: { management.showing = true },
          recentlyDeleted: { modal = .recentlyDeleted }, guide: openImportGuide)
      case .category(let category):
        LibraryEmptyState(title: "暂无" + category.title, symbol: category.librarySymbol,
          action: model.mayWrite ? .init("导入素材…") { model.chooseFiles(revealShelf: false) } : nil)
      }
    }
  }

  private func card(_ item: ShelfItem, file: URL?, search: ShelfGalleryQuery,
    width: CGFloat, height: CGFloat, priority: ThumbnailPipeline.Priority) -> some View {
    let kind = ShelfGalleryCategory.kind(of: item)
    let issue = LibraryMediaIssue.check(file, kind: kind)
    let selected = selectedID == item.id
    let pinned = model.isPinned(item.id)
    let showsCaptionOnHover = kind == .images || kind == .videos
    let caption = ShelfSearchCaption(query: search, kind: kind, title: item.title,
      textWidth: width - 20 - (pinned ? 15 : 0) - (item.onlineImage != nil ? 15 : 0),
      mediaHeight: height, baseline: ShelfCaptionLayout.windowHeight, available: issue == nil)
    let shape = RoundedRectangle(cornerRadius: LibraryStyle.cardCorner)
    let content = ZStack {
      LibraryStyle.well
      if let issue {
        UnavailableGalleryThumbnail(kind: kind, help: issue.help)
      } else if kind == .images {
        GalleryThumbnail(file: file, revision: model.assetRevision, priority: priority)
      } else if kind == .videos {
        LibraryVideoPoster(file: file, revision: model.assetRevision) { ratio in
          listings.recordVideoAspect(ratio, filename: item.filename)
        }
      } else if kind == .notes {
        ShelfNotePreview(item: item)
      } else {
        Image(systemName: kind.librarySymbol).font(.system(size: 23)).foregroundStyle(LibraryStyle.muted)
      }
    }
    .frame(height: height)
    .shelfCardCaption(onHoverOnly: showsCaptionOnHover, height: caption.height,
      imageHeight: kind == .images ? height : nil) { revealed in
      HStack(spacing: 5) {
        if kind == .notes {
          ShelfNoteFooter(item: item)
        } else {
          caption.label(item, revealed: revealed, tags: prompts.imageTags[item.id] ?? [],
            description: prompts.savedImageDescriptions[item.id])
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        if item.onlineImage != nil {
          Image(systemName: "link").font(.system(size: 10)).accessibilityLabel("在线收藏")
        }
        if pinned {
          Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(LibraryStyle.accent)
        }
      }
      .font(.caption.weight(.medium))
      .padding(.horizontal, 10)
      .frame(height: showsCaptionOnHover ? nil : ShelfCaptionLayout.windowHeight)
      .background(showsCaptionOnHover ? .clear : selected ? LibraryStyle.selection : LibraryStyle.card)
    }
    .clipShape(shape)
    .overlay {
      // Draw into the 12 pt gutter without cropping the image or enlarging its hit area.
      if selected {
        shape.inset(by: -3).stroke(LibraryStyle.accent, lineWidth: 2)
          .allowsHitTesting(false)
      } else {
        shape.strokeBorder(LibraryStyle.stroke).allowsHitTesting(false)
      }
    }
    .contentShape(shape)
    .onTapGesture { selectCard(item) }
    .simultaneousGesture(TapGesture(count: 2).onEnded {
      // Each tile has its own recognizer. Two visits with another selection
      // in between can otherwise be mistaken for a double-click.
      guard selected else { return }
      open(item)
    })
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(item.title)
    .accessibilityValue(issue?.help ?? "")
    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction { selectCard(item) }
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
        } else if kind == .notes, let text = item.text {
          Button("查看完整内容") { open(item) }
          Button("复制文字") {
            if !ClipboardWriter.write(text) { model.error = "无法复制文字，请重试。" }
          }
        } else {
          Button(kind == .images ? "预览图片" : "打开") { open(item) }
        }
        if kind == .images {
          Button("复制图片") { model.copyImage(item) }
            .disabled(model.downloadingOriginals.contains(item.id))
          if item.onlineImage != nil {
            Button("保存原图到本地") { saveOriginal(item) }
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
        let target = LibraryRenameTarget(item: item)
        Button("重命名…") { modal = .rename(target) }
          .disabled(target.unavailableReason(in: model, prompts: prompts) != nil)
        Button("编辑标签…") { modal = .tags(item.id) }.disabled(!prompts.mayEditTags || file == nil)
        Button(kind == .videos ? "视频描述…" : "图片描述…") {
          prompts.present(item, inLibraryWindow: true)
        }.disabled(issue != nil || prompts.showing)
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
        content.onDrag { folders.dragProvider(for: item, file: file) }
      }
      else { content }
    }
  }

  private func open(_ item: ShelfItem, editVideo: Bool = false) {
    selectedID = item.id
    let kind = ShelfGalleryCategory.kind(of: item)
    if LibraryMediaIssue.check(model.displayURL(for: item), kind: kind) != nil {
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
    do { try folders.file(item, into: folder) }
    catch { model.error = error.localizedDescription }
  }

  private func undo(_ move: InspirationFolders.Move) {
    do { try folders.undo(move) }
    catch { model.error = error.localizedDescription }
  }

  private func undoEdit(_ change: LibraryManualEdit) {
    guard lastEdit?.id == change.id else { return }
    if let reason = LibraryRenameTarget(item: change.item).unavailableReason(in: model, prompts: prompts) {
      model.error = reason
      return
    }
    do {
      switch change {
      case .name(let rename): try model.restoreContentTitle(rename.before, replacing: rename.item)
      case .metadata(let edit): try prompts.undoMetadataEdit(edit)
      }
      lastEdit = nil
      if let results = settledResults, !results.ids.contains(change.item.id) {
        galleryDestination = .init(action: .saved(change.item.id), scope: results.scope)
      }
    } catch CocoaError.fileWriteFileExists {
      lastEdit = nil
      model.error = "素材或标注已变化，已保留最新内容。"
    } catch { model.error = error.localizedDescription }
  }

  private func compareGeneration(_ change: ImagePromptCoordinator.Regeneration) {
    guard modal == nil, prompts.lastRegeneration?.id == change.id else { return }
    modal = .generationComparison(change.id)
  }

  private func undoRegeneration(_ change: ImagePromptCoordinator.Regeneration) {
    let id = change.item.id
    guard prompts.undoRegeneration(change), let results = settledResults,
      !results.ids.contains(id) else { return }
    // A replaced tag can make the selected asset disappear from the current search.
    // Restore the selection only if the original record matches this same scope.
    galleryDestination = .init(action: .saved(id), scope: results.scope)
  }

  private func editPhoto(_ item: ShelfItem) {
    if model.displayURL(for: item) != nil {
      model.withLocalOriginal(item) { modal = .photoStudio($0.id) }
    }
    else { model.error = "找不到图片文件。" }
  }

  private func saveOriginal(_ item: ShelfItem) {
    model.withLocalOriginal(item) { savedOriginalID = $0.id }
  }

  private func showExisting(_ entries: [SelectedFileImports.Existing]) {
    if entries.count == 1, let first = entries.first, let item = model.store?.item(withID: first.id),
      ShelfGalleryCategory.kind(of: item).isVisible {
      showImported(first.id)
    } else if !entries.isEmpty {
      modal = .existingImports(entries)
    }
  }

  private func showImported(_ id: UUID) {
    guard let item = model.store?.item(withID: id) else { return }
    searchFocused = false
    let scope = LibraryGalleryListing.Scope(presentation: presentation,
      query: query.trimmingCharacters(in: .whitespacesAndNewlines))
    if settledResults?.scope == scope && settledResults?.ids.contains(id) == true {
      selectedID = id
      galleryDestination = .init(action: .saved(id), scope: scope)
    } else {
      let member = section.contains(ShelfGalleryCategory.kind(of: item), folder: folders.folderID(for: id),
        pinned: model.isPinned(id), online: item.onlineImage != nil)
      showSaved(item, in: member ? section : .category(.all), keepMatchingSearch: true)
    }
  }

  private func showSaved(_ item: ShelfItem, in destination: Section, keepMatchingSearch: Bool = false) {
    section = destination
    let retainedTag = activeTag.flatMap {
      destination.supportsTagFiltering && prompts.imageTags[item.id]?.contains($0) == true ? $0 : nil
    }
    // A tag correction can remove an item from the current results. When the
    // user asks to see it, drop only the conditions that no longer match.
    let keepText = keepMatchingSearch && !query.isEmpty && ShelfGalleryCategory.all.matches(item,
      query: query, imageTags: prompts.imageTags[item.id] ?? [],
      legacyDescription: prompts.savedImageDescriptions[item.id], requiredTag: retainedTag)
    let search = keepText ? query.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    if !keepText { query = "" }
    requiredTag = retainedTag
    selectedID = item.id
    galleryDestination = .init(action: .saved(item.id),
      scope: .init(presentation: .window(destination, order, requiredTag: retainedTag), query: search))
    modal = nil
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
          showSaved(copy, in: .category(.images))
        }
      }
    case .removeBackground(let id):
      if let item = model.items.first(where: { $0.id == id }), let file = model.url(for: item) {
        PhotoBackgroundRemovalSheet(item: item, file: file, model: model) {
          modal = nil
        } didSave: { copy in
          showSaved(copy, in: .category(.images))
        }
      }
    case .video(let id, let editing, let frame):
      if let item = model.items.first(where: { $0.id == id }), let file = model.url(for: item) {
        LibraryVideoEditor(item: item, file: file, model: model, startsEditing: editing, initialFrame: frame) {
          modal = nil
        } didSave: { clip in
          showSaved(clip, in: .category(.videos))
        }
      }
    case .convertFormat(let id):
      if let item = model.items.first(where: { $0.id == id }), let file = model.url(for: item) {
        MediaFormatConversionSheet(item: item, file: file, model: model) {
          modal = nil
        } didConvert: { converted, destination in
          showSaved(converted, in: destination == .copy ? .category(ShelfGalleryCategory.kind(of: converted)) : section)
        }
      }
    case .rename(let target):
      LibraryRenameSheet(target: target, model: model, prompts: prompts) { change in
        if let change { lastEdit = .name(change) }
        modal = nil
      }
    case .tags(let id):
      if let item = model.items.first(where: { $0.id == id }) {
        ImageKeywordEditor(item: item, model: model, file: model.displayURL(for: item), revision: model.assetRevision,
          tags: prompts.imageTags[item.id]) { tags, expected in
          lastEdit = .metadata(try prompts.saveEditedTags(tags, for: id, expected: expected))
        }
      }
    case .failedImports(let receipt):
      LibraryImportFailures(receipt: receipt) { ClipboardWriter.write($0) }
    case .localModel:
      LocalModelView(coordinator: prompts) { modal = nil }
    case .generationComparison(let id):
      LibraryGenerationComparison(prompts: prompts, id: id, dismiss: { modal = nil }) { change in
        modal = nil
        undoRegeneration(change)
      }
    case .existingImports(let entries):
      LibraryExistingImports(model: model, entries: entries) { id in
        modal = nil
        showImported(id)
      }
    case .recentlyDeleted:
      LibraryRecentlyDeletedView(model: model, prompts: prompts, dismiss: { modal = nil }) { id in
        modal = nil
        showImported(id)
      }
    case .folderEditor(let id):
      InspirationFolderEditor(original: id.flatMap(folders.folder), folderStore: folders) { folder in
        section = .folder(folder.id)
        requiredTag = nil
        query = ""
        modal = nil
      } cancel: { modal = nil }
    case .folderReview(let id):
      if let folder = folders.folder(id) {
        InspirationFolderReview(folder: folder, model: model, prompts: prompts, folders: folders) {
          requiredTag = nil
          query = ""
          modal = nil
        } cancel: { modal = nil }
      }
    case .link, .videoLink:
      WebMediaImportSheet(model: model, draft: $draft, video: mode == .videoLink) { started in
        if started, mode == .videoLink {
          section = .category(.videos)
          requiredTag = nil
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
          Button("保存") {
            guard model.addText(draft), let saved = model.items.first else { return }
            showSaved(saved, in: section == .category(.all) ? section : .category(.notes))
          }
            .keyboardShortcut(.defaultAction)
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
      .padding(22).frame(width: 400)
      .background(LibraryStyle.chrome)
    }
  }
}

private enum LibraryManualEdit: Identifiable {
  case name(LibraryRenameChange)
  case metadata(ImagePromptCoordinator.MetadataEdit)

  var id: UUID {
    switch self {
    case .name(let change): change.id
    case .metadata(let change): change.id
    }
  }

  var item: ShelfItem {
    switch self {
    case .name(let change): change.item
    case .metadata(let change): change.item
    }
  }

  @MainActor func isCurrent(in model: WorkbenchModel, prompts: ImagePromptCoordinator) -> Bool {
    switch self {
    case .name: model.store?.item(withID: item.id) == item
    case .metadata(let change): prompts.matchesMetadataEdit(change)
    }
  }

  var message: String {
    switch self {
    case .name: "已改名为「\(item.title)」"
    case .metadata(let edit): edit.field == .tags ? "已更新标签" : "已更新描述"
    }
  }

  var undoHelp: String {
    switch self {
    case .name(let change): "恢复为「\(change.before.title)」"
    case .metadata(let edit): edit.field == .tags ? "恢复「\(item.title)」之前的标签和顺序" :
        "恢复「\(item.title)」保存描述前的信息"
    }
  }
}

// Keep pointer-only updates local so they do not re-filter, sort or resolve files for the library.
private struct LibraryGalleryFooter: ViewModifier {
  private enum Recent: Identifiable {
    case files(SelectedFileImports.Receipt, failureSummary: String?)
    case original(UUID)
    case edit(LibraryManualEdit)

    var dismissTitle: String {
      switch self {
      case .files: "关闭导入结果"
      case .original: "关闭原图保存提示"
      case .edit(.name): "关闭改名提示"
      case .edit(.metadata(let edit)): edit.field == .tags ? "关闭标签更新提示" : "关闭描述更新提示"
      }
    }

    var id: UUID {
      switch self {
      case .files(let receipt, _): receipt.id
      case .original(let id): id
      case .edit(let change): change.id
      }
    }
  }

  let count: Int
  @Binding var query: String
  let excludedResults: LibraryGalleryListing.ExcludedResults?
  let capturing: Bool
  @ObservedObject var prompts: ImagePromptCoordinator
  @ObservedObject var selections: SelectedFileImports
  let showImported: (UUID) -> Void
  let showExisting: ([SelectedFileImports.Existing]) -> Void
  let showFailures: (SelectedFileImports.Receipt) -> Void
  let selectedID: UUID?
  let savedOriginal: ShelfItem?
  let edit: LibraryManualEdit?
  let undoEdit: (LibraryManualEdit) -> Void
  let compare: (ImagePromptCoordinator.Regeneration) -> Void
  let undoRegeneration: (ImagePromptCoordinator.Regeneration) -> Void
  let move: InspirationFolders.Move?
  let undo: (InspirationFolders.Move) -> Void
  let remaining: Int
  let cancelImports: () -> Void
  @Binding var thumbnailWidth: Double
  @State private var hovering = false
  @State private var recent: Recent?
  @State private var moved: InspirationFolders.Move?
  @State private var regeneratedID: UUID?
  @State private var completed: ImagePromptCoordinator.LabellingReceipt?
  @State private var reading = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var activity: String? {
    if capturing { return "截图中" }
    if let activity = prompts.regenerationActivity { return activity }
    if let activity = prompts.metadataActivity { return activity }
    return prompts.isBusy && prompts.job != .download ? "分析素材中" : nil
  }

  private var canContinueLabelling: Bool { prompts.showsLabellingNotice && !prompts.isBusy }
  private var regenerated: ImagePromptCoordinator.Regeneration? {
    guard let change = prompts.lastRegeneration, change.id == regeneratedID else { return nil }
    return change
  }

  func body(content: Content) -> some View {
    VStack(spacing: 0) {
      content
      if count > 0 || remaining > 0 || activity != nil || recent != nil || moved != nil
        || regenerated != nil || canContinueLabelling { footer }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onHover { hovering = $0 }
    .onChange(of: selections.receipt) { _, value in
      reading = false
      if value != nil { regeneratedID = nil }
      // Summarize a large failure list once, outside the hover and resize paths.
      recent = value.map { .files($0, failureSummary: $0.failureSummary) }
    }
    .onChange(of: edit?.id) { _, id in
      if let edit, id == edit.id {
        reading = false
        regeneratedID = nil
        moved = nil
        recent = .edit(edit)
      } else if case .edit = recent {
        recent = nil
      }
    }
    .onChange(of: savedOriginal?.id) { _, id in
      if let id {
        reading = false
        regeneratedID = nil
        moved = nil
        recent = .original(id)
      } else if case .original = recent {
        recent = nil
      }
    }
    .onChange(of: move) { _, value in
      reading = false
      if value != nil { regeneratedID = nil }
      moved = value
    }
    .onChange(of: prompts.lastRegeneration?.id) { _, value in
      reading = false
      regeneratedID = value
      if value != nil { recent = nil; moved = nil }
    }
    .onChange(of: prompts.labellingReceipt) { _, value in completed = value }
    .task(id: completed?.id) {
      guard let id = completed?.id else { return }
      do { try await Task.sleep(for: .seconds(4)) } catch { return }
      if completed?.id == id { completed = nil }
    }
    .task(id: reading ? nil : noticeID) {
      guard !reading, let id = noticeID else { return }
      do { try await Task.sleep(for: .seconds(6)) } catch { return }
      if moved?.id == id { moved = nil }
      if regeneratedID == id { regeneratedID = nil }
      if recent?.id == id { recent = nil }
    }
    .onDisappear { hovering = false; reading = false; recent = nil; moved = nil; completed = nil; regeneratedID = nil }
  }

  private var noticeID: UUID? {
    if let moved { return moved.id }
    guard remaining == 0 else { return nil }
    if let recent { return recent.id }
    return activity == nil ? regenerated?.id : nil
  }

  private func regenerationReceipt(_ change: ImagePromptCoordinator.Regeneration) -> some View {
    HStack(spacing: 6) {
      let updated = "已更新「\(change.item.title)」"
      Text(updated).lineLimit(1).truncationMode(.middle).help(updated)
      if selectedID != change.item.id {
        Button("查看") { showImported(change.item.id) }
          .buttonStyle(LibraryButtonStyle(emphasis: .selected, height: 22, padding: 7))
          .fixedSize().help("定位到刚更新的素材")
      }
      if !change.comparison.fields.isEmpty {
        Button("对比") { compare(change) }
          .buttonStyle(LibraryButtonStyle(emphasis: .selected, height: 22, padding: 7))
          .fixedSize().help(change.comparison.help).accessibilityHint(change.comparison.help)
      }
      Button("撤销") { undoRegeneration(change) }
        .buttonStyle(LibraryButtonStyle(emphasis: .selected, height: 22, padding: 7))
        .fixedSize().disabled(!prompts.canUndoRegeneration(change))
        .help(change.help).accessibilityHint(change.help)
    }
    .contentShape(Rectangle())
    .onHover { reading = $0 }
    .onDisappear { reading = false }
  }

  private func moveReceipt(_ move: InspirationFolders.Move) -> some View {
    HStack(spacing: 6) {
      Text(move.summary).lineLimit(1).truncationMode(.middle)
        .help("\(move.title) · \(move.summary)")
      Button("撤销") { undo(move) }
        .buttonStyle(LibraryButtonStyle(emphasis: .selected, height: 22, padding: 7))
        .fixedSize().help("撤销「\(move.title)」的归类更改")
    }
    .contentShape(Rectangle())
    .onHover { reading = $0 }
    .onDisappear { reading = false }
  }

  private func importReceipt(_ result: Recent) -> some View {
    HStack(spacing: 6) {
      switch result {
      case .edit(let change):
        Text(change.message).lineLimit(1).truncationMode(.middle).help(change.item.title)
        if selectedID != change.item.id {
          Button("查看") { showImported(change.item.id) }
            .buttonStyle(LibraryButtonStyle(emphasis: .selected, height: 22, padding: 7))
            .fixedSize().help("定位到「\(change.item.title)」")
        }
        Button("撤销") { undoEdit(change) }
          .buttonStyle(LibraryButtonStyle(emphasis: .selected, height: 22, padding: 7))
          .fixedSize().disabled(prompts.isRegeneratingAsset(change.item.id))
          .help(change.undoHelp)
      case .original(let id):
        Text("原图已保存到本地").lineLimit(1).help(savedOriginal?.title ?? "")
        if selectedID != id {
          Button("查看") { recent = nil; showImported(id) }
            .buttonStyle(LibraryButtonStyle(emphasis: .selected, height: 22, padding: 7))
            .fixedSize().help("在全部素材中查看已保存的原图")
        }
      case .files(let receipt, let failureSummary)
        where failureSummary != nil || (receipt.duplicates > 0 && (receipt.added > 0 || receipt.duplicates > 1)):
        ViewThatFits(in: .horizontal) {
          resultLinks(receipt, compact: false, failureSummary: failureSummary)
          resultLinks(receipt, compact: true, failureSummary: failureSummary)
        }
      case .files(let receipt, _):
        Text(receipt.summary).lineLimit(1).monospacedDigit().help(receipt.summary)
        if let id = receipt.latestID {
          Button("查看") {
            recent = nil
            if receipt.duplicates == 1 { showExisting(receipt.existing) }
            else { showImported(id) }
          }
          .buttonStyle(LibraryButtonStyle(emphasis: .selected, height: 22, padding: 7))
          .fixedSize().help("定位到刚导入或已在库中的素材")
        }
      }
      Button(result.dismissTitle, systemImage: "xmark") { recent = nil }
        .labelStyle(.iconOnly)
        .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 22, padding: 0))
        .help(result.dismissTitle)
    }
    .contentShape(Rectangle())
    .lineLimit(1)
    .onHover { reading = $0 }
    .onDisappear { reading = false }
  }

  private func resultLinks(_ receipt: SelectedFileImports.Receipt, compact: Bool, failureSummary: String?) -> some View {
    HStack(spacing: compact ? 4 : 6) {
      if receipt.cancelled { Text("已停止") }
      if receipt.added > 0, let id = receipt.latestID {
        resultLink(compact ? "新增 \(receipt.added)" : "已导入 \(receipt.added) 项",
          help: "定位到本次最后添加的素材") { showImported(id) }
      }
      if receipt.duplicates > 0 {
        let hint = receipt.existing.count == 1 ? "定位到已在库中的素材" : "核对本次导入中重复的素材"
        resultLink(compact ? "重复 \(receipt.duplicates)" : "\(receipt.duplicates) 项已在库中",
          help: hint) { showExisting(receipt.existing) }
      }
      if let failureSummary {
        resultButton(compact ? "失败 \(receipt.failed)" : "\(receipt.failed) 项失败") { showFailures(receipt) }
          .modifier(ImportFailureHint(message: failureSummary, leading: receipt.duplicates + receipt.added == 0))
          .id(receipt.id)
      }
    }
  }

  private func resultLink(_ label: String, help: String, action: @escaping () -> Void) -> some View {
    resultButton(label, action: action).help(help).accessibilityHint(help)
  }

  private func resultButton(_ label: String, action: @escaping () -> Void) -> some View {
    Button {
      recent = nil
      action()
    } label: {
      HStack(spacing: 3) {
        Text(label).monospacedDigit()
        Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
      }
    }
    .buttonStyle(LibraryButtonStyle(emphasis: .selected, height: 22, padding: 6))
    .fixedSize()
  }

  /// A temporary result disappears after six seconds. Offer its explanation
  /// promptly on hover, without covering the button or shifting the footer.
  private struct ImportFailureHint: ViewModifier {
    let message: String
    let leading: Bool
    @State private var hovering = false
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
      content
        .accessibilityHint(message + "\n查看失败清单，可复制文件名和原因")
        .onHover { inside in
          hovering = inside
          if !inside { shown = false }
        }
        .task(id: hovering) {
          guard hovering else { return }
          do { try await Task.sleep(for: .milliseconds(230)) } catch { return }
          guard hovering, !Task.isCancelled else { return }
          withAnimation(reduceMotion ? nil : .easeOut(duration: 0.11)) { shown = true }
        }
        .overlay(alignment: leading ? .bottomLeading : .bottom) {
          if shown {
            VStack(alignment: .leading, spacing: 5) {
              Text(verbatim: message)
                .font(.system(size: 12)).foregroundStyle(LibraryStyle.text)
                .lineSpacing(3).monospacedDigit()
              Text("点按查看清单，可复制详情")
                .font(.caption).foregroundStyle(LibraryStyle.muted)
            }
            .lineLimit(nil).multilineTextAlignment(.leading)
            .frame(maxWidth: 240, alignment: .leading).fixedSize()
            .padding(.horizontal, 11).padding(.vertical, 8)
            .background(LibraryStyle.chrome, in: RoundedRectangle(cornerRadius: LibraryStyle.corner))
            .overlay(RoundedRectangle(cornerRadius: LibraryStyle.corner).strokeBorder(LibraryStyle.stroke))
            .shadow(color: .black.opacity(0.32), radius: 8, y: 3)
            .offset(y: -30)
            .allowsHitTesting(false).accessibilityHidden(true)
            .transition(.opacity)
          }
        }
        .onDisappear { hovering = false; shown = false }
    }
  }

  @ViewBuilder private var footer: some View {
    LibraryStyle.paneDivider
    GeometryReader { proxy in
      HStack(spacing: 8) {
        if let moved {
          moveReceipt(moved)
        } else if remaining == 0, let recent {
          importReceipt(recent)
        } else if remaining == 0, activity == nil, let regenerated {
          regenerationReceipt(regenerated)
        } else if let completed, remaining == 0, activity == nil {
          Label("已补全 \(completed.count) 项标注", systemImage: "checkmark.circle")
            .lineLimit(1).monospacedDigit()
            .help("已补全 \(completed.count) 项标注")
        } else if count > 0 && remaining == 0 && activity == nil && !canContinueLabelling {
          if let excludedResults, excludedResults.restoredQuery(for: query) != nil {
            LibraryExcludedResults(results: excludedResults, remaining: count, query: $query)
          } else {
            Text("\(count) 项素材").monospacedDigit()
              .opacity(hovering ? 1 : 0)
              .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
              .accessibilityHidden(!hovering)
          }
        }
        if remaining > 0 {
          LibraryImportProgress(remaining: remaining, compact: true, cancel: cancelImports)
        } else if let activity {
          ProgressView().controlSize(.small).accessibilityHidden(true)
          Text(activity).lineLimit(1).truncationMode(.middle).monospacedDigit().help(activity).layoutPriority(1)
          if let id = prompts.regeneratingID, !capturing {
            StopRegenerationButton(prompts: prompts, id: id).fixedSize()
          } else if prompts.isGeneratingMetadata && !capturing {
            let automatic = prompts.isProcessingImports
            Button(action: prompts.cancelMetadataGeneration) {
              Image(systemName: automatic ? "pause.circle" : "stop.circle").frame(width: 22, height: 22)
            }
            .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 22, padding: 0))
            .accessibilityLabel(automatic ? "暂停自动标注" : "停止本轮标注")
            .accessibilityHint("保留已保存的信息")
            .help(automatic ? "暂停本轮自动标注，可稍后继续" : "停止本轮标注，保留已保存的信息")
          }
        } else if canContinueLabelling {
          ResumeImageMetadataButton(prompts: prompts, locate: showImported)
        }
        Spacer(minLength: 0)
        if count > 0 {
          ViewThatFits(in: .horizontal) {
            LibraryThumbnailSlider(sizing: LibraryGallerySizing(viewport: proxy.size.width),
              preferred: $thumbnailWidth).fixedSize()
            Color.clear.frame(width: 0)
          }
          .layoutPriority(-1)
        }
      }
      .font(.caption).foregroundStyle(LibraryStyle.muted)
      .padding(.horizontal, LibraryGallerySizing.padding).frame(height: 30)
    }
    .frame(height: 30)
    .background(LibraryStyle.panel)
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

struct LibraryFolderTarget: ViewModifier {
  let folders: InspirationFolders
  let folder: InspirationFolder
  @State private var targeted = false

  func body(content: Content) -> some View {
    content
      .onDrop(of: [InspirationFolders.dragType], delegate: Destination(
        folders: folders, folder: folder, targeted: $targeted))
      .overlay {
        if targeted {
          RoundedRectangle(cornerRadius: LibraryStyle.corner)
            .fill(LibraryStyle.accent.opacity(0.14))
            .strokeBorder(LibraryStyle.accent, lineWidth: 1)
            .allowsHitTesting(false)
        }
      }
      .help("\(folder.name) · 拖入图库中的图片或视频来归类")
      .onDisappear { targeted = false }
  }

  private struct Destination: DropDelegate {
    let folders: InspirationFolders
    let folder: InspirationFolder
    @Binding var targeted: Bool

    func validateDrop(info: DropInfo) -> Bool {
      info.hasItemsConforming(to: [InspirationFolders.dragType]) && folders.acceptsDrag(into: folder)
    }
    func dropEntered(info: DropInfo) { targeted = true }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func dropExited(info: DropInfo) { targeted = false }
    func performDrop(info: DropInfo) -> Bool {
      targeted = false
      return folders.accept(info.itemProviders(for: [InspirationFolders.dragType]), into: folder)
    }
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
