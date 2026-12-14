import AppKit
import IslandCore
import SwiftUI

@MainActor struct InspirationGallery<Status: View>: View {
  @ObservedObject var model: WorkbenchModel
  @ObservedObject var prompts: ImagePromptCoordinator
  let inspectNote: (ShelfItem) -> Void
  @ViewBuilder let status: () -> Status

  @State private var category = ShelfGalleryCategory.all
  @State private var requiredTag: String?
  @State private var aspectRatios: [URL: CGFloat] = [:]
  @FocusState private var searchFocused: Bool

  private struct MetadataRequest: Equatable {
    let files: [URL]
    let revision: UInt64
  }

  private struct Asset: Identifiable {
    let item: ShelfItem
    let kind: ShelfGalleryCategory
    let file: URL?
    var id: UUID { item.id }
  }

  var body: some View {
    let matches = model.filteredItems(in: category, imageTags: prompts.imageTags,
      imageDescriptions: prompts.savedImageDescriptions, requiredTag: requiredTag).map {
      Asset(item: $0, kind: ShelfGalleryCategory.kind(of: $0), file: model.url(for: $0))
    }
    let images = model.items.filter { ShelfGalleryCategory.kind(of: $0) == .images }
    let files = images.compactMap { model.url(for: $0) }
    let incomplete = images.filter(prompts.needsMetadata).map(\.id)
    let tags = Set(images.flatMap { prompts.imageTags[$0.id] ?? [] })
      .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    let request = MetadataRequest(files: files, revision: model.assetRevision)

    VStack(spacing: 12) {
      filterBar(tags: tags, incomplete: incomplete)
      GeometryReader { geometry in
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            status()
            if prompts.showsModelInstallation {
              PromptModelInstallationView(coordinator: prompts)
            } else if let message = prompts.pinnedDescriptionStatus {
              HStack(spacing: 8) {
                Text(message).font(.caption).foregroundStyle(.secondary)
                if prompts.isDescribingPinnedImages || prompts.isProcessingImports {
                  Button("取消") { prompts.cancelPinnedImageDescriptions() }.font(.caption)
                }
              }
            }
            if matches.isEmpty {
              emptyState(hasAssets: !model.galleryItems.isEmpty)
            } else {
              grid(matches, width: geometry.size.width)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.top)
      }
    }
    .onChange(of: category) { _, value in
      if value != .all && value != .images { requiredTag = nil }
    }
    .onChange(of: tags) { _, value in
      if let requiredTag, !value.contains(requiredTag) { self.requiredTag = nil }
    }
    .task(id: request) {
      var ratios: [URL: CGFloat] = [:]
      for file in request.files {
        guard !Task.isCancelled else { return }
        ratios[file] = await ThumbnailPipeline.shared.metadata(file)?.aspectRatio
      }
      if !Task.isCancelled { aspectRatios = ratios }
    }
  }

  private func filterBar(tags: [String], incomplete: [UUID]) -> some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 12) {
        HStack(spacing: 4) {
          ForEach(ShelfGalleryCategory.visibleCategories, id: \.self) { filter in
            let selected = category == filter
            Button {
              category = filter
            } label: {
              Text(filter.title)
                .font(.subheadline.weight(selected ? .semibold : .medium))
                .foregroundStyle(selected ? LibraryStyle.accent : LibraryStyle.muted)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(selected ? LibraryStyle.selection : .clear,
                  in: RoundedRectangle(cornerRadius: LibraryStyle.corner))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
          }
        }
        .fixedSize()
        Spacer(minLength: 0)
        tagMenu(tags: tags, incomplete: incomplete)
        searchField.frame(minWidth: 138, idealWidth: 166, maxWidth: 200)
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
        tagMenu(tags: tags, incomplete: incomplete)
        searchField
      }
    }
    .frame(height: 30)
  }

  private func tagMenu(tags: [String], incomplete: [UUID]) -> some View {
    Menu {
      Button("补全图片描述和标签") { prompts.describeGalleryImages(incomplete) }
        .disabled(incomplete.isEmpty || prompts.isBusy)
      Divider()
      Button("所有标签") { requiredTag = nil }
      ForEach(tags, id: \.self) { tag in
        Button(tag) {
          category = .images
          requiredTag = tag
        }
      }
    } label: {
      WorkbenchSymbol.tag.label(requiredTag ?? "标签")
    }
    .menuStyle(.borderlessButton)
    .accessibilityLabel(requiredTag.map { "图片标签 · \($0)" } ?? "图片标签")
    .fixedSize()
  }

  private var searchField: some View {
    HStack(spacing: 8) {
      WorkbenchGlyph(.search)
        .foregroundStyle(LibraryStyle.muted).accessibilityHidden(true)
      TextField("搜索灵感", text: $model.shelfQuery)
        .textFieldStyle(.plain)
        .accessibilityLabel("搜索灵感")
        .focused($searchFocused)
        .onChange(of: searchFocused) { _, focused in
          if focused, !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        }
      if !model.shelfQuery.isEmpty {
        Button {
          model.shelfQuery = ""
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

  private func grid(_ assets: [Asset], width: CGFloat) -> some View {
    let ratios: [CGFloat?] = assets.map { asset in
      switch asset.kind {
      case .images: asset.file.flatMap { aspectRatios[$0] } ?? 1
      case .videos: CGFloat(16.0 / 9)
      default: nil
      }
    }
    let plan = ShelfGalleryLayout.plan(width: width, aspectRatios: ratios)
    let placements = Dictionary(uniqueKeysWithValues: plan.placements.map { (assets[$0.index].id, $0) })
    return HStack(alignment: .top, spacing: ShelfGalleryLayout.defaultSpacing) {
      ForEach(plan.columns.indices, id: \.self) { column in
        LazyVStack(spacing: ShelfGalleryLayout.defaultSpacing) {
          ForEach(plan.columns[column].map { assets[$0.index] }) { asset in
            if let placement = placements[asset.id] {
              card(asset, width: plan.columnWidth, mediaHeight: placement.mediaHeight)
            }
          }
        }
        .frame(width: plan.columnWidth)
      }
    }
  }

  private func card(_ asset: Asset, width: CGFloat, mediaHeight: CGFloat) -> some View {
    let item = asset.item
    let pinned = model.isPinned(item.id)
    let canPin = model.canPin(item)
    let showsCaptionOnHover = asset.kind == .images || asset.kind == .videos

    let preview = media(asset, height: mediaHeight)
      .frame(width: width, height: mediaHeight)
      .clipped()
    return preview.shelfCardCaption(onHoverOnly: showsCaptionOnHover) {
      HStack(spacing: 6) {
        Text(item.title)
          .font(.caption.weight(.medium))
          .lineLimit(1).truncationMode(.middle)
          .frame(maxWidth: .infinity, alignment: .leading)
          .help(item.title)
        if canPin {
          Button {
            if pinned { model.unpin(item.id) } else { model.pin(item) }
          } label: {
            WorkbenchGlyph(pinned ? .pin : .pinOutline, size: 13).frame(width: 20, height: 24)
              .foregroundStyle(pinned ? .primary : .secondary)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .help(pinned ? "取消固定" : "固定到图片栏")
          .accessibilityLabel(pinned ? "取消固定图片" : "固定图片")
        }
        Menu {
          assetActions(asset)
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
      .frame(height: showsCaptionOnHover ? 30 : ShelfGalleryLayout.defaultChromeHeight)
    }
    .background(LibraryStyle.card, in: RoundedRectangle(cornerRadius: LibraryStyle.cardCorner))
    .clipShape(RoundedRectangle(cornerRadius: LibraryStyle.cardCorner))
    .overlay {
      RoundedRectangle(cornerRadius: LibraryStyle.cardCorner)
        .strokeBorder(LibraryStyle.stroke)
        .allowsHitTesting(false)
    }
    .contextMenu { assetActions(asset) }
  }

  @ViewBuilder private func media(_ asset: Asset, height: CGFloat) -> some View {
    let preview = Button {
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
    .help(asset.kind == .files || asset.kind == .videos ? "打开文件" : "预览")
    .accessibilityLabel(asset.kind == .files || asset.kind == .videos
      ? "打开 \(asset.item.title)" : "预览 \(asset.item.title)")

    if let file = asset.file {
      preview.onDrag { ShelfDragProvider.make(file: file, title: asset.item.title) }
    } else {
      preview
    }
  }

  @ViewBuilder private func assetActions(_ asset: Asset) -> some View {
    let item = asset.item
    if let file = asset.file {
      if model.canPin(item) {
        Button(model.isPinned(item.id) ? "取消固定" : "固定到图片栏") {
          if model.isPinned(item.id) { model.unpin(item.id) } else { model.pin(item) }
        }
        if model.isPinned(item.id) {
          Button("打开悬浮参考图") { _ = model.openReference(item.id) }
        }
        Button("预览图片") { model.previewPinnedImage(item.id) }
        Button("复制图片") { model.copyImage(item) }
        if let source = item.sourceURL {
          Button("打开来源") { model.open(source) }
          Button("复制来源网址") { ClipboardWriter.write(source.absoluteString) }
        }
        Button("编辑标签…") { prompts.editingTagsFor = item }
          .disabled(!prompts.mayEditTags)
        if prompts.needsMetadata(item) {
          Button("生成描述和标签") { prompts.describeGalleryImages([item.id]) }
            .disabled(prompts.isBusy)
        }
        if let description = prompts.savedImageDescriptions[item.id] {
          Button("复制图片描述") { ClipboardWriter.write(description) }
        }
        Button("图片描述…") { prompts.present(item) }
        Divider()
      }
      Button("打开文件") { model.open(file) }
      Button("在 Finder 显示") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
      Button("复制到…") { model.export(item, move: false) }
      Button("移出暂存副本…") { model.export(item, move: true) }
    } else if let value = item.text {
      Button("查看完整内容") { inspectNote(item) }
      Button("复制文字") {
        ClipboardWriter.write(value)
      }
    }
    Divider()
    Button("移除素材", role: .destructive) { model.remove(item) }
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
