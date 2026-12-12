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
  public var body: some View {
    if acceptsDrops {
      WorkbenchContent(
        model: session.model, prompts: session.imagePrompts,
        showsNavigation: showsNavigation, usesOwnBackground: usesOwnBackground,
        openLibraryWindow: openLibraryWindow
      )
      .onDrop(
        of: WorkbenchSession.acceptedDropTypes, isTargeted: $targeted, perform: session.acceptDrop
      )
      .overlay(
        RoundedRectangle(cornerRadius: 16).stroke(targeted ? Color.purple : .clear, lineWidth: 1))
    } else {
      WorkbenchContent(
        model: session.model, prompts: session.imagePrompts,
        showsNavigation: showsNavigation, usesOwnBackground: usesOwnBackground,
        openLibraryWindow: openLibraryWindow)
    }
  }
}

@MainActor private struct WorkbenchContent: View {
  @ObservedObject var model: WorkbenchModel
  @ObservedObject var prompts: ImagePromptCoordinator
  let showsNavigation: Bool
  let usesOwnBackground: Bool
  let openLibraryWindow: () -> Void
  @State private var addingInspiration = false
  @State private var addingImageURL = false
  @State private var imageAddress = ""
  @State private var inspectingNote: ShelfItem?
  @State private var showingImportRecovery = false
  @FocusState private var draftFocused: Bool
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  private var imageURL: URL? {
    URL(string: imageAddress.trimmingCharacters(in: .whitespacesAndNewlines))
      .flatMap(ShelfImageOrigin.webURL)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      navigation
      if usesOwnBackground, let intent = model.clipboardIntents.last(where: { $0.phase == .pending }) {
        HStack {
          Text("\(max(0, Int(ceil(intent.deadline.timeIntervalSince(model.clipboardNow))))) 秒后入库")
            .font(.caption.monospacedDigit())
          Spacer()
          Button("取消固定") { model.cancelClipboardPin(intent.id) }
        }
        .padding(10)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
      }
      Group {
        if model.selectedTab == 4 {
          ClipboardLibraryView(model: model)
        } else {
          InspirationGallery(model: model, prompts: prompts, inspectNote: { inspectingNote = $0 }) {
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
    .alert(
      "无法完成操作",
      isPresented: Binding(
        get: { model.error != nil && !addingInspiration }, set: { if !$0 { model.error = nil } })
    ) {
      Button("关闭") { model.error = nil }
    } message: {
      Text(model.error ?? "")
    }
    .confirmationDialog("清空灵感库和图钉栏？", isPresented: $model.confirmingClear) {
      Button("清空", role: .destructive) { model.clear() }
    }
    .sheet(item: $prompts.editingTagsFor) { item in
      ImageKeywordEditor(item: item, file: model.url(for: item), revision: model.assetRevision,
        tags: prompts.imageTags[item.id]) { tags, expected in
        try prompts.saveEditedTags(tags, for: item.id, expected: expected)
      }
    }
    .sheet(isPresented: prompts.descriptionPresentation(inLibraryWindow: false)) {
      ImageDescriptionView(coordinator: prompts)
    }
    .sheet(isPresented: $addingImageURL) {
      VStack(alignment: .leading, spacing: 12) {
        Text("从图片网址保存").font(.headline)
        TextField("https://…", text: $imageAddress)
          .accessibilityLabel("图片网址")
        HStack {
          Spacer()
          Button("取消") { addingImageURL = false }.keyboardShortcut(.cancelAction)
          Button("保存到灵感库") {
            guard let imageURL else { return }
            addingImageURL = false
            model.saveWebImage(imageURL)
          }.keyboardShortcut(.defaultAction).disabled(imageURL == nil)
        }
      }.padding(20).frame(width: 390).preferredColorScheme(.dark)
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
      PinnedImagePreview(model: model, prompts: prompts, item: item)
    }
    .sheet(item: $inspectingNote) { item in
      VStack(alignment: .leading, spacing: 12) {
        Text("灵感内容").font(.headline)
        ScrollView {
          Text(item.text ?? "").textSelection(.enabled).frame(
            maxWidth: .infinity, alignment: .leading)
        }
        HStack {
          Button("复制文字") {
            ClipboardWriter.write(item.text ?? "")
          }
          Spacer()
          Button("关闭") { inspectingNote = nil }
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
    HStack(spacing: 10) {
      if showsNavigation {
        Picker("工作区域", selection: $model.selectedTab) {
          Text("灵感库").tag(1)
          Text("剪贴板").tag(4)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: .infinity)
      } else {
        Spacer(minLength: 0)
      }
      if model.clipboardPasteAvailable && model.selectedTab != 4 {
        Button {
          _ = model.importClipboard()
        } label: {
          WorkbenchGlyph(.paste, size: 14).frame(width: 16, height: 16)
            .frame(width: 28, height: 28)
        }
        .buttonStyle(.borderless)
        .help("粘贴并保存到剪贴板库")
        .accessibilityLabel("粘贴并保存到剪贴板库")
      }
      if model.selectedTab == 1 {
        Button(action: openLibraryWindow) {
          Image(systemName: "macwindow").font(.system(size: 13, weight: .medium))
            .frame(width: 24, height: 26)
        }
        .buttonStyle(.borderless)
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
          }.disabled(!model.webImageImports.isEmpty)
          Button("区域截图") { model.screenshot() }.disabled(model.capturing || model.sampling)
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
            .disabled(model.capturing || model.sampling)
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
      .help("更多工作台操作")
      .accessibilityLabel("更多工作台操作")
    }
  }

  private var activityFooter: some View {
    HStack(spacing: 8) {
      ProgressView().controlSize(.small)
      if model.capturing { Text("截图中") }
      if model.pendingImports > 0 {
        Text("导入中 · \(model.pendingImports)").monospacedDigit()
        Spacer()
        Button("取消导入") { model.cancelPendingImports() }.buttonStyle(.plain)
      }
    }
    .font(.caption)
    .foregroundStyle(.secondary)
    .padding(.vertical, 4)
  }

  @ViewBuilder private var shelfStatus: some View {
    if let receipt = model.imageSaveReceipt,
      let item = model.items.first(where: { $0.id == receipt.itemID }) {
      HStack(spacing: 8) {
        WorkbenchGlyph(.selected, size: 13).accessibilityHidden(true)
        Text(receipt.wasDuplicate ? "已在灵感库" : "已保存到灵感库")
          .font(.caption.weight(.medium))
        Text(item.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        Spacer(minLength: 4)
        Button("查看") { model.previewPinnedImage(item.id) }
        Button("标签") { prompts.editingTagsFor = item }
          .disabled(!prompts.mayEditTags)
        Button { model.imageSaveReceipt = nil } label: { WorkbenchGlyph(.close, size: 10) }
          .buttonStyle(.plain).accessibilityLabel("关闭保存提示")
      }
      .padding(.horizontal, 10).padding(.vertical, 6)
      .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
    }
    if model.referenceRestoreCount > 0 {
      Button("恢复参考窗（\(model.referenceRestoreCount)）") { model.restoreReferenceWindows() }
    }
    if let notice = model.referenceNotice {
      Text(notice).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
    }
    if let notice = model.shelfNotice {
      Text(notice).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
    }
    if !model.recoveryItems.isEmpty {
      DisclosureGroup("待恢复素材 · \(model.recoveryItems.count)", isExpanded: $showingImportRecovery)
      {
        ScrollView {
          VStack(spacing: 6) {
            ForEach(model.recoveryItems) { item in
              HStack {
                Text(item.title).font(.caption).lineLimit(1).frame(
                  maxWidth: .infinity, alignment: .leading)
                Button("重试") { model.retryRecovery(item) }
                Button("另存…") { model.saveRecovery(item) }
              }
            }
          }.padding(.vertical, 4)
        }.frame(maxHeight: 96)
      }.font(.caption)
    }
    if let notice = model.importRecoveryNotice {
      Text(notice).font(.caption2).foregroundStyle(.secondary).lineLimit(3)
    }
    if model.recoveryCaptureURL != nil {
      HStack {
        WorkbenchSymbol.photoUnavailable.label("截图待另存").font(.caption)
        Spacer()
        Button("另存") { model.saveRecoveredCapture() }
        Button("在 Finder 查看") { model.revealRecoveredCapture() }
      }
    }
    if model.captureRecoveryBlocked {
      Button("检查本地数据文件夹") { model.revealDataFolder() }.font(.caption)
    }
    if let notice = model.captureNotice {
      HStack {
        Text(notice).font(.caption2).foregroundStyle(.secondary)
        if let item = model.latestCaptureItem, !model.isPinned(item.id) {
          Button("固定这张截图") { model.pinLatestCapture() }.font(.caption2)
        }
        if model.capturePermissionRequired {
          Button("授权录屏") { model.requestCapturePermission() }.font(.caption2)
        }
      }
    }
    if let notice = model.colorNotice {
      Text(notice).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
    }
  }
}
