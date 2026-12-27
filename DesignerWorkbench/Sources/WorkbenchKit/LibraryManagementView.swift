import IslandCore
import SwiftUI

@MainActor final class PackageOriginalsChoice: ObservableObject {
  @Published var included = true
  let bytes: Int64

  init(bytes: Int64) { self.bytes = bytes }

  var hint: String {
    included
      ? "联网取回并校验在线原图。\n任一原图取回失败都会停止导出。"
      : "在线图片只保留缩略图、网址和标注。\n原网站失效后，可能无法查看原图。"
  }

  func accessoryView() -> NSView {
    let host = NSHostingView(rootView: PackageOriginalsView(choice: self))
    host.setFrameSize(host.fittingSize)
    return host
  }
}

@MainActor struct PackageOriginalsView: View {
  @ObservedObject var choice: PackageOriginalsChoice

  var body: some View {
    let size = ByteCountFormatter.string(fromByteCount: choice.bytes, countStyle: .file)
    VStack(alignment: .leading, spacing: 5) {
      Toggle("包含在线原图 · \(size)", isOn: $choice.included)
        .toggleStyle(.checkbox)
        .accessibilityHint(choice.hint)
      Text(choice.hint)
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 20)
    }
    .frame(width: 332, alignment: .leading)
    .padding(.vertical, 6)
  }
}

@MainActor struct LibraryManagementView: View {
  @ObservedObject var management: LibraryManagement
  let dismiss: () -> Void
  var reviewOnline: (() -> Void)?
  var reviewItem: ((UUID) -> Void)?
  @State private var eagleIssues: EagleImportIssues?

  private var storageHint: String {
    switch management.imageStorageMode {
    case .local: "原图保存在资料库，离线也能查看。已有素材的保存方式不变。"
    case .smart: "标注并验证原图链接后，至少节省一半空间且不少于 256 KB 时，只保留缩略图和搜索信息。"
    case .online: "标注并验证原图链接后，只要缩略图比原图小，就只保留缩略图和搜索信息。"
    }
  }

  var body: some View {
    let unavailable = management.candidate == nil ? management.unavailableReason : management.switchUnavailableReason
    let showsActions = management.candidate == nil && management.eaglePreview == nil
    let recovering = management.offersReconnection && showsActions
    VStack(alignment: .leading, spacing: recovering ? 10 : 13) {
      HStack(alignment: .firstTextBaseline) {
        Text("资料库管理").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
        Spacer()
        if showsActions {
          Button("新建资料库…", systemImage: "folder.badge.plus", action: management.chooseNewLibrary)
            .buttonStyle(LibraryButtonStyle(emphasis: .quiet))
            .help(unavailable ?? "在所选位置新建空白资料库，保留当前资料库")
            .disabled(unavailable != nil)
        }
        Button("在访达中显示", systemImage: "folder") { management.revealCurrentLibrary() }
          .buttonStyle(LibraryButtonStyle(emphasis: .quiet))
      }
      VStack(alignment: .leading, spacing: 6) {
        if management.offersReconnection {
          Label(recovering ? "上次的资料库未连接，当前使用默认资料库" : "当前使用默认资料库",
            systemImage: "externaldrive.badge.exclamationmark")
            .font(.caption.weight(.medium)).foregroundStyle(.orange)
        } else {
          Text("当前位置").font(.caption.weight(.medium)).foregroundStyle(LibraryStyle.muted)
        }
        WorkbenchFittingText(management.root.path).font(.callout).textSelection(.enabled)
      }
      if let plan = management.eaglePreview {
        EagleImportPreview(management: management, plan: plan, size: size).id(plan.root)
      } else if let summaryError = management.summaryError {
        HStack {
          Text(summaryError).font(.callout).foregroundStyle(.orange)
          Spacer()
          Button("重新读取") { Task { await management.refresh() } }
            .buttonStyle(LibraryButtonStyle()).disabled(!management.canRefreshSummary)
        }
      } else if let summary = management.summary {
        storage(summary)
      } else if management.canRefreshSummary {
        ProgressView().controlSize(.small).accessibilityLabel("正在读取资料库")
      }
      if showsActions {
        let count = ShelfLimits.library.maxItems.formatted()
        let local = size(Int64(ShelfLimits.library.maxFileBytes))
        let web = size(Int64(ShelfLimits().maxFileBytes))
        HStack(spacing: 6) {
          if let remaining = management.remainingLibraryItems, remaining < ShelfLimits.library.maxItems {
            Text(remaining == 0 ? "本库已满" : "还可新增 \(remaining.formatted()) 项")
              .foregroundStyle(remaining == 0 ? Color.orange : LibraryStyle.text)
            Text("·").accessibilityHidden(true)
          }
          if let count = management.summary?.hiddenLinkCount, count > 0 {
            Text("另有 \(count.formatted()) 条隐藏链接计入上限")
            Text("·").accessibilityHidden(true)
          }
          Text("最多 \(count) 项 · 单个本地文件 \(local) · 单个网页素材 \(web)")
        }
        .font(.caption.monospacedDigit()).foregroundStyle(LibraryStyle.muted)
        .accessibilityElement(children: .combine)
        .help("按资料库内的全部记录计算剩余名额，包含已隐藏的旧链接。复用已有素材不占新名额。")
        LibraryStyle.divider
        VStack(alignment: .leading, spacing: 6) {
          HStack {
            Text("新增网页图片")
            Spacer()
            Picker("新增网页图片", selection: $management.imageStorageMode) {
              ForEach(ImageStorageMode.allCases, id: \.rawValue) { mode in
                Text(mode.title).tag(mode)
              }
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 298)
            .disabled(unavailable != nil)
          }
          VStack(alignment: .leading, spacing: 3) {
            Text(storageHint)
            if management.imageStorageMode != .local {
              let pending = management.labellingInstalled ? "未完成标注或已固定的图片保留原图。" : "未安装 Qwen 时会保留本地原图。"
              Text(pending + "在线链接失效后，可能无法取回原图。")
            }
          }
          .font(.caption).foregroundStyle(LibraryStyle.muted)
          .fixedSize(horizontal: false, vertical: true)
          .frame(minHeight: 32, alignment: .topLeading)
        }
        LibraryStyle.divider
        managementActions(reason: unavailable)
      }
      if let unavailable, !management.busy {
        Label(unavailable, systemImage: "info.circle")
          .font(.caption).foregroundStyle(LibraryStyle.muted)
      } else if showsActions, !management.busy, management.error == nil, management.notice == nil,
        management.summaryError == nil, let hint = management.snapshotHint {
        Text(hint).font(.caption).foregroundStyle(LibraryStyle.muted)
      }
      if let candidate = management.candidate {
        candidateConfirmation(candidate, reason: unavailable)
      }
      if management.busy {
        let importing = management.eaglePreview != nil
        HStack(spacing: 8) {
          activity
          Spacer()
          Button(importing ? "停止导入" : "取消") { management.cancel() }
            .buttonStyle(LibraryButtonStyle(emphasis: .quiet))
            .help(importing ? "完成当前项后停止，保留已导入的素材" : "停止当前操作")
            .disabled(management.cancelling)
            .keyboardShortcut(.cancelAction)
        }
      }
      if let error = management.error {
        HStack(spacing: 8) {
          WorkbenchFittingText(error, lines: 2, truncation: .tail).font(.callout).foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
          if let id = management.failedOriginalID, let reviewItem, !management.busy {
            Spacer(minLength: 0)
            Button("查看素材") { dismiss(); reviewItem(id) }
              .buttonStyle(LibraryButtonStyle(emphasis: .selected)).fixedSize()
              .help("在灵感库中定位无法取回原图的素材")
          }
        }
      }
      if let notice = management.notice {
        HStack(spacing: 8) {
          Text(notice).font(.caption).foregroundStyle(LibraryStyle.accent)
            .fixedSize(horizontal: false, vertical: true)
          if management.hasEagleIssues, !management.busy {
            Spacer(minLength: 0)
            Button("查看未完成项…") { eagleIssues = management.eagleIssueReport() }
              .buttonStyle(LibraryButtonStyle(emphasis: .selected, height: 24, padding: 7)).fixedSize()
              .help("查看未添加或信息待补全的素材，复制对应的文件名和原因")
              .sheet(item: $eagleIssues) { report in
                LibraryImportIssueList(title: "未完成的素材", copyTitle: "复制清单",
                  guidance: report.guidance, rows: report.rows, copy: { ClipboardWriter.write($0) })
              }
          } else if let file = management.exportedPackage, !management.busy {
            Spacer(minLength: 0)
            Button("查看文件包", systemImage: "folder") { management.revealExport() }
              .buttonStyle(LibraryButtonStyle(emphasis: .selected)).fixedSize()
              .help("在访达中显示「\(file.lastPathComponent)」")
          }
        }
      }
      if showsActions && !management.busy {
        LibraryStyle.divider
        HStack {
          if management.offersReconnection {
            Button("重新连接上次的资料库…", systemImage: "arrow.clockwise") {
              management.reconnectPreviousLibrary()
            }
            .buttonStyle(LibraryButtonStyle(emphasis: .selected))
            .help(unavailable ?? "连接原来的磁盘后，检查资料库的位置和素材数量，确认后再打开")
            .disabled(unavailable != nil)
          } else if let previous = management.previousLibrary {
            Button("返回上一个资料库…", systemImage: "arrow.uturn.backward") {
              management.previewLibrary(previous)
            }
            .buttonStyle(LibraryButtonStyle(emphasis: .quiet))
            .help(unavailable ?? "先核对上一个资料库，再确认打开\n\(previous.path)")
            .disabled(unavailable != nil)
          }
          Spacer()
          Button("关闭", action: dismiss).buttonStyle(LibraryButtonStyle()).keyboardShortcut(.cancelAction)
        }
      }
    }
    .padding(20).frame(width: 640)
    .background(LibraryStyle.chrome)
    .foregroundStyle(LibraryStyle.text)
    .preferredColorScheme(.dark)
    .task(id: management.canRefreshSummary) {
      if management.canRefreshSummary { await management.refresh() }
    }
  }

  @ViewBuilder private var activity: some View {
    if case .writing(let bytes, let total) = management.packageProgress, total > 0, !management.cancelling {
      Text("正在打包本地文件").font(.callout)
      ProgressView(value: Double(bytes), total: Double(total))
        .progressViewStyle(.linear).tint(LibraryStyle.accent).frame(maxWidth: 150)
        .accessibilityLabel("已打包的本地文件")
      Text(size(bytes) + " / " + size(total))
        .font(.caption.monospacedDigit()).foregroundStyle(LibraryStyle.muted)
    } else {
      ProgressView().controlSize(.small).accessibilityHidden(true)
      let title = management.packageProgress?.title ?? management.operation ?? "正在处理资料库"
      WorkbenchFittingText(management.cancelling ? "正在停止…" : title)
        .font(.callout).foregroundStyle(LibraryStyle.muted)
    }
  }

  private func managementActions(reason: String?) -> some View {
    let snapshotReason = reason ?? management.snapshotHint
    return VStack(spacing: 8) {
      HStack(spacing: 8) {
        action("打开其他资料库…", symbol: "folder.badge.gearshape", reason: reason,
          help: "选择已有的设计岛资料库，确认后切换", perform: management.chooseLibrary)
        action("创建备份…", symbol: "externaldrive.badge.plus", reason: snapshotReason,
          help: LibraryManagement.backupHelp, perform: management.chooseBackupDestination)
        action("从备份恢复…", symbol: "arrow.clockwise", reason: reason,
          help: "从备份或文件包恢复为独立资料库，保留当前资料库") { management.chooseRestoreBackup() }
      }
      HStack(spacing: 8) {
        action("打包导出…", symbol: "shippingbox", emphasis: .primary, reason: snapshotReason,
          help: LibraryManagement.packageHelp,
          perform: management.choosePackageDestination)
        action("导入 Eagle 文件包…", symbol: "square.and.arrow.down", reason: reason,
          help: "预览 .eaglepack 文件，勾选素材后添加到当前资料库", perform: management.chooseEaglePackage)
        action("导入设计岛文件包…", symbol: "archivebox", reason: reason,
          help: "将 .designerpack 恢复为独立资料库，确认后可切换") {
          management.chooseRestoreBackup(packagesOnly: true)
        }
      }
    }
  }

  private func action(_ title: String, symbol: String, emphasis: LibraryButtonStyle.Emphasis = .control,
    reason: String?, help: String, perform: @escaping () -> Void
  ) -> some View {
    Button(action: perform) {
      Label(title, systemImage: symbol).lineLimit(1).frame(maxWidth: .infinity)
    }
    .buttonStyle(LibraryButtonStyle(emphasis: emphasis, height: 32))
    .disabled(reason != nil)
    .help(reason ?? help)
    .accessibilityHint(reason ?? help)
  }

  private func storage(_ summary: LibrarySummary) -> some View {
    VStack(spacing: 9) {
      HStack(spacing: 12) {
        property("素材", value: "\(summary.itemCount.formatted()) 项")
          .help("灵感库中的图片、视频、文本和文件")
        storageSize("素材占用", bytes: summary.assetBytes)
        storageSize("最近删除", bytes: summary.deletedBytes)
        storageSize("本地模型", bytes: summary.modelBytes)
        storageSize("磁盘可用", bytes: summary.freeBytes)
      }
      if summary.online.count > 0 || (summary.previewCacheBytes ?? 0) > 0 {
        LibraryStyle.divider
        HStack(spacing: 14) {
          if summary.online.count > 0 {
            let title = "在线收藏 \(summary.online.count.formatted()) 张"
            if let reviewOnline, management.candidate == nil {
              Button { dismiss(); reviewOnline() } label: {
                HStack(spacing: 4) {
                  Text(title)
                  Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
                }
              }
              .buttonStyle(LibraryButtonStyle(emphasis: .selected, height: 23, padding: 7))
              .help("在灵感库中查看在线图片").disabled(management.busy)
            } else { Text(title) }
            Text("在线原图 " + size(summary.online.originalBytes)).help("在线原图总大小，未计入素材占用")
            Text("本地缩略图 " + size(summary.online.thumbnailBytes)).help("保存在本地，已计入素材占用")
          }
          Spacer(minLength: 0)
          if let cache = summary.previewCacheBytes, cache > 0 {
            Text("预览缓存 " + size(cache)).help("查看大图时生成的临时文件，单独计量，不随资料库打包")
          }
        }
        .font(.caption.monospacedDigit()).foregroundStyle(LibraryStyle.muted)
      }
    }
    .padding(12)
    .background(LibraryStyle.well, in: RoundedRectangle(cornerRadius: LibraryStyle.corner))
  }

  @ViewBuilder private func storageSize(_ title: String, bytes: Int64) -> some View {
    let label = property(title, value: size(bytes))
    if bytes >= 1_000 {
      label.help("\(title) · \(bytes.formatted()) 字节")
    } else {
      label
    }
  }

  private func property(_ title: String, value: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.caption).foregroundStyle(LibraryStyle.muted)
      WorkbenchFittingText(value).font(.callout.monospacedDigit()).foregroundStyle(LibraryStyle.text)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
  }

  private func candidateConfirmation(_ candidate: LibrarySummary, reason: String?) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("打开这套资料库？").font(.subheadline.weight(.semibold))
      WorkbenchFittingText(candidate.root.path).font(.caption).textSelection(.enabled)
        .foregroundStyle(LibraryStyle.muted)
      if candidate.online.count > 0 {
        Label("有 \(candidate.online.count) 张在线图片，查看原图仍需联网。", systemImage: "globe")
          .font(.caption).foregroundStyle(LibraryStyle.muted)
      }
      HStack {
        WorkbenchFittingText("\(candidate.countDescription) · \(size(candidate.assetBytes))")
          .font(.caption.monospacedDigit()).foregroundStyle(LibraryStyle.muted)
        Spacer()
        Button("取消切换") { management.cancelSwitch() }
          .buttonStyle(LibraryButtonStyle(emphasis: .quiet))
          .keyboardShortcut(.cancelAction)
          .help("继续使用当前资料库，保留目标资料库的文件")
          .disabled(management.busy)
        Button("打开资料库") { management.confirmSwitch() }
          .buttonStyle(LibraryButtonStyle(emphasis: .primary))
          .help(reason ?? "切换到所选资料库，保留当前资料库")
          .disabled(reason != nil)
      }
    }
    .padding(12)
    .background(LibraryStyle.selection, in: RoundedRectangle(cornerRadius: LibraryStyle.corner))
  }

  private func size(_ bytes: Int64) -> String {
    bytes == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
  }
}

@MainActor private struct EagleImportPreview: View {
  @ObservedObject var management: LibraryManagement
  let plan: EagleImportPlan
  let size: (Int64) -> String
  @State private var showingEagleRules = false
  @State private var showingEagleSkipped = false
  @State private var query = ""
  @FocusState private var focused: Bool
  @State private var matches: EaglePreviewMatches?
  @State private var review: [EagleImportAsset]?

  private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var filtering: Bool { !term.isEmpty && review == nil }
  private var pending: Bool { filtering && matches?.query != term }
  private var rows: [EagleImportAsset] {
    if let review { return review }
    return filtering ? matches?.rows ?? plan.assets : plan.assets
  }

  var body: some View {
    let search = term
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 5) {
        Text("Eagle 导入预览").font(.headline)
        Button { showingEagleRules.toggle() } label: {
          Image(systemName: "info.circle")
        }
        .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 22, padding: 0))
        .accessibilityLabel("Eagle 导入规则")
        .help("查看文件夹、重复素材和标签的处理方式")
        .popover(isPresented: $showingEagleRules) {
          VStack(alignment: .leading, spacing: 8) {
            Text("嵌套文件夹按完整路径命名。属于多个文件夹的素材归入第一个文件夹。")
            Text("相同图片复用已有素材，优先保留原有整理信息。")
            Text("完整的标签、备注和文件夹信息保存在导入记录中。")
          }
          .font(.callout).fixedSize(horizontal: false, vertical: true)
          .padding(14).frame(width: 300, alignment: .leading)
        }
        Spacer()
        if !plan.assets.isEmpty {
          Text("\(plan.mediaSummary) · \(size(plan.totalBytes))")
            .font(.caption.monospacedDigit()).foregroundStyle(LibraryStyle.muted)
        }
      }
      if plan.assets.isEmpty {
        LibraryEmptyState(title: "没有可导入的图片或视频", symbol: "photo.on.rectangle.angled")
          .frame(height: 114)
      } else {
        selectionBar
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(rows, id: \.id) { asset in
              EaglePreviewRow(asset: asset, fileSize: size(asset.byteCount), outcome: management.eagleOutcomes[asset.id],
                matchContext: filtering ? matches?.context(for: asset) : nil,
                selected: Binding(
                  get: { management.eagleSelection.contains(asset.id) },
                  set: { management.selectEagleAsset(asset, selected: $0) }))
                .disabled(management.busy || pending)
            }
          }
          .padding(2)
        }
        .id(review != nil ? "review" : "results-" + (filtering ? matches?.query ?? "" : ""))
        .overlay {
          if rows.isEmpty && !pending {
            LibraryEmptyState(title: "文件包中没有匹配的素材", symbol: "magnifyingglass")
          }
        }
        .frame(height: CGFloat(min(plan.assets.count, 4)) * EaglePreviewRow.height + 4)
        .background(LibraryStyle.well, in: RoundedRectangle(cornerRadius: LibraryStyle.corner))
      }
      if !plan.skipped.isEmpty {
        HStack(spacing: 8) {
          Label(plan.skippedSummary, systemImage: "exclamationmark.circle")
            .font(.caption.monospacedDigit()).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 0)
          Button("查看跳过项…") { showingEagleSkipped = true }
            .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 24, padding: 6)).fixedSize()
            .help("查看将跳过的 \(plan.skipped.count) 项素材和原因")
            .disabled(management.busy)
            .sheet(isPresented: $showingEagleSkipped) {
              LibraryImportIssueList(title: "本次跳过的素材", copyTitle: "复制跳过清单",
                rows: plan.skipped.map { .init(name: $0.displayName, reason: $0.reason.explanation) },
                copy: { ClipboardWriter.write($0) })
            }
        }
      }
      if management.eagleMetadataAdjusted {
        Text("长标签与长备注将适配当前编辑范围，完整值保留在导入记录中。")
          .font(.caption).foregroundStyle(LibraryStyle.muted)
      }
      if !management.busy {
        let started = !management.eagleOutcomes.isEmpty
        HStack {
          Button(plan.assets.isEmpty ? "关闭预览" : started ? "结束导入" : "取消导入") { management.closeEaglePreview() }
            .buttonStyle(LibraryButtonStyle(emphasis: .quiet)).keyboardShortcut(focused ? nil : .cancelAction)
            .help(started ? "关闭预览，保留已导入的素材" : "关闭预览，不添加任何素材")
          Spacer()
          if !plan.assets.isEmpty { confirmation }
        }
      }
    }
    .task(id: search) {
      guard !search.isEmpty else { matches = nil; return }
      do { try await Task.sleep(for: .milliseconds(85)) } catch { return }
      let task = Task.detached(priority: .userInitiated) { [plan] in
        try EaglePreviewMatches(plan: plan, query: search)
      }
      let result = await withTaskCancellationHandler {
        try? await task.value
      } onCancel: { task.cancel() }
      if !Task.isCancelled, search == term { matches = result }
    }
  }

  private var selectionBar: some View {
    HStack(spacing: 6) {
      if review != nil {
        Button("返回列表", systemImage: "chevron.left") { review = nil }
        Text("核对所选素材").font(.callout.weight(.medium))
      } else {
        if plan.assets.count > 4 {
          WorkbenchSearchField(query: $query, focused: $focused, location: .eagle, pending: pending)
            .frame(width: 205)
        }
        if filtering {
          Button("只选结果") {
            guard let matches, matches.query == term else { return }
            management.eagleSelection = matches.ids
          }
          .disabled(pending || rows.isEmpty)
          .help("仅勾选匹配且尚未完成的素材，取消其余勾选")
        } else {
          Button("全选") { management.selectRemainingEagleAssets() }
            .disabled(management.eagleSelection.count == management.eagleRemainingCount)
            .help(management.eagleOutcomes.isEmpty ? "选择全部可导入的素材" : "只选择尚未完成的素材")
        }
        Button("全不选") { management.eagleSelection = [] }
          .disabled(management.eagleSelection.isEmpty)
          .help("清空整个文件包的勾选")
      }
      Spacer(minLength: 0)
      if !management.busy {
        if filtering && !pending {
          Text("匹配 \(rows.count) 项").foregroundStyle(LibraryStyle.muted)
        }
        let bytes = management.eagleChoice.bytes
        Text("已选 \(management.eagleSelection.count) 项 · \(size(bytes))")
          .foregroundStyle(LibraryStyle.accent)
      }
    }
    .font(.caption.monospacedDigit())
    .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 24, padding: 6))
    .frame(height: plan.assets.count > 4 ? 28 : 24)
    .disabled(management.busy)
  }

  @ViewBuilder private var confirmation: some View {
    let selection = management.eagleSelection
    let hidden = filtering && !pending ? matches?.hiddenCount(in: selection) ?? 0 : 0
    if hidden > 0 {
      Text("有 \(hidden) 项勾选未显示").font(.caption.monospacedDigit()).foregroundStyle(LibraryStyle.muted)
      Button("核对所选") {
        focused = false
        // Freeze the review list so an accidental uncheck can be undone in place.
        review = plan.assets.filter { selection.contains($0.id) }
      }
      .buttonStyle(LibraryButtonStyle(emphasis: .selected))
      .help("查看全部勾选的素材，核对后再添加")
    } else if !pending, let warning = management.eagleCapacityWarning {
      Label(warning, systemImage: "exclamationmark.circle")
        .font(.caption.monospacedDigit()).foregroundStyle(.orange)
        .help("按当前资料库的剩余名额计算。超出上限的新素材会保留勾选，已添加的素材不会移除。")
    }
    // Keep Add in a separate, stable location. A double click on Review
    // must not land on the newly enabled confirmation button.
    Button("添加所选 \(selection.count) 项") {
      guard !pending, hidden == 0 else { return }
      focused = false
      management.confirmEagleImport()
    }
    .buttonStyle(LibraryButtonStyle(emphasis: .primary))
    .disabled(pending || hidden > 0 || selection.isEmpty || management.unavailableReason != nil)
    .help(management.unavailableReason ?? (hidden > 0 ? "请先核对全部勾选的素材"
      : selection.isEmpty ? "请先勾选素材" : "仅将勾选的素材添加到当前资料库"))
  }
}

private struct EaglePreviewRow: View {
  static let height: CGFloat = 56
  let asset: EagleImportAsset
  let fileSize: String
  let outcome: EagleImportOutcome?
  let matchContext: String?
  @Binding var selected: Bool

  var body: some View {
    let completed = outcome?.completed == true
    let symbol = completed ? "checkmark.circle.fill" : (selected ? "checkmark.square.fill" : "square")
    Button { selected.toggle() } label: {
      HStack(spacing: 10) {
        Image(systemName: symbol)
          .font(.system(size: 16, weight: .medium))
          .foregroundStyle(selected ? LibraryStyle.accent : LibraryStyle.muted)
          .frame(width: 16)
        Group {
          if asset.kind == .image {
            GalleryThumbnail(file: asset.fileURL, revision: 0)
          } else {
            LibraryVideoPoster(file: asset.fileURL, revision: 0, cropsToFill: true)
          }
        }
        .frame(width: 42, height: 42)
        .background(LibraryStyle.well)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 3) {
          WorkbenchFittingText(asset.name).font(.callout).foregroundStyle(LibraryStyle.text)
          WorkbenchFittingText(matchContext ?? asset.previewDetail, truncation: .tail)
            .font(.caption).foregroundStyle(LibraryStyle.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if let outcome {
          Text(outcome.title).font(.caption.weight(.medium))
            .foregroundStyle(completed ? LibraryStyle.muted : Color.orange)
            .fixedSize().help(outcome.help)
        }
        Text(fileSize).font(.caption.monospacedDigit()).foregroundStyle(LibraryStyle.muted)
          .fixedSize()
      }
    }
    .buttonStyle(LibraryButtonStyle(emphasis: selected ? .selected : .quiet,
      height: Self.height - 4, padding: 8))
    .padding(.vertical, 2)
    .disabled(completed)
    .imageCopyMenu(when: asset.kind == .image) {
      do { try ClipboardWriter.writeImage(at: asset.fileURL) }
      catch { NSSound.beep() }
    }
    .accessibilityRepresentation {
      let label = "\(asset.name) · \(asset.fileURL.pathExtension.uppercased()) · \(fileSize)"
        + (matchContext.map { " · " + $0 } ?? "")
      if let outcome, completed {
        Text(label + " · " + outcome.title)
      } else {
        Toggle(label, isOn: $selected)
          .toggleStyle(.checkbox)
          .accessibilityHint(outcome?.help ?? "")
      }
    }
  }
}
