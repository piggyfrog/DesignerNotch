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
  @State private var review: FolderReviewResults?
  @State private var chosen: Set<UUID>?
  @State private var previewing: ShelfItem?
  @State private var failure: String?
  @State private var requestedDescriptions = false

  private var request: FolderReviewRequest {
    FolderReviewRequest(folder: folder, items: model.items, assignments: folders.assignments,
      tags: prompts.imageTags, descriptions: prompts.savedImageDescriptions, revision: model.assetRevision,
      canDescribe: prompts.installed && prompts.available)
  }

  var body: some View {
    let input = request
    let pending = review?.request != input
    let selected = chosen ?? review?.unfiled ?? []
    let generating = requestedDescriptions && prompts.job == .gallery

    VStack(alignment: .leading, spacing: 12) {
      WorkbenchFittingText("走查 \(folder.name)").font(.title3.weight(.semibold))
      WorkbenchFittingText(folder.description, lines: 4, truncation: .tail)
        .font(.callout).foregroundStyle(LibraryStyle.muted).textSelection(.enabled)
      LibraryStyle.divider
      if let review {
        results(review, selected: selected)
          .disabled(pending)
        if !review.missing.isEmpty || generating {
          HStack(spacing: 8) {
            if generating {
              ProgressView().controlSize(.small)
              Button("停止生成") {
                if prompts.job == .gallery { prompts.cancelMetadataGeneration() }
              }
              .buttonStyle(.link)
            } else {
              Button("补全 \(review.missing.count) 张图片描述") {
                guard review.request == request else { return }
                requestedDescriptions = true
                prompts.describeGalleryImages(review.missing)
              }
              .buttonStyle(.link)
              .disabled(pending || prompts.isBusy || !prompts.mayEditTags)
            }
          }
        }
      } else {
        ProgressView("正在匹配图片").controlSize(.small).font(.caption)
          .frame(maxWidth: .infinity, minHeight: 160)
      }
      if requestedDescriptions, let status = prompts.metadataActivity ?? prompts.pinnedDescriptionStatus {
        Text(status).font(.caption).monospacedDigit().foregroundStyle(.secondary)
      }
      if let failure { Text(failure).font(.caption).foregroundStyle(.orange) }
      LibraryStyle.divider
      HStack(spacing: 10) {
        if let review, !review.ids.isEmpty {
          let filed = selected.subtracting(review.unfiled).count
          Text("已选 \(selected.count) 张").font(.caption).foregroundStyle(LibraryStyle.muted)
          if filed > 0 {
            Text("\(filed) 张将移出原文件夹").font(.caption).foregroundStyle(LibraryStyle.accent)
          }
          if pending { ProgressView().controlSize(.small) }
        }
        Spacer()
        Button("取消", action: cancel).keyboardShortcut(.cancelAction)
          .buttonStyle(LibraryButtonStyle())
        Button("移入文件夹") {
          guard let review, review.request == request, !selected.isEmpty,
            selected.isSubset(of: review.ids) else { return }
          do {
            try folders.move(selected, into: folder)
            didMove()
          } catch { failure = error.localizedDescription }
        }
        .keyboardShortcut(.defaultAction)
        .buttonStyle(LibraryButtonStyle(emphasis: .primary))
        .disabled(pending || selected.isEmpty || !folders.canEdit || generating)
      }
    }
    .padding(22).frame(width: 620)
    .background(LibraryStyle.chrome)
    .task(id: input) {
      guard review?.request != input else { return }
      if review != nil {
        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
      }
      guard let latest = await input.resolve(in: model), !Task.isCancelled, input == request else { return }
      if chosen != nil { chosen = latest.selection(retaining: chosen, from: review) }
      review = latest
    }
    .sheet(item: $previewing) { item in
      PinnedImagePreview(model: model, prompts: prompts, item: item,
        dismissPreview: { previewing = nil }, size: CGSize(width: 580, height: 410))
    }
  }

  @ViewBuilder private func results(_ review: FolderReviewResults, selected: Set<UUID>) -> some View {
    if review.candidates.isEmpty {
      LibraryEmptyState(title: "未找到匹配图片", symbol: "magnifyingglass")
        .frame(maxWidth: .infinity, minHeight: 160)
    } else {
      HStack(spacing: 6) {
        Text("\(review.candidates.count) 张候选").font(.subheadline.weight(.medium))
        Spacer()
        if !review.unfiled.isEmpty && review.unfiled != review.ids {
          Button("仅选未归类") { chosen = review.unfiled }
            .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 24))
            .disabled(selected == review.unfiled)
        }
        Button(selected == review.ids ? "取消全选" : "全选") {
          chosen = selected == review.ids ? [] : review.ids
        }.buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 24))
      }
      ScrollView {
        LazyVStack(spacing: 6) {
          ForEach(review.candidates) { candidate in
            row(candidate, review: review, selected: selected.contains(candidate.id))
          }
        }
      }
      .frame(minHeight: 120, idealHeight: min(328, CGFloat(review.candidates.count) * 70), maxHeight: 328)
    }
  }

  private func row(_ candidate: InspirationFolderMatcher.Candidate,
    review: FolderReviewResults, selected: Bool) -> some View {
    let item = candidate.item
    let current = review.request.assignments[item.id].flatMap { folders.folder($0)?.name }
    let selection = Binding(get: { selected }, set: { value in
      if chosen == nil { chosen = review.unfiled }
      if value { chosen?.insert(item.id) } else { chosen?.remove(item.id) }
    })
    return HStack(spacing: 10) {
      Toggle(item.title, isOn: selection)
        .toggleStyle(.checkbox).labelsHidden().accessibilityLabel(item.title)
      Button { previewing = item } label: {
        GalleryThumbnail(file: model.displayURL(for: item), revision: model.assetRevision)
          .frame(width: 56, height: 48)
          .background(LibraryStyle.well, in: RoundedRectangle(cornerRadius: 5))
          .clipShape(RoundedRectangle(cornerRadius: 5))
          .contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityLabel("预览 \(item.title)").help("预览图片")
        .imageCopyMenu(item: item, model: model, enabled: model.displayURL(for: item) != nil)
      Button { selection.wrappedValue.toggle() } label: {
        HStack {
          VStack(alignment: .leading, spacing: 4) {
            WorkbenchFittingText(item.title).font(.subheadline.weight(.medium))
            Text(verbatim: candidate.summary).lineLimit(1).truncationMode(.tail)
              .font(.caption).foregroundStyle(LibraryStyle.accent)
              .help(review.evidence(for: candidate))
          }
          Spacer(minLength: 4)
          if let current {
            Label { WorkbenchFittingText(current) } icon: { Image(systemName: "folder") }
              .font(.caption).foregroundStyle(.secondary).frame(maxWidth: 115)
          }
        }
        .frame(minHeight: 48).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("\(selected ? "取消选择" : "选择") \(item.title)")
      .accessibilityHint(review.evidence(for: candidate))
    }
    .padding(8)
    .background(selected ? LibraryStyle.selection : LibraryStyle.card,
      in: RoundedRectangle(cornerRadius: LibraryStyle.corner))
  }
}
