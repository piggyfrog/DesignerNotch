import IslandCore
import SwiftUI

@MainActor struct InspirationFolderEditor: View {
  let original: InspirationFolder?
  let folderStore: InspirationFolders
  let didSave: (InspirationFolder) -> Void
  let cancel: () -> Void
  @State private var name = ""
  @State private var description = ""
  @State private var failure: String?
  @FocusState private var nameFocused: Bool
  @FocusState private var descriptionFocused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(original == nil ? "新建文件夹" : "编辑文件夹").font(.title3.weight(.semibold))
      VStack(alignment: .leading, spacing: 7) {
        Text("名称").font(.caption.weight(.medium)).foregroundStyle(LibraryStyle.muted)
        TextField("文件夹名称", text: $name)
          .accessibilityLabel("文件夹名称").focused($nameFocused)
          .padding(9).libraryField(focused: nameFocused)
      }
      VStack(alignment: .leading, spacing: 7) {
        Text("描述").font(.caption.weight(.medium)).foregroundStyle(LibraryStyle.muted)
        TextField("例如：冷色调的几何海报，带圆环和渐变", text: $description, axis: .vertical)
          .accessibilityLabel("文件夹描述").lineLimit(3...5)
          .padding(9).libraryField(focused: descriptionFocused)
          .focused($descriptionFocused)
      }
      .font(.callout)
      if let failure { Text(failure).font(.caption).foregroundStyle(.orange) }
      HStack {
        Spacer()
        Button("取消", action: cancel).keyboardShortcut(.cancelAction)
        Button(original == nil ? "创建" : "保存") {
          do { didSave(try folderStore.save(name: name, description: description, replacing: original)) }
          catch { failure = error.localizedDescription }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .textFieldStyle(.plain)
    .padding(22).frame(width: 430)
    .background(LibraryStyle.chrome)
    .onAppear {
      name = original?.name ?? ""
      description = original?.description ?? ""
      nameFocused = true
    }
  }
}

@MainActor struct InspirationFolderReview: View {
  let folder: InspirationFolder
  @ObservedObject var model: WorkbenchModel
  @ObservedObject var prompts: ImagePromptCoordinator
  @ObservedObject var folders: InspirationFolders
  let didMove: () -> Void
  let cancel: () -> Void
  @State private var excluded = Set<UUID>()
  @State private var previewing: ShelfItem?
  @State private var failure: String?
  @State private var requestedDescriptions = false

  var body: some View {
    let images = model.items.filter { folders.folderID(for: $0.id) != folder.id && (model.canPin($0) || $0.onlineImage != nil) }
    let missing = images.filter { prompts.savedImageDescriptions[$0.id] == nil }.map(\.id)
    let candidates = InspirationFolderMatcher(description: folder.description)
      .candidates(for: images, tags: prompts.imageTags, descriptions: prompts.savedImageDescriptions)
    let candidateIDs = Set(candidates.map(\.id))
    let selected = candidateIDs.subtracting(excluded)

    VStack(alignment: .leading, spacing: 12) {
      WorkbenchFittingText("走查 \(folder.name)").font(.title3.weight(.semibold))
      WorkbenchFittingText(folder.description, lines: 4, truncation: .tail)
        .font(.callout).foregroundStyle(LibraryStyle.muted).textSelection(.enabled)
      LibraryStyle.divider
      if candidates.isEmpty {
        LibraryEmptyState(title: "未找到匹配图片", symbol: "magnifyingglass")
          .frame(maxWidth: .infinity, minHeight: 160)
      } else {
        HStack {
          Text("\(candidates.count) 张候选").font(.subheadline.weight(.medium))
          Spacer()
          Button(selected.isEmpty ? "全选" : "取消全选") {
            excluded = selected.isEmpty ? [] : candidateIDs
          }.buttonStyle(.link)
        }
        ScrollView {
          LazyVStack(spacing: 6) {
            ForEach(candidates) { candidate in
              row(candidate)
            }
          }
        }
        .frame(minHeight: 120, idealHeight: min(328, CGFloat(candidates.count) * 70), maxHeight: 328)
      }
      if !missing.isEmpty, prompts.installed && prompts.available {
        HStack(spacing: 8) {
          Button("补全 \(missing.count) 张图片描述") {
            requestedDescriptions = true
            prompts.describeGalleryImages(missing)
          }
          .buttonStyle(.link).disabled(prompts.isBusy || !prompts.mayEditTags)
          if requestedDescriptions && prompts.isBusy { ProgressView().controlSize(.small) }
        }
      }
      if requestedDescriptions, let status = prompts.pinnedDescriptionStatus {
        Text(status).font(.caption).foregroundStyle(.secondary)
      }
      if let failure { Text(failure).font(.caption).foregroundStyle(.orange) }
      LibraryStyle.divider
      HStack {
        if !selected.isEmpty { Text("已选 \(selected.count) 张").font(.caption).foregroundStyle(.secondary) }
        Spacer()
        Button("取消", action: cancel).keyboardShortcut(.cancelAction)
        Button("移入文件夹") {
          do {
            try folders.move(selected, into: folder)
            didMove()
          } catch { failure = error.localizedDescription }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(selected.isEmpty || !folders.canEdit || requestedDescriptions && prompts.isBusy)
      }
    }
    .padding(22).frame(width: 620)
    .background(LibraryStyle.chrome)
    .sheet(item: $previewing) { item in
      PinnedImagePreview(model: model, prompts: prompts, item: item,
        dismissPreview: { previewing = nil }, size: CGSize(width: 580, height: 410))
    }
  }

  private func row(_ candidate: InspirationFolderMatcher.Candidate) -> some View {
    let item = candidate.item
    let current = folders.folderID(for: item.id).flatMap { folders.folder($0)?.name }
    return HStack(spacing: 10) {
      Toggle(isOn: Binding(
        get: { !excluded.contains(item.id) },
        set: { if $0 { excluded.remove(item.id) } else { excluded.insert(item.id) } })
      ) {
        Text(item.title)
      }
      .toggleStyle(.checkbox).labelsHidden().accessibilityLabel(item.title)
      Button { previewing = item } label: {
        GalleryThumbnail(file: model.displayURL(for: item), revision: model.assetRevision)
          .frame(width: 56, height: 48)
          .background(LibraryStyle.well, in: RoundedRectangle(cornerRadius: 5))
          .clipShape(RoundedRectangle(cornerRadius: 5))
          .contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityLabel("预览 \(item.title)").help("预览图片")
        .imageCopyMenu(item: item, model: model, enabled: model.displayURL(for: item) != nil)
      VStack(alignment: .leading, spacing: 4) {
        WorkbenchFittingText(item.title).font(.subheadline.weight(.medium))
        WorkbenchFittingText(candidate.terms.joined(separator: " · "), truncation: .tail)
          .font(.caption).foregroundStyle(LibraryStyle.accent)
      }
      Spacer(minLength: 4)
      if let current {
        Label { WorkbenchFittingText(current) } icon: { Image(systemName: "folder") }
          .font(.caption).foregroundStyle(.secondary).frame(maxWidth: 115)
      }
    }
    .padding(8)
    .background(LibraryStyle.card, in: RoundedRectangle(cornerRadius: LibraryStyle.corner))
  }
}
