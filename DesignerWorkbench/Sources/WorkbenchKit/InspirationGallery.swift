import AppKit
import IslandCore
import SwiftUI

@MainActor struct InspirationGallery<Status: View>: View {
  @ObservedObject var model: WorkbenchModel
  @ObservedObject var prompts: ImagePromptCoordinator
  let inIsland: Bool
  let inspectNote: (ShelfItem) -> Void
  @ViewBuilder let status: () -> Status

  @State private var category = ShelfGalleryCategory.all
  @State private var listings = LibraryGalleryListing.Cache()
  @State private var requiredTag: String?
  @State private var aspectRatios: [String: CGFloat] = [:]

  private struct Asset: Identifiable {
    let item: ShelfItem
    let kind: ShelfGalleryCategory
    let file: URL?
    var id: UUID { item.id }
  }

  var body: some View {
    let listing = listings.listing(for: .init(
      items: model.items, pinnedIDs: [], assignments: [:], presentation: .island(category, requiredTag: requiredTag),
      search: model.shelfQuery, tags: prompts.imageTags, descriptions: prompts.savedImageDescriptions,
      revision: model.assetRevision))
    let request = listing.aspectRequest

    VStack(spacing: 12) {
      ShelfGalleryFilterBar(category: $category,
        requiredTag: Binding(get: { listing.activeTag }, set: { requiredTag = $0 }),
        query: $model.shelfQuery, tags: listing.tagOptions, incomplete: listing.incompleteImages, prompts: prompts)
      GeometryReader { geometry in
        WorkbenchScrollView(surface: .black, inset: 0, reach: inIsland ? 16 : 0) {
          VStack(alignment: .leading, spacing: 12) {
            status()
            if prompts.showsModelInstallation {
              PromptModelInstallationView(coordinator: prompts)
            } else if let message = prompts.pinnedDescriptionStatus {
              HStack(spacing: 8) {
                Text(message).font(.caption).foregroundStyle(.secondary)
                if prompts.isGeneratingMetadata {
                  Button("取消") { prompts.cancelMetadataGeneration() }.font(.caption)
                }
              }
            }
            if listing.visible.isEmpty {
              emptyState(hasAssets: !listing.counts.isEmpty)
            } else {
              grid(listing, width: geometry.size.width)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.top)
      }
    }
    .onChange(of: listing.tagOptions) { _, _ in requiredTag = listing.activeTag }
    .task(id: request) {
      if let loaded = await request.load(from: model.store), !Task.isCancelled { aspectRatios = loaded }
    }
  }

  private func grid(_ listing: LibraryGalleryListing, width: CGFloat) -> some View {
    let plan = ShelfGalleryLayout.plan(width: width, aspectRatios: listing.aspects(using: aspectRatios))
    return HStack(alignment: .top, spacing: ShelfGalleryLayout.defaultSpacing) {
      ForEach(plan.columns.indices, id: \.self) { column in
        LazyVStack(spacing: ShelfGalleryLayout.defaultSpacing) {
          ForEach(plan.tiles(in: column, items: listing.visible)) { tile in
            let asset = Asset(item: tile.item, kind: ShelfGalleryCategory.kind(of: tile.item),
              file: model.displayURL(for: tile.item))
            card(asset, width: plan.columnWidth, mediaHeight: tile.mediaHeight)
          }
        }
        .frame(width: plan.columnWidth)
      }
    }
  }

  private func card(_ asset: Asset, width: CGFloat, mediaHeight: CGFloat) -> some View {
    let item = asset.item
    let pinned = model.isPinned(item.id)
    let issue = LibraryMediaIssue.check(asset.file, kind: asset.kind)
    let showsCaptionOnHover = asset.kind == .images || asset.kind == .videos

    let preview = media(asset, height: mediaHeight, issue: issue)
      .frame(width: width, height: mediaHeight)
      .clipped()
    return preview.shelfCardCaption(onHoverOnly: showsCaptionOnHover,
      height: showsCaptionOnHover ? 30 : ShelfGalleryLayout.defaultChromeHeight,
      imageHeight: asset.kind == .images ? mediaHeight : nil) {
      HStack(spacing: 6) {
        WorkbenchFittingText(item.title).font(.caption.weight(.medium))
          .frame(maxWidth: .infinity, alignment: .leading)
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
      preview.onDrag { ShelfDragProvider.make(item: asset.item, file: file, pipeline: model.onlineImages) }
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
          GalleryThumbnail(file: asset.file, revision: model.assetRevision)
            .accessibilityHidden(true)
        } else if asset.kind == .videos {
          LibraryVideoPoster(file: asset.file, revision: model.assetRevision, cropsToFill: true)
        } else if asset.kind == .notes {
          VStack(alignment: .leading, spacing: 6) {
            WorkbenchGlyph(.text, size: 15)
            Text(asset.item.text ?? asset.item.title)
              .font(.caption).lineLimit(2)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(10)
          .foregroundStyle(.secondary)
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
        if asset.kind == .images {
          Button("图片描述…") { model.withLocalOriginal(item) { prompts.present($0) } }.disabled(issue != nil)
        }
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

  private func emptyState(hasAssets: Bool) -> some View {
    VStack(spacing: 9) {
      WorkbenchGlyph(hasAssets ? .search : .library, size: 23)
        .accessibilityHidden(true)
      Text(hasAssets ? "未找到素材" : "灵感库为空").font(.subheadline)
    }
    .foregroundStyle(.secondary)
    .frame(maxWidth: .infinity)
    .padding(.vertical, 32)
  }
}

@MainActor struct ShelfGalleryFilterBar: View {
  @Binding var category: ShelfGalleryCategory
  @Binding var requiredTag: String?
  @Binding var query: String
  let tags: [String]
  let incomplete: [UUID]
  @ObservedObject var prompts: ImagePromptCoordinator
  @FocusState private var searchFocused: Bool

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 12) {
        HStack(spacing: 4) {
          ForEach(ShelfGalleryCategory.visibleCategories, id: \.self) { filter in
            let selected = category == filter
            Button {
              category = filter
            } label: {
              Text(filter.title)
                .fontWeight(selected ? .semibold : .medium)
            }
            .buttonStyle(LibraryButtonStyle(emphasis: selected ? .selected : .quiet, padding: 10))
            .accessibilityAddTraits(selected ? .isSelected : [])
          }
        }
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
        if let requiredTag {
          Text(verbatim: requiredTag).lineLimit(1).truncationMode(.tail)
        } else {
          WorkbenchSymbol.tag.label("标签")
        }
      }
      .menuStyle(.borderlessButton)
      .padding(.leading, requiredTag == nil ? 0 : 7)
      .frame(maxWidth: requiredTag == nil ? 64 : 120)
      .frame(height: 28)
      .background(requiredTag == nil ? Color.clear : LibraryStyle.selection,
        in: RoundedRectangle(cornerRadius: LibraryStyle.corner))
      .disabled(empty)
      .help(help)
      .accessibilityLabel(help)
    }
  }

  private var searchField: some View {
    HStack(spacing: 8) {
      WorkbenchGlyph(.search)
        .foregroundStyle(LibraryStyle.muted).accessibilityHidden(true)
      TextField("搜索灵感", text: $query)
        .textFieldStyle(.plain)
        .accessibilityLabel("搜索灵感")
        .accessibilityHint(category.canFilterTags ? "可按名称、标签或素材描述搜索" : "")
        .focused($searchFocused)
        .onChange(of: searchFocused) { _, focused in
          if focused, !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        }
      if !query.isEmpty {
        Button {
          query = ""
        } label: {
          WorkbenchGlyph(.closeCircle).foregroundStyle(LibraryStyle.muted)
        }
        .buttonStyle(.plain).help("清除搜索").accessibilityLabel("清除搜索")
      }
    }
    .font(.subheadline)
    .padding(.horizontal, 10)
    .frame(height: 28)
    .libraryField(focused: searchFocused, fill: .white.opacity(0.055))
  }
}
