import SwiftUI

@MainActor struct ResumeImageMetadataButton: View {
  @ObservedObject var prompts: ImagePromptCoordinator

  private var retryTitle: String { "重试标注 \(prompts.interruptedImportCount) 项" }
  private var resumeTitle: String { "继续标注 \(prompts.pausedImportCount) 项" }
  private var retryHelp: String {
    (prompts.interruptionReason ?? "") + "仅重试仍缺信息的素材，保留已保存的内容。"
  }

  var body: some View {
    Group {
      if prompts.interruptedImportCount > 0 && prompts.pausedImportCount > 0 {
        Menu {
          Button(retryTitle, systemImage: "arrow.clockwise", action: prompts.retryImports)
          Button(resumeTitle, systemImage: "play.circle", action: prompts.resumeImports)
        } label: {
          Label("未完成的标注", systemImage: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .disabled(!prompts.canRetryImports && !prompts.canResumeImports)
        .help("\(retryTitle) · \(resumeTitle)\n\(retryHelp)")
      } else if prompts.interruptedImportCount > 0 {
        Button(retryTitle, systemImage: "arrow.clockwise", action: prompts.retryImports)
          .disabled(!prompts.canRetryImports)
          .help(retryHelp)
      } else {
        Button(resumeTitle, systemImage: "play.circle", action: prompts.resumeImports)
          .disabled(!prompts.canResumeImports)
          .help("继续本次暂停的自动标注，跳过已完成或移除的素材")
      }
    }
    .buttonStyle(LibraryButtonStyle(emphasis: .selected, height: 24, padding: 7))
    .fixedSize()
  }
}

@MainActor private func chooseLocalModelFolder() -> URL? {
  let panel = NSOpenPanel()
  WorkbenchAppearance.apply(to: panel)
  panel.title = "从本机安装 Qwen"
  panel.message = "选择已安装 Qwen 的设计岛资料库，或包含本版完整模型文件的文件夹。只检查指定的模型文件。"
  panel.prompt = "检查"
  panel.canChooseDirectories = true
  panel.canChooseFiles = false
  panel.allowsMultipleSelection = false
  panel.canCreateDirectories = false
  return panel.runModal() == .OK ? panel.url : nil
}

/// The gear menu stays available even when there is no picture to inspect.
@MainActor struct LocalModelView: View {
  @ObservedObject var coordinator: ImagePromptCoordinator
  var chooseFolder: @MainActor () -> URL? = chooseLocalModelFolder
  let dismiss: () -> Void
  @State private var confirmingRemoval = false
  @State private var removalFailed = false
  @State private var selectedFolder: URL?
  @State private var candidate: LocalModelSource?
  @State private var selectionError: String?
  @State private var awaitingLabelling: Set<UUID>?
  @State private var pendingSetChanged = false
  @State private var preferenceError: String?
  @State private var showingExample = false

  private var confirming: Bool { confirmingRemoval || selectedFolder != nil || awaitingLabelling != nil }

  private var stateTitle: String {
    if selectedFolder != nil { return candidate == nil ? "检查中" : "等待确认" }
    if coordinator.installed {
      let label = coordinator.modelCheck == .corrupt ? "校验失败" : "已安装"
      return "\(label) · \(coordinator.modelTransfer.downloadSize)"
    }
    switch coordinator.modelInstallation {
    case .downloading: return "下载中"
    case .copying: return "正在复制"
    case .verifying: return "校验中"
    case .installing: return "安装中"
    case .failed: return "安装未完成"
    default: return coordinator.modelCheck == .incomplete ? "文件不完整" : "未安装"
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      HStack(spacing: 8) {
        Text("本地模型").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
        WorkbenchFittingText(coordinator.modelLibraryName)
          .font(.callout).foregroundStyle(LibraryStyle.muted)
          .help("当前资料库的模型位置\n\(coordinator.modelDirectory.path)")
        Spacer(minLength: 4)
        if !confirming {
          Button("标注示例") { showingExample = true }
            .buttonStyle(LibraryButtonStyle(emphasis: .quiet))
            .fixedSize()
            .help("用预设图片对比标注前后的搜索结果，无需安装模型")
            .popover(isPresented: $showingExample, arrowEdge: .bottom) {
              LibraryAnnotationExample()
                .padding(18).frame(width: 328)
                .background(LibraryStyle.chrome).preferredColorScheme(.dark)
                .onExitCommand { showingExample = false }
            }
        }
        if coordinator.installed && !confirming {
          Button {
            guard let directory = coordinator.installedModelDirectory() else { return }
            NSWorkspace.shared.activateFileViewerSelecting([directory])
          } label: {
            Image(systemName: "folder")
          }
          .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 26, padding: 0))
          .accessibilityLabel("在访达中显示模型文件夹")
          .help("在访达中显示模型文件夹，换机时可单独复制")
          Link(destination: coordinator.modelSourceURL) {
            Label("模型来源", systemImage: "arrow.up.right")
          }
          .buttonStyle(LibraryButtonStyle(emphasis: .quiet))
          .help("在浏览器打开 Qwen 模型的发布页面")
        }
      }
      .frame(height: 28)
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Label(ImagePromptCoordinator.modelID.title, systemImage: "cpu")
            .font(.headline)
          Spacer()
          Text(stateTitle).font(.caption.monospacedDigit()).foregroundStyle(LibraryStyle.muted)
        }
        if let awaitingLabelling {
          VStack(alignment: .leading, spacing: 5) {
            if pendingSetChanged {
              Text("待处理素材已变化，请重新确认。").foregroundStyle(.orange)
            }
            Text("开启自动标注？当前资料库有 \(awaitingLabelling.count) 项待补全。")
            Text(coordinator.installed ? "开启后自动补全名称、标签和描述。" : "安装模型后自动补全名称、标签和描述。")
              .foregroundStyle(LibraryStyle.muted)
          }
          .font(.callout).fixedSize(horizontal: false, vertical: true)
        } else if let selectedFolder {
          HStack(spacing: 6) {
            Text("来源").fixedSize()
            WorkbenchFittingText(selectedFolder.path).textSelection(.enabled)
          }
          .font(.caption).foregroundStyle(LibraryStyle.muted)
          if candidate != nil {
            Text("离线安装，仅复制和校验模型文件。需预留 \(coordinator.modelTransfer.installationSize)。")
              .font(.callout).fixedSize(horizontal: false, vertical: true)
          } else {
            HStack {
              ProgressView().controlSize(.small)
              Text("正在检查所选文件夹…").font(.callout)
            }
          }
        } else if confirmingRemoval {
          Text("移除当前资料库的 Qwen 文件？素材、名称、标签和描述都会保留。重新启用自动标注需要安装模型。")
            .font(.callout).fixedSize(horizontal: false, vertical: true)
        } else if coordinator.installed {
          if !coordinator.available {
            Label("推理组件不可用，请重新安装设计岛。", systemImage: "exclamationmark.triangle")
              .font(.callout).foregroundStyle(.orange)
          }
          checkStatus.frame(minHeight: 26, alignment: .leading)
        } else {
          if coordinator.modelCheck == .incomplete && coordinator.canInstallModel && coordinator.modelInstallation == .idle {
            Label("可从本机安装，或重新下载 Qwen。", systemImage: "exclamationmark.triangle")
              .font(.callout).foregroundStyle(.orange)
          }
          PromptModelInstallationView(coordinator: coordinator)
        }
        if removalFailed, let message = coordinator.notice {
          Text(message).font(.caption).foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
        }
        if let selectionError, awaitingLabelling == nil {
          Text(selectionError).font(.callout).foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .padding(14)
      // Replace the preference row in-place, keeping the sheet and its action
      // buttons still through selection, cancellation and confirmation.
      .frame(minHeight: confirming ? 126 : 80)
      .background(LibraryStyle.well, in: RoundedRectangle(cornerRadius: LibraryStyle.corner))
      if !confirming {
        labellingPreference
      }
      HStack(spacing: 8) {
        if let ids = awaitingLabelling {
          Spacer()
          Button("取消") { awaitingLabelling = nil }
            .buttonStyle(LibraryButtonStyle()).keyboardShortcut(.cancelAction)
          Button("确认开启") { changeLabelling(true, confirming: ids) }
            .buttonStyle(LibraryButtonStyle(emphasis: .primary))
            .disabled(!coordinator.canChangeLabelling)
        } else if selectedFolder != nil {
          Spacer()
          Button("取消") { clearSelection() }
            .buttonStyle(LibraryButtonStyle()).keyboardShortcut(.cancelAction)
          Button("确认安装") {
            guard let candidate, coordinator.canInstallModel else { return }
            clearSelection()
            coordinator.installLocalModel(candidate)
          }
          .buttonStyle(LibraryButtonStyle(emphasis: .primary))
          .disabled(candidate == nil || !coordinator.canInstallModel)
          .help(coordinator.installationOutcome)
        } else if confirmingRemoval {
          Spacer()
          Button("取消") { confirmingRemoval = false }
            .buttonStyle(LibraryButtonStyle()).keyboardShortcut(.cancelAction)
          Button(role: .destructive) {
            confirmingRemoval = false
            removalFailed = !coordinator.removeModel()
          } label: {
            Text("确认移除").foregroundStyle(.red)
          }
          .buttonStyle(LibraryButtonStyle()).disabled(!coordinator.canRemoveModel)
        } else {
          if coordinator.installed {
            if coordinator.modelCheck == .checking {
              Button("取消检查") { coordinator.cancelModelCheck() }
                .buttonStyle(LibraryButtonStyle())
            } else {
              Button("检查模型", systemImage: "checkmark.shield") {
                removalFailed = false
                coordinator.checkModel()
              }
              .buttonStyle(LibraryButtonStyle(emphasis: .selected))
              .disabled(!coordinator.canCheckModel)
              .help(coordinator.isBusy ? "等待当前操作结束" : "校验本地模型文件，不联网、不读取素材")
            }
            Button("移除模型…") {
              removalFailed = false
              confirmingRemoval = true
            }
            .buttonStyle(LibraryButtonStyle(emphasis: .quiet))
            .disabled(!coordinator.canRemoveModel)
            .help("仅移除当前资料库的 Qwen 文件，保留素材与已生成的信息")
          } else if coordinator.canInstallModel {
            Button("从本机安装…", systemImage: "folder") {
              guard let folder = coordinator.selectModelFolder(chooseFolder) else { return }
              selectionError = nil
              removalFailed = false
              selectedFolder = folder
            }
            .buttonStyle(LibraryButtonStyle(emphasis: .quiet))
            .help("选择已有的设计岛资料库或完整的 Qwen 文件夹，检查并复制模型")
          }
          Spacer()
          Button(coordinator.job == .download ? "后台继续" : "关闭") {
            // Escape may be routed to the sheet even with its popover open.
            if showingExample { showingExample = false }
            else { dismiss() }
          }
          .buttonStyle(LibraryButtonStyle()).keyboardShortcut(.cancelAction)
          .help(coordinator.job == .download ? "关闭面板，在灵感库顶部查看安装进度" :
            coordinator.modelCheck == .checking ? "停止本次检查并关闭" : "关闭本地模型面板")
        }
      }
    }
    .padding(20).frame(width: 480)
    .background(LibraryStyle.chrome).foregroundStyle(LibraryStyle.text)
    .preferredColorScheme(.dark)
    .onAppear { coordinator.refreshLocalModel() }
    .onDisappear { coordinator.cancelModelCheck() }
    .task(id: selectedFolder) {
      guard let folder = selectedFolder else { return }
      do {
        let source = try await coordinator.inspectModelFolder(folder)
        guard !Task.isCancelled, folder == selectedFolder else { return }
        candidate = source
      } catch {
        guard !Task.isCancelled, folder == selectedFolder else { return }
        clearSelection()
        selectionError = error.localizedDescription
      }
    }
    .onChange(of: coordinator.job) { _, job in
      if job == .download {
        clearSelection()
        selectionError = nil
        removalFailed = false
      }
    }
  }

  private func clearSelection() {
    selectedFolder = nil
    candidate = nil
  }

  private var preferenceDetail: String {
    if let preferenceError { return preferenceError }
    switch coordinator.labellingMode {
    case .unavailable: return "无法读取当前资料库的设置，已暂停自动标注。"
    case .enabled: return coordinator.installed ? "自动补全新导入和待处理素材的名称、标签和描述" : "安装后自动补全新导入和待处理素材的信息"
    case .manual: return coordinator.installed ? "按需手动生成，未标注的网页图片保留本地原图" : "不再提醒安装，仍可在这里安装并手动生成"
    }
  }

  private var labellingPreference: some View {
    Toggle(isOn: Binding(get: { coordinator.automaticallyLabels }, set: { changeLabelling($0) })) {
      VStack(alignment: .leading, spacing: 3) {
        Text("自动标注").font(.callout.weight(.medium))
        Text(preferenceDetail).font(.caption)
          .foregroundStyle(preferenceError != nil || coordinator.labellingMode == .unavailable ? Color.orange : LibraryStyle.muted)
          .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .toggleStyle(.switch).controlSize(.small).tint(LibraryStyle.accent)
    .disabled(!coordinator.canChangeLabelling)
    .help("仅对当前资料库生效。关闭会停止自动标注，保留已生成的信息，仍可手动生成。")
  }

  private func changeLabelling(_ enabled: Bool, confirming ids: Set<UUID> = []) {
    preferenceError = nil
    do {
      switch try coordinator.setAutomaticLabelling(enabled, confirming: ids) {
      case .saved: awaitingLabelling = nil
      case .confirm(let pending):
        pendingSetChanged = !ids.isEmpty
        awaitingLabelling = pending
      }
    } catch {
      awaitingLabelling = nil
      preferenceError = "无法保存设置，请检查当前资料库是否可写。"
    }
  }

  @ViewBuilder private var checkStatus: some View {
    Group {
      switch coordinator.modelCheck {
      case .checking:
        HStack(spacing: 7) {
          ProgressView().controlSize(.small).accessibilityHidden(true)
          Text("正在检查模型文件…")
        }
      case .verified:
        Label("模型文件检查通过", systemImage: "checkmark.circle").foregroundStyle(LibraryStyle.accent)
      case .cancelled: Text("已取消检查")
      case .incomplete, .corrupt:
        Text("模型文件校验失败。移除后可重新安装，已保存的标注会保留。").foregroundStyle(.orange)
      case .unreadable:
        Text("无法读取模型文件。请检查资料库所在磁盘是否可用。").foregroundStyle(.orange)
      case .idle:
        if coordinator.isBusy { Text("当前操作结束后可以检查或移除模型。") }
        else if !coordinator.canWriteModel { Text("当前资料库为只读。") }
        else { Text("模型文件保存在当前资料库，仅在本机分析图片和视频。") }
      }
    }
    .font(.callout).foregroundStyle(LibraryStyle.muted)
    .fixedSize(horizontal: false, vertical: true)
  }
}

@MainActor struct PromptModelInstallationView: View {
  @ObservedObject var coordinator: ImagePromptCoordinator
  var isBanner = false

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 8) {
          status
          Spacer(minLength: 4)
          controls
        }
        VStack(alignment: .leading, spacing: 6) {
          status
          controls
        }
      }
    }
    .font(.caption)
    .foregroundStyle(LibraryStyle.muted)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder private var status: some View {
    switch coordinator.modelInstallation {
    case .idle:
      if !coordinator.available {
        Text("本地推理组件不可用，请重新安装设计岛。")
      } else if !coordinator.canWriteModel {
        Text("当前资料库为只读。")
      } else {
        let space = coordinator.modelTransfer.installationSize
        Text(isBanner
          ? "本地生成名称、标签和描述（可选）  ·  预留 \(space)"
          : "本地生成名称、标签和描述\n可选安装  ·  预留 \(space)")
          .fixedSize(horizontal: false, vertical: true)
          .help("无需安装模型也能保存、浏览和编辑素材。\(coordinator.installationOutcome)")
      }
    case .downloading, .copying:
      ModelTransferBar(transfer: coordinator.modelTransfer, local: coordinator.localInstallation)
    case .verifying:
      activity("正在校验模型")
    case .installing:
      activity("正在安装模型")
    case .failed(let message):
      Label(message, systemImage: "exclamationmark.circle")
        .fixedSize(horizontal: false, vertical: true)
    case .cancelled:
      Text(coordinator.localInstallation ? "已取消从本机安装。" : "已取消模型下载。")
    case .completed:
      Label("Qwen 已安装", systemImage: "checkmark.circle")
    }
  }

  @ViewBuilder private var controls: some View {
    switch coordinator.modelInstallation {
    case .idle:
      if coordinator.available && coordinator.canWriteModel {
        downloadControls("安装 Qwen · \(coordinator.modelTransfer.downloadSize)")
      }
      if isBanner { dismissButton }
    case .failed, .cancelled:
      downloadControls(coordinator.localInstallation ? "从网络下载安装" : "重新下载安装")
      if isBanner { dismissButton }
    case .downloading, .copying, .verifying:
      Button("取消安装") { coordinator.cancel() }
        .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 26))
    case .installing:
      EmptyView()
    case .completed:
      dismissButton
    }
  }

  private var dismissButton: some View {
    Button("关闭安装提示", systemImage: "xmark") {
      coordinator.dismissModelInstallationNotice()
    }
    .labelStyle(.iconOnly)
    .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 26, padding: 0))
    .help(coordinator.installed ? "关闭安装提示" : "本次使用不再提醒，稍后可从灵感库齿轮菜单或素材详情安装")
  }

  private func activity(_ title: String) -> some View {
    HStack(spacing: 6) {
      ProgressView().controlSize(.small).accessibilityHidden(true)
      Text(title)
    }
  }

  private func downloadControls(_ title: String) -> some View {
    HStack(spacing: 2) {
      Button(title, systemImage: "arrow.down.circle") { coordinator.download() }
        .buttonStyle(LibraryButtonStyle(emphasis: .selected, height: 26))
        .help("下载 \(coordinator.modelTransfer.downloadSize)，安装需预留 \(coordinator.modelTransfer.installationSize) 可用空间\n\(coordinator.installationOutcome)")
        .disabled(!coordinator.canInstallModel)
      Link(destination: coordinator.modelSourceURL) {
        Label("查看模型来源", systemImage: "arrow.up.right").labelStyle(.iconOnly)
      }
      .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 26, padding: 0))
      .help("查看模型来源")
    }
    .fixedSize()
  }
}

@MainActor private struct ModelTransferBar: View {
  @ObservedObject var transfer: ImagePromptCoordinator.ModelTransfer
  let local: Bool

  private var label: String {
    switch transfer.recovery {
    case .waiting(let attempt, let limit): "正在重连 \(attempt)/\(limit)"
    case .resumed: "已恢复下载"
    case .restarted: "重新下载当前文件"
    case nil: local ? "复制 Qwen" : "下载 Qwen"
    }
  }

  private var hint: String {
    switch transfer.recovery {
    case .waiting: "网络连接中断，稍后自动重试。取消安装会清理本次下载。"
    case .resumed: "连接已恢复，从断点继续下载当前文件"
    case .restarted: "从头下载当前文件，之前已校验的文件会保留"
    case nil: local ? "从所选文件夹复制模型，完成后校验所有文件" : "本次安装中短暂断网会自动重试，服务器支持时从断点继续"
    }
  }

  var body: some View {
    let received = ImagePromptCoordinator.ModelTransfer.format(transfer.received)
    let amount = "\(received) / \(transfer.downloadSize)"
    let percent = "\(transfer.percent)%"
    ViewThatFits(in: .horizontal) {
      line(percent: percent, amount: amount)
      line(percent: percent)
    }
    .accessibilityElement(children: .ignore)
    .help("\(amount)\n\(hint)")
    .accessibilityLabel(label)
    .accessibilityHint(hint)
    .accessibilityValue("\(percent)，\(amount)")
  }

  private func line(percent: String, amount: String? = nil) -> some View {
    HStack(spacing: 10) {
      Text(label).fixedSize().frame(minWidth: 88, alignment: .leading)
      ProgressView(value: transfer.fraction)
        .progressViewStyle(.linear)
        .controlSize(.small)
        .frame(minWidth: 56)
      if let amount {
        Text(amount).monospacedDigit().fixedSize().frame(minWidth: 114, alignment: .trailing)
      }
      Text(percent).monospacedDigit().frame(minWidth: 32, alignment: .trailing)
    }
  }
}
