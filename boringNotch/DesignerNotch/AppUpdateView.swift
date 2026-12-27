import AppKit
import SwiftUI
import WorkbenchKit

struct AppUpdateView: View {
  let page: AppUpdatePage
  let icon: NSImage
  let perform: (AppUpdateAction) -> Void

  private let accent = Color(red: 0.76, green: 0.68, blue: 1)
  private let primary = Color(red: 0.39, green: 0.29, blue: 0.76)
  private var storeOnly: Bool { !page.manual && page.newer == nil }
  private var headline: String {
    if page.catalog == nil { return "正在检查更新…" }
    if page.retrying && page.retry == .release { return "正在检查设计岛版本…" }
    if let update = page.newer { return "设计岛 \(update.version) 可用" }
    if storeOnly { return "Chrome 扩展已上架" }
    guard let current = page.current, let release = page.catalog?.release else { return "无法确认最新版本" }
    return current == release.version ? "设计岛已是最新版本" : "暂无更新版本"
  }

  private var subtitle: String {
    if storeOnly { return "设计岛 · 网页收藏" }
    guard let current = page.current else { return "无法读取当前版本" }
    if let update = page.newer {
      return "当前版本 \(current)   ·   \(update.prerelease ? "公开过程版" : "正式版")"
    }
    return "当前版本 \(current)"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack(spacing: 12) {
        Image(nsImage: icon).resizable().frame(width: 62, height: 62).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 6) {
          Text(headline).font(.system(size: 18, weight: .semibold))
          Text(subtitle).font(.system(size: 13)).foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
        if page.catalog == nil || (page.retrying && page.retry == .release) {
          ProgressView().controlSize(.small)
        }
      }
      if let catalog = page.catalog, page.manual || catalog.chrome != nil {
        if !storeOnly { Divider() }
        extensionInfo(catalog.chrome)
      }
      if page.linkFailed {
        Label("无法打开链接，请检查默认浏览器后重试。", systemImage: "exclamationmark.circle")
          .font(.callout).foregroundStyle(.orange)
      }
      actions
    }
    .padding(.horizontal, 22).padding(.top, 2).padding(.bottom, 20)
    .frame(width: 388).fixedSize(horizontal: false, vertical: true)
    .preferredColorScheme(.dark)
  }

  private func extensionInfo(_ listing: ChromeListing?) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      if !storeOnly {
        HStack(spacing: 8) {
          Image(systemName: "puzzlepiece.extension.fill").foregroundStyle(accent)
          Text("Chrome 扩展").fontWeight(.medium)
          Spacer()
          switch listing {
          case .reviewing: Text("商店审核中").foregroundStyle(.secondary)
          case .unavailable: Text("暂未上架").foregroundStyle(.secondary)
          case .available: Text("已上架").foregroundStyle(accent)
          case nil:
            if page.retrying {
              Text("正在检查…").foregroundStyle(.secondary)
              ProgressView().controlSize(.small)
            } else {
              Text("暂时无法获取状态").foregroundStyle(.secondary)
              if page.retry == .chrome {
                Button("重试") { perform(.retry) }
                  .buttonStyle(.link).foregroundStyle(accent)
                  .help(AppUpdatePage.Retry.chrome.rawValue)
              }
            }
          }
        }
      }
      if listing == .available {
        Text("首次使用时，请在 Chrome 添加扩展，再按连接说明注册 Mac 接收端。")
          .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 18) {
          link("连接说明", .guide)
          if page.newer != nil { link("前往商店", .store) }
        }
      } else if page.manual {
        link("连接说明", .guide)
      }
    }
  }

  private func link(_ title: String, _ action: AppUpdateAction) -> some View {
    Button { perform(action) } label: {
      HStack(spacing: 4) {
        Text(title)
        Image(systemName: "arrow.up.right").font(.caption).accessibilityHidden(true)
      }.contentShape(Rectangle())
    }
    .buttonStyle(.link).foregroundStyle(accent)
    .help(action == .store ? "在浏览器中打开 Chrome 应用商店" : "在浏览器中打开 GitHub 教程")
  }

  private var actions: some View {
    HStack(spacing: 10) {
      if let newer = page.newer, page.automatic {
        Button("跳过此版") { perform(.skip) }.buttonStyle(.plain).foregroundStyle(.secondary)
          .help("只跳过设计岛 \(newer.version.description)，仍可手动检查")
      }
      Spacer(minLength: 0)
      if let retry = page.retry, retry != .chrome, !page.retrying {
        Button("重试") { perform(.retry) }.help(retry.rawValue)
      }
      if page.newer != nil || page.catalog?.chrome == .available {
        if page.automatic {
          Button("稍后提醒") { perform(.later) }
            .help(page.hasBothAnnouncements
              ? "24 小时后打开灵感库或工作台时，再次提醒这两项"
              : "24 小时后打开灵感库或工作台时再次提醒")
        } else {
          Button("关闭") { perform(.close) }
        }
        if page.newer != nil {
          Button("查看更新") { perform(.release) }
            .buttonStyle(.borderedProminent).tint(primary).help("在 GitHub 查看更新内容和安装包")
        } else {
          Button("前往商店") { perform(.store) }
            .buttonStyle(.borderedProminent).tint(primary).help("在浏览器中打开 Chrome 应用商店")
        }
      } else {
        Button(page.catalog == nil ? "取消" : "完成") { perform(.close) }
          .keyboardShortcut(.defaultAction)
      }
    }.controlSize(.large)
  }
}

@MainActor final class AppUpdatePanel: NSPanel {
  private let perform: (AppUpdateAction) -> Void

  init(perform: @escaping (AppUpdateAction) -> Void) {
    self.perform = perform
    super.init(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
    WorkbenchAppearance.apply(to: self)
    title = "设计岛更新"
    titleVisibility = .hidden
    titlebarAppearsTransparent = true
    titlebarSeparatorStyle = .none
    isReleasedWhenClosed = false
    hidesOnDeactivate = true
    collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
  }

  func show(_ page: AppUpdatePage) {
    let host = NSHostingView(rootView: AppUpdateView(page: page, icon: NSApp.applicationIconImage,
      perform: perform))
    let previous = frame
    let reposition = contentView is NSHostingView<AppUpdateView>
    contentView = host
    setContentSize(host.fittingSize)
    if reposition {
      setFrameTopLeftPoint(NSPoint(x: previous.minX, y: previous.maxY))
    } else {
      center()
    }
    if page.manual && page.catalog == nil { NSApp.activate(ignoringOtherApps: true) }
    if NSApp.isActive || !reposition { makeKeyAndOrderFront(nil) }
  }

  override func cancelOperation(_ sender: Any?) { perform(.close) }
  override func performClose(_ sender: Any?) { perform(.close) }
}
