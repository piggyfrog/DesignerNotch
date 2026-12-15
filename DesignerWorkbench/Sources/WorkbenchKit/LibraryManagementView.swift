import IslandCore
import SwiftUI

@MainActor struct LibraryManagementView: View {
  @ObservedObject var management: LibraryManagement
  let dismiss: () -> Void
  @State private var showingEagleRules = false

  private var storageHint: String {
    switch management.imageStorageMode {
    case .local: "保留原图。在线收藏只保留缩略图和搜索信息，网页失效后可能无法取回原图。"
    case .smart: "仅将验证通过且可节省至少 256 KB 和一半空间的图片转为在线收藏。链接失效后可能无法取回原图。"
    case .online: "完成标注并验证直链后，尽可能仅保留缩略图。链接失效后可能无法取回原图。"
    }
  }

  var body: some View {
    let unavailable = management.candidate == nil ? management.unavailableReason : management.switchUnavailableReason
    let showsActions = management.candidate == nil && management.eaglePreview == nil
    VStack(alignment: .leading, spacing: 16) {
      HStack(alignment: .firstTextBaseline) {
        Text("资料库管理").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
        Spacer()
        Button("在 Finder 显示", systemImage: "folder") { management.revealCurrentLibrary() }
          .buttonStyle(LibraryButtonStyle(emphasis: .quiet))
      }
      VStack(alignment: .leading, spacing: 6) {
        Text("当前位置").font(.caption.weight(.medium)).foregroundStyle(LibraryStyle.muted)
        WorkbenchFittingText(management.root.path).font(.callout).textSelection(.enabled)
      }
      if let plan = management.eaglePreview {
        eaglePreview(plan)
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
        Text("最多 \(count) 项 · 单个本地文件 \(local) · 单个网页素材 \(web)")
          .font(.caption).foregroundStyle(LibraryStyle.muted)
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
          Text(storageHint).font(.caption).foregroundStyle(LibraryStyle.muted)
            .fixedSize(horizontal: false, vertical: true)
        }
        LibraryStyle.divider
        managementActions(reason: unavailable)
      }
      if let unavailable, !management.busy {
        Label(unavailable, systemImage: "info.circle")
          .font(.caption).foregroundStyle(LibraryStyle.muted)
      } else if showsActions, !management.busy,
        management.summaryError == nil, let hint = management.snapshotHint {
        Text(hint).font(.caption).foregroundStyle(LibraryStyle.muted)
      }
      if let candidate = management.candidate {
        candidateConfirmation(candidate, reason: unavailable)
      }
      if management.busy {
        let importing = management.eaglePreview != nil
        HStack(spacing: 8) {
          ProgressView().controlSize(.small).accessibilityHidden(true)
          WorkbenchFittingText(management.cancelling ? "正在停止…" : management.operation ?? "正在处理资料库")
            .font(.callout).foregroundStyle(LibraryStyle.muted)
          Spacer()
          Button(importing ? "停止导入" : "取消") { management.cancel() }
            .buttonStyle(LibraryButtonStyle(emphasis: .quiet))
            .help(importing ? "完成当前项后停止，保留已导入的素材" : "停止当前操作")
            .disabled(management.cancelling)
            .keyboardShortcut(.cancelAction)
        }
      }
      if let error = management.error {
        WorkbenchFittingText(error, lines: 2, truncation: .tail).font(.callout).foregroundStyle(.orange)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let notice = management.notice {
        Text(notice).font(.caption).foregroundStyle(LibraryStyle.accent)
          .fixedSize(horizontal: false, vertical: true)
      }
      if showsActions && !management.busy {
        LibraryStyle.divider
        HStack {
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

  private func eaglePreview(_ plan: EagleImportPlan) -> some View {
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
        Text("\(plan.imageCount) 张图片 · \(plan.videoCount) 个视频 · \(size(plan.totalBytes))")
          .font(.caption.monospacedDigit()).foregroundStyle(LibraryStyle.muted)
      }
      HStack(spacing: 4) {
        Button("全选") { management.selectRemainingEagleAssets() }
          .disabled(management.busy || management.eagleSelection.count == management.eagleRemainingCount)
          .help(management.eagleOutcomes.isEmpty ? "选择全部可导入的素材" : "只选择尚未完成的素材")
        Button("全不选") { management.eagleSelection = [] }
          .disabled(management.eagleSelection.isEmpty)
        Spacer()
        if !management.busy {
          let bytes = management.eagleChoice.bytes
          Text("已选 \(management.eagleSelection.count) 项 · \(size(bytes))")
            .font(.caption.monospacedDigit()).foregroundStyle(LibraryStyle.accent)
        }
      }
      .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 24, padding: 6))
      .disabled(management.busy)
      if plan.assets.isEmpty {
        LibraryEmptyState(title: "没有可导入的图片或视频", symbol: "photo.on.rectangle.angled")
          .frame(height: 114)
      } else {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(plan.assets, id: \.id) { asset in
              EaglePreviewRow(asset: asset, fileSize: size(asset.byteCount), outcome: management.eagleOutcomes[asset.id],
                selected: Binding(
                  get: { management.eagleSelection.contains(asset.id) },
                  set: { management.selectEagleAsset(asset, selected: $0) }))
                .disabled(management.busy)
            }
          }
          .padding(2)
        }
        .frame(height: CGFloat(min(plan.assets.count, 4)) * EaglePreviewRow.height + 4)
        .background(LibraryStyle.well, in: RoundedRectangle(cornerRadius: LibraryStyle.corner))
      }
      if !plan.skipped.isEmpty {
        Text("已跳过 \(plan.skipped.count) 项：不支持 \(plan.unsupportedCount)、文件缺失 \(plan.missingCount)、已删除 \(plan.deletedCount)、超过 2 GB \(plan.tooLargeCount)。")
          .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
      }
      if management.eagleMetadataAdjusted {
        Text("长标签与长备注将适配当前编辑范围，完整值保留在导入记录中。")
          .font(.caption).foregroundStyle(LibraryStyle.muted)
      }
      if !management.busy {
        let started = !management.eagleOutcomes.isEmpty
        HStack {
          Button(started ? "结束导入" : "取消导入") { management.closeEaglePreview() }
            .buttonStyle(LibraryButtonStyle(emphasis: .quiet)).keyboardShortcut(.cancelAction)
            .help(started ? "关闭预览，保留已导入的素材" : "关闭预览，不添加任何素材")
          Spacer()
          Button("添加所选 \(management.eagleSelection.count) 项") { management.confirmEagleImport() }
            .buttonStyle(LibraryButtonStyle(emphasis: .primary))
            .disabled(management.eagleSelection.isEmpty || management.unavailableReason != nil)
            .help(management.unavailableReason ?? (management.eagleSelection.isEmpty
              ? "请先勾选素材" : "仅将勾选的素材添加到当前资料库"))
        }
      }
    }
  }

  private func storage(_ summary: LibrarySummary) -> some View {
    HStack(spacing: 12) {
      property("素材", value: "\(summary.itemCount.formatted()) 项")
        .help("灵感库中的图片、视频、文本和文件")
      storageSize("素材占用", bytes: summary.assetBytes)
      storageSize("最近删除", bytes: summary.deletedBytes)
      storageSize("本地模型", bytes: summary.modelBytes)
      storageSize("磁盘可用", bytes: summary.freeBytes)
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
      HStack {
        WorkbenchFittingText("\(candidate.itemCount.formatted()) 项素材 · \(size(candidate.assetBytes))")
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

private struct EaglePreviewRow: View {
  static let height: CGFloat = 56
  let asset: EagleImportAsset
  let fileSize: String
  let outcome: EagleImportOutcome?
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
          WorkbenchFittingText(asset.previewDetail, truncation: .tail)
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
