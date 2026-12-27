import AppKit
import IslandCore
import SwiftUI

@MainActor public struct DesignerWorkbenchView: View {
  @ObservedObject private var session: WorkbenchSession
  private let acceptsDrops: Bool
  private let showsNavigation: Bool
  private let usesOwnBackground: Bool
  private let openLibraryWindow: () -> Void
  @State private var targeted = false
  public init(
    session: WorkbenchSession, acceptsDrops: Bool = true, showsNavigation: Bool = true,
    usesOwnBackground: Bool = true, openLibraryWindow: (() -> Void)? = nil
  ) {
    self.session = session
    self.acceptsDrops = acceptsDrops
    self.showsNavigation = showsNavigation
    self.usesOwnBackground = usesOwnBackground
    self.openLibraryWindow = openLibraryWindow ?? session.openInspirationLibrary
  }
  private func openLibraryManagement() {
    openLibraryWindow()
    session.libraryManagement.showing = true
  }
  public var body: some View {
    if acceptsDrops {
      WorkbenchContent(
        model: session.model, prompts: session.imagePrompts, folders: session.inspirationFolders,
        showsNavigation: showsNavigation, usesOwnBackground: usesOwnBackground,
        openLibraryWindow: openLibraryWindow, openLibraryManagement: openLibraryManagement
      )
      .onDrop(
        of: WorkbenchSession.acceptedDropTypes, isTargeted: $targeted, perform: session.acceptDrop
      )
      .overlay(
        RoundedRectangle(cornerRadius: 16).stroke(targeted ? Color.purple : .clear, lineWidth: 1))
    } else {
      WorkbenchContent(
        model: session.model, prompts: session.imagePrompts, folders: session.inspirationFolders,
        showsNavigation: showsNavigation, usesOwnBackground: usesOwnBackground,
        openLibraryWindow: openLibraryWindow, openLibraryManagement: openLibraryManagement)
    }
  }
}

@MainActor private struct WorkbenchContent: View {
  @ObservedObject var model: WorkbenchModel
  @ObservedObject var prompts: ImagePromptCoordinator
  let folders: InspirationFolders
  let showsNavigation: Bool
  let usesOwnBackground: Bool
  let openLibraryWindow: () -> Void
  let openLibraryManagement: @MainActor () -> Void
  @State private var addingInspiration = false
  @State private var addingImageURL = false
  @State private var imageAddress = ""
  @State private var inspectingNote: ShelfItem?
  @State private var showingImportRecovery = false
  @FocusState private var draftFocused: Bool
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      navigation
      if usesOwnBackground, let intent = model.latestClipboardCountdown {
        HStack {
          Text("\(intent.secondsRemaining(at: model.clipboardNow)) 秒后入库")
            .font(.caption.monospacedDigit())
          Spacer()
          Button("取消固定") { model.cancelClipboardPin(intent.id) }
            .help("取消固定和入库，保留剪贴板副本")
        }
        .padding(10)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
      }
      Group {
        if model.selectedTab == 4 {
          ClipboardLibraryView(model: model, inIsland: !usesOwnBackground)
        } else {
          InspirationGallery(model: model, prompts: prompts, folders: folders, inIsland: !usesOwnBackground,
            inspectNote: { inspectingNote = $0 }, openLibraryManagement: openLibraryManagement) {
            shelfStatus
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      if model.capturing || model.pendingImports > 0 { activityFooter }
    }
    .padding(.horizontal, 18)
    .padding(.top, 12)
    .padding(.bottom, 16)
    .foregroundStyle(.primary)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background {
      if usesOwnBackground {
        if reduceTransparency {
          Color(nsColor: WorkbenchAppearance.opaqueBackground)
        } else {
          Rectangle().fill(.regularMaterial)
        }
      }
    }
    .preferredColorScheme(.dark)
    .modifier(WorkbenchErrorAlert(model: model, enabled: !addingInspiration && !addingImageURL))
    .confirmationDialog("清空灵感库和图钉栏？", isPresented: $model.confirmingClear) {
      Button("清空", role: .destructive) { model.clear() }
    }
    .sheet(item: $prompts.editingTagsFor) { item in
      ImageKeywordEditor(item: item, model: model, file: model.displayURL(for: item), revision: model.assetRevision,
        tags: prompts.imageTags[item.id]) { tags, expected in
        try prompts.saveEditedTags(tags, for: item.id, expected: expected)
      }
    }
    .sheet(isPresented: prompts.descriptionPresentation(inLibraryWindow: false)) {
      MediaDescriptionView(coordinator: prompts)
    }
    .sheet(isPresented: $addingImageURL) {
      WebMediaImportSheet(model: model, draft: $imageAddress, video: false) { _ in
        addingImageURL = false
      }
    }
    .sheet(isPresented: $addingInspiration) {
      VStack(alignment: .leading, spacing: 14) {
        Text("添加灵感").font(.headline)
        TextField("文字或链接", text: $model.draftText, axis: .vertical)
          .textFieldStyle(.roundedBorder)
          .lineLimit(3...6)
          .focused($draftFocused)
        if let error = model.error { Text(error).font(.caption).foregroundStyle(.orange) }
        HStack {
          Spacer()
          Button("取消") {
            model.error = nil
            addingInspiration = false
          }
          .keyboardShortcut(.cancelAction)
          Button("保存") {
            model.saveDraft()
            if model.draftText.isEmpty { addingInspiration = false }
          }
          .keyboardShortcut(.defaultAction)
          .disabled(model.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
      .padding(22)
      .frame(width: 380)
      .preferredColorScheme(.dark)
      .onAppear { draftFocused = true }
    }
    .sheet(item: $model.previewingImage) { item in
      let preview = model.previewPlaceholder
      PinnedImagePreview(
        model: model, prompts: prompts, item: item, placeholder: preview,
        islandSize: usesOwnBackground ? nil : preview.map { IslandPreviewLayout.size(for: $0) })
    }
    .sheet(item: $inspectingNote) { item in
      VStack(alignment: .leading, spacing: 12) {
        Text("灵感内容").font(.headline)
        ScrollView {
          Text(item.text ?? "").textSelection(.enabled).frame(
            maxWidth: .infinity, alignment: .leading)
        }
        HStack {
          LibraryCopyButton(title: "复制文字") {
            ClipboardWriter.write(item.text ?? "")
          }
          Spacer()
          Button("关闭") { inspectingNote = nil }.keyboardShortcut(.cancelAction)
        }
      }.padding(20).frame(width: 420, height: 280).preferredColorScheme(.dark)
    }
    .onChange(of: inspectingNote) { _, value in model.presentingDialog = value != nil }
    .onChange(of: draftFocused) { _, focused in
      if focused { NSApp.activate(ignoringOtherApps: true) }
    }
    .onChange(of: addingInspiration) { _, value in model.presentingDialog = value }
    .onChange(of: addingImageURL) { _, value in model.presentingDialog = value }
  }
  private var navigation: some View {
    ViewThatFits(in: .horizontal) {
      navigation(spacing: 10)
      navigation(spacing: 2)
    }
    .frame(height: 28)
  }

  private func navigation(spacing: CGFloat) -> some View {
    HStack(spacing: spacing) {
      if showsNavigation {
        Picker("工作区域", selection: $model.selectedTab) {
          Text("灵感库").tag(1)
          Text("剪贴板").tag(4)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
      }
      Spacer(minLength: 0)
      if model.clipboardPasteAvailable && model.selectedTab != 4 {
        Button {
          _ = model.importClipboard()
        } label: {
          WorkbenchGlyph(.paste, size: 14).frame(width: 16, height: 16)
        }
        .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 28, padding: 0))
        .help("粘贴并保存到剪贴板库")
        .accessibilityLabel("粘贴并保存到剪贴板库")
      }
      if model.selectedTab == 1 {
        Button(action: openLibraryWindow) {
          Image(systemName: "macwindow").font(.system(size: 14, weight: .medium))
        }
        .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 28, padding: 0))
        .help("打开灵感库窗口")
        .accessibilityLabel("打开灵感库窗口")
        Menu {
          Button("导入文件…") { model.chooseFiles() }
          Button("粘贴图片到灵感库") { model.pasteIntoInspiration() }
            .keyboardShortcut("v", modifiers: [.command, .shift])
            .disabled(!model.clipboardPasteAvailable)
          Button("从图片网址保存…") {
            imageAddress = ""
            NSApp.activate(ignoringOtherApps: true)
            addingImageURL = true
          }.disabled(model.webImportUnavailableReason(video: false) != nil)
          Button(model.screenshotAction.rawValue) { model.screenshot() }
            .disabled(model.capturing || model.sampling)
        } label: {
          WorkbenchSymbol.add.label("收图")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(!model.mayWrite)
        .accessibilityLabel("收图")
      }
      Menu {
        if model.selectedTab == 1 {
          Button("添加灵感…") {
            NSApp.activate(ignoringOtherApps: true)
            addingInspiration = true
          }
          Divider()
          Button("取色") { model.pickColor() }
            .disabled(model.colorSamplingUnavailableReason != nil)
            .help(model.colorSamplingUnavailableReason ?? "取色并保存到最近颜色")
          Divider()
        }
        Button("显示本地数据文件夹") { model.revealDataFolder() }
        if model.selectedTab == 1 {
          Divider()
          Button("清空灵感库", role: .destructive) { model.confirmingClear = true }
            .disabled(model.items.isEmpty)
        }
      } label: {
        WorkbenchGlyph(.moreCircle, size: 16)
          .frame(width: 28, height: 28)
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .fixedSize()
      .frame(width: 28, height: 28)
      .help("更多工作台操作")
      .accessibilityLabel("更多工作台操作")
    }
  }

  private var activityFooter: some View {
    HStack(spacing: 8) {
      if model.capturing {
        ProgressView().controlSize(.small).accessibilityHidden(true)
        Text("截图中")
      }
      if model.pendingImports > 0 {
        LibraryImportProgress(remaining: model.pendingImports, compact: false, cancel: model.cancelPendingImports)
      }
    }
    .font(.caption)
    .foregroundStyle(.secondary)
    .padding(.vertical, 4)
  }

  @ViewBuilder private var shelfStatus: some View {
    if let receipt = model.imageSaveReceipt,
      let item = model.store?.item(withID: receipt.itemID) {
      savedImageStatus(receipt, item: item)
    }
    if model.referenceRestoreCount > 0 {
      Button("恢复参考窗（\(model.referenceRestoreCount)）") { model.restoreReferenceWindows() }
    }
    if let notice = model.referenceNotice {
      WorkbenchFittingText(notice, lines: 2, truncation: .tail).font(.caption2).foregroundStyle(.secondary)
    }
    if let notice = model.shelfNotice {
      WorkbenchFittingText(notice, lines: 2, truncation: .tail).font(.caption2).foregroundStyle(.secondary)
    }
    if !model.recoveryItems.isEmpty {
      ImportRecoveryList(model: model, expanded: $showingImportRecovery)
    }
    if let notice = model.importRecoveryNotice {
      WorkbenchFittingText(notice, lines: 2, truncation: .tail).font(.caption2).foregroundStyle(.secondary)
    }
    if model.screenshotAction != .capture {
      captureRecoveryStatus
    } else if let notice = model.captureNotice {
      HStack {
        WorkbenchFittingText(notice, lines: 2, truncation: .tail).font(.caption2).foregroundStyle(.secondary)
        if model.capturePermissionRequired {
          Button("授权录屏") { model.requestCapturePermission() }.font(.caption2)
        }
      }
    }
    if let notice = model.colorNotice {
      Text(notice).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
    }
  }

  private var captureRecoveryStatus: some View {
    HStack(spacing: 6) {
      WorkbenchGlyph(.warning, size: 13).foregroundStyle(.orange).accessibilityHidden(true)
      WorkbenchFittingText(model.captureNotice ?? model.screenshotAction.rawValue, lines: 2, truncation: .tail)
        .font(.caption.weight(.medium))
      Spacer(minLength: 0)
      if model.captureRecoveryBlocked {
        Button("显示文件夹") { model.revealDataFolder() }
          .help("在访达中显示设计岛的数据文件夹")
      } else {
        let reason = model.recoveryWriteUnavailableReason
        Button("另存…") { model.saveRecoveredCapture() }
          .buttonStyle(LibraryButtonStyle(emphasis: .selected, height: 24, padding: 7))
          .disabled(reason != nil)
          .help(reason ?? "将截图保存到其他位置，成功后移除临时文件")
          .accessibilityLabel("另存截图")
        Button("在访达中显示") { model.revealRecoveredCapture() }
          .help("定位待另存的截图临时文件")
          .accessibilityLabel("在访达中显示待另存的截图")
      }
    }
    .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 24, padding: 5))
    .padding(.leading, 10).padding(.trailing, 5).padding(.vertical, 5)
    .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
  }

  private func savedImageStatus(_ receipt: ImageSaveReceipt, item: ShelfItem) -> some View {
    let pinned = model.isPinned(item.id)
    let issue = LibraryMediaIssue.check(model.displayURL(for: item), kind: .images)
    let tagIssue = issue?.help ?? (prompts.mayEditTags ? nil : "当前无法保存标签")
    let status: WorkbenchSymbol = pinned && !receipt.isScreenshot ? .pin : .selected
    return HStack(spacing: 6) {
      WorkbenchGlyph(issue == nil ? status : .warning, size: 13)
        .foregroundStyle(issue != nil ? Color.orange : LibraryStyle.accent)
        .accessibilityHidden(true)
      Text(issue?.help ?? receipt.title(pinned: pinned))
        .font(.caption.weight(.medium)).fixedSize(horizontal: true, vertical: false)
      WorkbenchFittingText(item.title).font(.caption).foregroundStyle(.secondary)
      Spacer(minLength: 0)
      if receipt.isScreenshot {
        let reason = model.pinActionUnavailableReason(for: item.id, imageIssue: issue?.help)
        let action = pinned ? "取消固定，保留灵感库中的截图" : "固定这张截图到图钉栏"
        Button {
          guard model.imageSaveReceipt?.id == receipt.id else { return }
          if pinned { model.unpin(item.id) } else { model.pinLatestCapture() }
        } label: {
          WorkbenchGlyph(pinned ? .pin : .pinOutline, size: 13).frame(width: 24, height: 24)
        }
        .buttonStyle(LibraryButtonStyle(emphasis: pinned ? .selected : .quiet, height: 24, padding: 0))
        .disabled(reason != nil)
        .help(reason ?? action)
        .accessibilityLabel(pinned ? "取消固定这张截图" : action)
      }
      Button("查看") { model.previewPinnedImage(item.id) }
        .disabled(issue != nil)
        .help(issue?.help ?? "预览图片")
      Button("标签") { prompts.editingTagsFor = item }
        .disabled(tagIssue != nil)
        .help(tagIssue ?? "编辑图片标签")
      Button { model.imageSaveReceipt = nil } label: {
        WorkbenchGlyph(.close, size: 10).frame(width: 24, height: 24)
      }
      .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 24, padding: 0))
      .help("关闭保存提示")
      .accessibilityLabel("关闭保存提示")
    }
    .lineLimit(1)
    .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 24, padding: 5))
    .padding(.leading, 10).padding(.trailing, 5).padding(.vertical, 5)
    .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
  }
}

struct ImportRecoveryList: View {
  @ObservedObject var model: WorkbenchModel
  @Binding var expanded: Bool

  var body: some View {
    DisclosureGroup("待恢复素材 · \(model.recoveryItems.count)", isExpanded: $expanded) {
      if expanded {
        let writeIssue = model.recoveryWriteUnavailableReason
        ScrollView {
          LazyVStack(spacing: 4) {
            ForEach(model.recoveryItems) { item in
              row(item, writeIssue: writeIssue)
            }
          }.padding(.vertical, 2)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: CGFloat(min(3, model.recoveryItems.count)) * 32)
      }
    }
    .font(.caption)
  }

  private func row(_ item: ShelfItem, writeIssue: String?) -> some View {
    let file = model.recoveryFile(item)
    let missing = "找不到待恢复的文件，请检查数据文件夹"
    let saveIssue = file == nil ? missing : writeIssue
    let retryIssue = saveIssue ?? (model.store == nil ? "灵感库不可用，可另存到其他位置" : nil)
    return HStack(spacing: 6) {
      Group {
        if let file {
          switch ShelfGalleryCategory.kind(of: item) {
          case .images:
            GalleryThumbnail(file: file, revision: model.assetRevision)
              .imageCopyMenu {
                do { try ClipboardWriter.writeImage(at: file) }
                catch { model.importRecoveryNotice = error.localizedDescription }
              }
          case .videos: LibraryVideoPoster(file: file, revision: model.assetRevision, cropsToFill: true)
          default: WorkbenchGlyph(.document, size: 14).foregroundStyle(LibraryStyle.muted)
          }
        } else {
          WorkbenchGlyph(.warning, size: 14).foregroundStyle(.orange).help(missing)
        }
      }
      .frame(width: 28, height: 28)
      .background(LibraryStyle.well).clipShape(RoundedRectangle(cornerRadius: 5))
      .accessibilityHidden(true)
      WorkbenchFittingText(item.title)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityValue(saveIssue ?? "")
      Button("重试") { model.retryRecovery(item) }
        .disabled(retryIssue != nil)
        .help(retryIssue ?? "重新导入灵感库")
        .accessibilityLabel("重新导入 \(item.title)")
      Button("另存…") { model.saveRecovery(item) }
        .disabled(saveIssue != nil)
        .help(saveIssue ?? "保存到资料库外，成功后移出待恢复列表")
        .accessibilityLabel("另存 \(item.title)")
    }
    .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 26, padding: 6))
  }
}

struct WebMediaImportSheet: View {
  @ObservedObject var model: WorkbenchModel
  @Binding var draft: String
  let video: Bool
  let close: (_ started: Bool) -> Void

  private var address: URL? {
    URL(string: draft.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap(ShelfImageOrigin.webURL)
  }

  var body: some View {
    let reason = model.webImportUnavailableReason(video: video)
    let prompt = video ? "请输入 HTTP 或 HTTPS 视频直链" : "请输入 HTTP 或 HTTPS 图片网址"
    let invalid = address == nil && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    VStack(alignment: .leading, spacing: 14) {
      Text(video ? "从视频网址导入" : "从图片网址保存").font(.headline)
      TextField(video ? "MP4、MOV 或 M4V 直链" : "https://…", text: $draft)
        .textFieldStyle(.roundedBorder)
        .accessibilityLabel(video ? "视频网址" : "图片网址")
      HStack(spacing: 8) {
        if let message = reason ?? (invalid ? prompt : nil) {
          WorkbenchFittingText(message, lines: 2, truncation: .tail)
            .foregroundStyle(LibraryStyle.muted).font(.caption)
        }
        Spacer(minLength: 0)
        Button("取消") { close(false) }
          .buttonStyle(LibraryButtonStyle(emphasis: .quiet))
          .keyboardShortcut(.cancelAction)
        Button(video ? "导入" : "保存到灵感库") {
          guard let address else { return }
          let started = video ? model.saveWebVideo(address) : model.saveWebImage(address)
          if started { close(true) }
        }
        .buttonStyle(LibraryButtonStyle(emphasis: .primary))
        .keyboardShortcut(.defaultAction)
        .disabled(reason != nil || address == nil)
        .help(reason ?? (address == nil ? prompt : "保存到灵感库（回车）"))
      }
    }
    .padding(20).frame(width: 400).background(LibraryStyle.chrome)
    .preferredColorScheme(.dark)
  }
}

struct WorkbenchErrorAlert: ViewModifier {
  @ObservedObject var model: WorkbenchModel
  let enabled: Bool
  @State private var report: SelectedFileImports.Receipt?

  func body(content: Content) -> some View {
    let receipt = model.error.flatMap { model.selectedFiles.receipt(forError: $0) }
    let title = receipt.map { $0.failed == $0.total ? "未能导入素材" : "部分素材未导入" }
    content
      .alert(title ?? "无法完成操作", isPresented: Binding(
        get: { enabled && model.error != nil && report == nil },
        set: { if !$0 { model.error = nil } })
      ) {
        if let receipt, receipt.failed > 0 {
          Button("查看失败项…") { report = receipt }
        }
        Button("关闭", role: .cancel) { model.error = nil }
      } message: {
        Text(model.error ?? "")
      }
      .sheet(item: $report) { receipt in
        LibraryImportFailures(receipt: receipt) { ClipboardWriter.write($0) }
      }
  }
}

struct LibraryImportFailures: View {
  let receipt: SelectedFileImports.Receipt
  let copy: (String) -> Bool

  var body: some View {
    LibraryImportIssueList(title: "未导入的素材", copyTitle: "复制失败清单",
      guidance: receipt.failureGuidance,
      rows: receipt.failureRows.map(\.issue), copy: copy)
  }
}

struct LibraryImportIssueList: View {
  let title: String
  let copyTitle: String
  /// When all rows share one cause, describe it once above the file names.
  var guidance: String? = nil
  let rows: [LibraryImportIssue]
  let copy: (String) -> Bool
  @Environment(\.dismiss) private var dismiss
  @State private var copyResult: Bool?
  @State private var query = ""
  @State private var filtered: (term: String, rows: [LibraryImportIssue])?
  @FocusState private var focused: Bool
  private var rowHeight: CGFloat { guidance == nil ? 55 : 38 }
  private var maxVisible: Int { guidance == nil ? 5 : 7 }
  private var searchable: Bool { rows.count > maxVisible }

  var body: some View {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let pending = !term.isEmpty && term != filtered?.term
    let visible = term.isEmpty ? rows : filtered?.rows ?? rows
    let total = rows.count.formatted()
    let count = term.isEmpty || pending ? total : "\(visible.count.formatted()) / \(total)"
    let filteredAction = pending || visible.isEmpty ? "复制结果" : "复制 \(visible.count.formatted()) 项"
    let action = term.isEmpty ? copyTitle : filteredAction
    VStack(spacing: 14) {
      HStack(spacing: 12) {
        Text(title).font(.title3.weight(.semibold)).fixedSize().accessibilityAddTraits(.isHeader)
        if searchable {
          WorkbenchSearchField(query: $query, focused: $focused, location: .importIssues, pending: pending)
            .frame(maxWidth: 215)
        }
        Spacer(minLength: 0)
        Text(count + " 项").font(.caption.monospacedDigit()).foregroundStyle(LibraryStyle.muted).fixedSize()
      }
      if let guidance {
        Text(guidance)
          .font(.callout).foregroundStyle(LibraryStyle.muted)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(visible.indices, id: \.self) { index in
            let failure = visible[index]
            HStack(spacing: 12) {
              Image(systemName: "exclamationmark.circle").foregroundStyle(.orange).accessibilityHidden(true)
              VStack(alignment: .leading, spacing: 4) {
                WorkbenchFittingText(failure.name).fontWeight(.medium)
                if guidance == nil {
                  WorkbenchFittingText(failure.reason).font(.caption).foregroundStyle(LibraryStyle.muted)
                }
              }
              .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
            .padding(.horizontal, 12).frame(height: rowHeight)
            if index < visible.count - 1 { LibraryStyle.divider.padding(.leading, 38) }
          }
        }
      }
      .id(term.isEmpty ? "" : filtered?.term ?? "")
      .frame(height: CGFloat(max(1, min(maxVisible, rows.count))) * (rowHeight + 1) - 1)
      .overlay {
        if visible.isEmpty && !pending {
          LibraryEmptyState(title: "没有匹配的文件", symbol: "magnifyingglass",
            action: .init("清除搜索") { query = ""; focused = true })
        }
      }
      .background(LibraryStyle.well, in: RoundedRectangle(cornerRadius: LibraryStyle.corner))
      HStack(spacing: 8) {
        Button {
          guard !pending, !visible.isEmpty else { return }
          copyResult = copy(visible.map(\.line).joined(separator: "\n"))
        } label: {
          Label(copyResult == true ? "已复制" : action, systemImage: copyResult == true ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(LibraryButtonStyle())
        .disabled(pending || visible.isEmpty)
        .help(term.isEmpty ? "复制清单中的文件名和原因" : "仅复制匹配的文件名和原因")
        if copyResult == false {
          Text("无法复制，请重试").font(.caption).foregroundStyle(.orange)
        }
        Spacer()
        Button("关闭") { dismiss() }
          .buttonStyle(LibraryButtonStyle(emphasis: .primary, padding: 16))
          .keyboardShortcut(focused ? nil : .cancelAction)
      }
    }
    .padding(20).frame(width: searchable ? 520 : 452)
    .background(LibraryStyle.chrome)
    .preferredColorScheme(.dark)
    .onChange(of: term) { _, _ in copyResult = nil }
    .task(id: term) {
      guard !term.isEmpty else { filtered = nil; return }
      if rows.count > 400 {
        do { try await Task.sleep(for: .milliseconds(75)) } catch { return }
      }
      let task = Task.detached(priority: .userInitiated) { [rows] in
        try LibraryImportIssue.filtered(rows, by: term)
      }
      let result = await withTaskCancellationHandler { try? await task.value } onCancel: { task.cancel() }
      if let result, !Task.isCancelled { filtered = (term, result) }
    }
  }
}

struct LibraryImportProgress: View {
  let remaining: Int
  let compact: Bool
  let cancel: () -> Void

  var body: some View {
    HStack(spacing: 5) {
      ProgressView().controlSize(.small).accessibilityHidden(true)
      Text("导入中 · 剩余 \(remaining) 项")
        .font(.caption).monospacedDigit().lineLimit(1)
      if !compact { Spacer(minLength: 2) }
      Button(action: cancel) {
        if compact {
          Image(systemName: "xmark.circle").frame(width: 22, height: 22)
        } else {
          Text("取消导入")
        }
      }
      .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 22, padding: compact ? 0 : 6))
      .help("取消剩余 \(remaining) 项导入，保留已入库素材")
      .accessibilityLabel("取消剩余 \(remaining) 项导入")
      .accessibilityHint("保留已入库素材")
    }
  }
}
