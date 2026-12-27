import AppKit
import IslandCore
import SwiftUI

@MainActor struct InspirationGallery<Status: View>: View {
  @ObservedObject var model: WorkbenchModel
  @ObservedObject var prompts: ImagePromptCoordinator
  let folders: InspirationFolders
  let inIsland: Bool
  let inspectNote: (ShelfItem) -> Void
  var openLibraryManagement: (@MainActor () -> Void)? = nil
  @ViewBuilder let status: () -> Status

  @State private var category = ShelfGalleryCategory.all
  @StateObject private var listings = LibraryGalleryListing.Cache()
  @State private var requiredTag: String?
  @State private var aspectRatios: [String: CGFloat] = [:]

  private struct Asset: Identifiable {
    let item: ShelfItem
    let kind: ShelfGalleryCategory
    let file: URL?
    let priority: ThumbnailPipeline.Priority
    var id: UUID { item.id }
  }

  var body: some View {
    let current = LibraryGalleryListing.Input(
      items: model.items, pinnedIDs: [], assignments: [:], presentation: .island(category, requiredTag: requiredTag),
      search: model.shelfQuery, tags: prompts.imageTags, descriptions: prompts.savedImageDescriptions,
      revision: model.assetRevision)
    let input = listings.inputForDisplay(current, importing: model.pendingImports > 0 && model.selectedFiles.importing)
    let display = listings.display(for: input)
    let listing = display.listing
    let request = listing.aspectRequest

    VStack(spacing: 12) {
      ShelfGalleryFilterBar(category: $category,
        requiredTag: Binding(get: { listing.activeTag }, set: { requiredTag = $0 }),
        query: $model.shelfQuery, tags: listing.tagOptions, incomplete: listing.incompleteImages,
        pending: display.showsSearchActivity(for: model.shelfQuery), prompts: prompts)
      GeometryReader { geometry in
        ScrollViewReader { scroll in
          WorkbenchScrollView(surface: .black, inset: 0, reach: inIsland ? 22 : 0) {
            VStack(alignment: .leading, spacing: 12) {
              status()
              if prompts.showsModelInstallation {
                PromptModelInstallationView(coordinator: prompts, isBanner: true)
              } else if prompts.showsLabellingNotice && !prompts.isBusy {
                ResumeImageMetadataButton(prompts: prompts)
              } else if let message = prompts.metadataActivity ?? prompts.pinnedDescriptionStatus {
                HStack(spacing: 8) {
                  Text(message).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                  if prompts.isGeneratingMetadata {
                    Button(prompts.isProcessingImports ? "暂停标注" : "停止标注") {
                      prompts.cancelMetadataGeneration()
                    }.font(.caption).help("保留已保存的信息")
                  }
                }
              }
              let removed = listing.excludedResults
              if listing.visible.isEmpty && display.pending {
                ProgressView().controlSize(.small).accessibilityLabel("正在筛选素材")
                  .frame(maxWidth: .infinity).padding(.vertical, 32)
              } else {
                if let removed, removed.restoredQuery(for: model.shelfQuery) != nil {
                  LibraryExcludedResults(results: removed, remaining: listing.visible.count, query: $model.shelfQuery)
                } else if listing.visible.isEmpty {
                  emptyState(activeTag: listing.activeTag, search: listing.query)
                }
                if !listing.visible.isEmpty { grid(listing, viewport: geometry.size, scroll: scroll) }
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
          }
          .defaultScrollAnchor(.top)
        }
        .id(listing.scope)
      }
    }
    .onChange(of: listing.tagOptions) { _, _ in requiredTag = listing.activeTag }
    .task(id: input) { await listings.resolve(input) }
    .task(id: request) {
      let loaded = await request.load(from: model.store, cache: model.galleryAspectCache,
        prioritizing: listing.visibleIDs) { page in
        if page.contains(where: { aspectRatios[$0.key] != $0.value }) {
          aspectRatios.merge(page) { _, new in new }
        }
      }
      if let loaded, !Task.isCancelled, aspectRatios != loaded { aspectRatios = loaded }
    }
  }

  private func grid(_ listing: LibraryGalleryListing, viewport: CGSize, scroll: ScrollViewProxy) -> some View {
    let grid = listings.grid(for: listing, ratios: aspectRatios, size: .island(width: viewport.width))
    return LibraryMasonryGrid(grid: grid, viewportHeight: viewport.height, ids: listing.visibleIDs,
      selectedID: nil, reposition: { anchor in
        scroll.scrollTo(ShelfGalleryLayout.Plan.Marker.canvas, anchor: anchor)
      }) { tile, priority in
        let item = listing.visible[tile.index]
        let asset = Asset(item: item, kind: ShelfGalleryCategory.kind(of: item),
          file: model.displayURL(for: item), priority: priority)
        return card(asset, query: listing.query, width: grid.plan.columnWidth, mediaHeight: tile.mediaHeight)
      }
      .id(ShelfGalleryLayout.Plan.Marker.canvas)
  }

  private func card(_ asset: Asset, query: ShelfGalleryQuery, width: CGFloat, mediaHeight: CGFloat) -> some View {
    let item = asset.item
    let pinned = model.isPinned(item.id)
    let issue = LibraryMediaIssue.check(asset.file, kind: asset.kind)
    let showsCaptionOnHover = asset.kind == .images || asset.kind == .videos
    let caption = ShelfSearchCaption(query: query, kind: asset.kind, title: item.title,
      textWidth: width - (asset.kind == .images ? 72 : 46), mediaHeight: mediaHeight,
      baseline: showsCaptionOnHover ? ShelfCaptionLayout.islandHeight : ShelfGalleryLayout.defaultChromeHeight,
      available: issue == nil)

    let preview = media(asset, height: mediaHeight, issue: issue)
      .frame(width: width, height: mediaHeight)
      .clipped()
    return preview.shelfCardCaption(onHoverOnly: showsCaptionOnHover,
      height: caption.height, imageHeight: asset.kind == .images ? mediaHeight : nil) { revealed in
      HStack(spacing: 6) {
        if asset.kind == .notes {
          ShelfNoteFooter(item: item).font(.caption.weight(.medium))
        } else {
          caption.label(item, revealed: revealed, tags: prompts.imageTags[item.id] ?? [],
            description: prompts.savedImageDescriptions[item.id])
            .font(.caption.weight(.medium))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        if asset.kind == .images && (asset.file != nil || pinned) {
          let reason = model.pinActionUnavailableReason(for: item.id, imageIssue: issue?.help)
          Button {
            if pinned { model.unpin(item.id) } else { model.pin(item) }
          } label: {
            WorkbenchGlyph(pinned ? .pin : .pinOutline, size: 13).frame(width: 20, height: 24)
              .foregroundStyle(pinned ? .primary : .secondary)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .disabled(reason != nil)
          .help(reason ?? (pinned ? "取消固定，保留灵感库原图" : "固定到图钉栏"))
          .accessibilityLabel(pinned ? "取消固定图片" : "固定图片")
        }
        Menu {
          assetActions(asset, issue: issue)
        } label: {
          WorkbenchGlyph(.more, size: 13).frame(width: 22, height: 24)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("素材操作")
        .accessibilityLabel("素材操作 · \(item.title)")
      }
      .padding(.horizontal, 9)
    }
    .background(LibraryStyle.card, in: RoundedRectangle(cornerRadius: LibraryStyle.cardCorner))
    .clipShape(RoundedRectangle(cornerRadius: LibraryStyle.cardCorner))
    .overlay {
      RoundedRectangle(cornerRadius: LibraryStyle.cardCorner)
        .strokeBorder(LibraryStyle.stroke)
        .allowsHitTesting(false)
    }
    .contextMenu { assetActions(asset, issue: issue) }
  }

  @ViewBuilder private func media(_ asset: Asset, height: CGFloat, issue: LibraryMediaIssue?) -> some View {
    let preview = Group {
      if let issue {
        UnavailableGalleryThumbnail(kind: asset.kind, help: issue.help)
          .frame(height: height)
          .background(.black.opacity(0.24))
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("\(asset.item.title)，\(issue.help)")
      } else {
        previewButton(asset, height: height)
      }
    }
    if let file = asset.file, issue != .unreadable {
      preview.onDrag { folders.dragProvider(for: asset.item, file: file) }
    } else {
      preview
    }
  }

  private func previewButton(_ asset: Asset, height: CGFloat) -> some View {
    let opensFile = asset.kind == .files || asset.kind == .videos
    return Button {
      if let file = asset.file {
        if asset.kind == .images { model.previewPinnedImage(asset.id) } else { model.open(file) }
      } else if asset.item.text != nil {
        inspectNote(asset.item)
      } else {
        model.error = "素材不可用，请重新导入。"
      }
    } label: {
      ZStack {
        Rectangle().fill(.black.opacity(0.24))
        if asset.kind == .images {
          GalleryThumbnail(file: asset.file, revision: model.assetRevision, priority: asset.priority)
            .accessibilityHidden(true)
        } else if asset.kind == .videos {
          LibraryVideoPoster(file: asset.file, revision: model.assetRevision) { ratio in
            listings.recordVideoAspect(ratio, filename: asset.item.filename)
          }
        } else if asset.kind == .notes {
          ShelfNotePreview(item: asset.item)
        } else {
          WorkbenchGlyph(.document, size: 22)
            .foregroundStyle(.secondary)
        }
      }
      .frame(height: height)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(opensFile ? "用默认应用打开" : "预览")
    .accessibilityLabel(opensFile ? "打开 \(asset.item.title)" : "预览 \(asset.item.title)")
  }

  @ViewBuilder private func assetActions(_ asset: Asset, issue: LibraryMediaIssue?) -> some View {
    let item = asset.item
    if let issue {
      Text(issue.help)
      Divider()
    }
    if asset.kind == .images {
      let pinned = model.isPinned(item.id)
      Button(pinned ? "取消固定" : model.pinBarFull ? "固定到图钉栏（已满）" : "固定到图钉栏") {
        if pinned { model.unpin(item.id) } else { model.pin(item) }
      }
      .disabled(model.pinActionUnavailableReason(for: item.id, imageIssue: issue?.help) != nil)
      if pinned {
        let reference = model.referenceAction(for: item.id)
        Button(reference.menuTitle) { _ = model.openReference(item.id) }
          .disabled(issue != nil || !reference.available)
      }
      if item.onlineImage != nil {
        Button("保存原图到本地") { model.withLocalOriginal(item) }
          .disabled(!model.mayWrite || model.downloadingOriginals.contains(item.id))
      }
      Button("预览图片") { model.previewPinnedImage(item.id) }.disabled(issue != nil)
      Button("复制图片") { model.copyImage(item) }
        .disabled(issue != nil || model.downloadingOriginals.contains(item.id))
    }
    if asset.kind.supportsTags {
      if let source = item.sourceURL {
        Button("打开来源") { model.open(source) }
        Button("复制来源网址") { ClipboardWriter.write(source.absoluteString) }
      }
      if let description = prompts.savedImageDescriptions[item.id] {
        Button(asset.kind == .videos ? "复制视频描述" : "复制图片描述") { ClipboardWriter.write(description) }
      }
      if asset.file != nil {
        Button("编辑标签…") { prompts.editingTagsFor = item }
          .disabled(!prompts.mayEditTags)
        if asset.kind == .images && item.onlineImage == nil && prompts.needsMetadata(item) {
          Button("生成描述和标签") { prompts.describeGalleryImages([item.id]) }
            .disabled(issue != nil || prompts.isBusy || !prompts.mayEditTags)
        }
        Button(asset.kind == .videos ? "视频描述…" : "图片描述…") { prompts.present(item) }
          .disabled(issue != nil || prompts.showing)
        Divider()
      }
    }
    if asset.item.onlineImage != nil {
      Button("导出副本…") { model.export(item, move: false) }
    } else if let file = asset.file {
      let exportIssue = model.exportUnavailableReason(for: item)
      Button("打开文件") { model.open(file) }.disabled(issue == .unreadable)
      Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
      Button("导出副本…") { model.export(item, move: false) }.disabled(exportIssue != nil)
      Button("导出并移出灵感库…") { model.export(item, move: true) }.disabled(exportIssue != nil)
    } else if let value = item.text {
      Button("查看完整内容") { inspectNote(item) }
      Button("复制文字") {
        ClipboardWriter.write(value)
      }
    }
    Divider()
    Button("移入最近删除", role: .destructive) { model.remove(item) }
      .disabled(!model.mayWrite || (item.filename != nil && asset.file == nil))
  }

  @ViewBuilder private func emptyState(activeTag: String?, search: ShelfGalleryQuery) -> some View {
    let searching = !model.shelfQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    if search.needsSubject && activeTag == nil {
      LibraryEmptyState(title: "请补充想找的内容", symbol: "magnifyingglass", detail: "例如「海报，不要人像」",
        action: .init("清除搜索") { model.shelfQuery = "" })
    } else if searching && (activeTag != nil || category != .all) {
      LibraryEmptyState(title: "当前范围内没有匹配的素材", symbol: "magnifyingglass",
        action: .init("在全部素材中搜索") { category = .all; requiredTag = nil })
    } else if searching {
      LibraryEmptyState(title: "未找到匹配的素材", symbol: "magnifyingglass",
        action: .init("清除搜索") { model.shelfQuery = "" })
    } else if activeTag != nil {
      LibraryEmptyState(title: "暂无匹配的素材", symbol: "tag",
        action: .init("清除标签筛选") { requiredTag = nil })
    } else if category == .all {
      LibraryEmptyState.emptyLibrary(model: model, inWindow: false, manage: openLibraryManagement)
    } else {
      LibraryEmptyState(title: "暂无" + category.title, symbol: category.librarySymbol,
        action: .init("查看全部素材") { category = .all })
    }
  }
}

@MainActor struct ShelfGalleryFilterBar: View {
  @Binding var category: ShelfGalleryCategory
  @Binding var requiredTag: String?
  @Binding var query: String
  let tags: [String]
  let incomplete: [UUID]
  let pending: Bool
  @ObservedObject var prompts: ImagePromptCoordinator
  @FocusState private var searchFocused: Bool

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 12) {
        HStack(spacing: 2) {
          ForEach(ShelfGalleryCategory.visibleCategories, id: \.self) { filter in
            let selected = category == filter
            Button {
              category = filter
            } label: {
              Text(filter.title)
                .fontWeight(selected ? .semibold : .medium)
            }
            .buttonStyle(LibraryButtonStyle(emphasis: selected ? .tinted : .quiet,
              height: 26, padding: 10, cornerRadius: 13))
            .accessibilityAddTraits(selected ? .isSelected : [])
          }
        }
        .padding(2)
        .background(.white.opacity(0.065), in: Capsule(style: .continuous))
        .fixedSize()
        Spacer(minLength: 0)
        tagSlot
        searchField.frame(minWidth: 138, idealWidth: 154, maxWidth: 200).layoutPriority(1)
      }
      HStack(spacing: 10) {
        Menu {
          Picker("素材分类", selection: $category) {
            ForEach(ShelfGalleryCategory.visibleCategories, id: \.self) { filter in
              Text(filter.title).tag(filter)
            }
          }
        } label: {
          WorkbenchSymbol.filter.label(category.title)
        }
        .menuStyle(.borderlessButton)
        .help("素材分类")
        .accessibilityLabel("素材分类 · \(category.title)")
        .fixedSize()
        tagSlot
        searchField.frame(minWidth: 108, idealWidth: 154, maxWidth: 200).layoutPriority(1)
      }
    }
    .frame(height: 30)
  }

  // Keep the width used by ViewThatFits independent of the selected tag and category.
  private var tagSlot: some View {
    Color.clear.allowsHitTesting(false)
      .frame(minWidth: 84, idealWidth: 88, maxWidth: 120)
      .overlay(alignment: .trailing) { tagMenu }
  }

  @ViewBuilder private var tagMenu: some View {
    if category.canFilterTags {
      let scope = category == .all ? "图片和视频" : category.title
      let empty = category == .videos && tags.isEmpty
      let help = empty ? "暂无视频标签" : requiredTag.map { "筛选\(scope)标签 · \($0)" } ?? "筛选\(scope)标签"
      Menu {
        if category != .videos {
          Button("补全图片描述和标签") { prompts.describeGalleryImages(incomplete) }
            .disabled(incomplete.isEmpty || prompts.isBusy || !prompts.mayEditTags)
          Divider()
        }
        Picker("标签", selection: $requiredTag) {
          Text("所有标签").tag(String?.none)
          ForEach(tags, id: \.self) { tag in
            Text(verbatim: tag).tag(Optional(tag))
          }
        }
        .pickerStyle(.inline)
      } label: {
        HStack(spacing: 5) {
          if let requiredTag {
            Text(verbatim: requiredTag).lineLimit(1).truncationMode(.tail)
          } else {
            Image(systemName: "tag")
            Text("标签")
          }
          Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
        }
      }
      .menuStyle(.button).menuIndicator(.hidden)
      .buttonStyle(LibraryButtonStyle(
        emphasis: requiredTag == nil ? .quiet : .tinted, height: 28, padding: 7, cornerRadius: 14))
      .frame(maxWidth: requiredTag == nil ? 76 : 120, alignment: .trailing)
      .disabled(empty)
      .help(help)
      .accessibilityLabel(help)
    }
  }

  private var searchField: some View {
    WorkbenchSearchField(query: $query, focused: $searchFocused, location: .island, pending: pending,
      searchesTags: category.canFilterTags)
  }
}
