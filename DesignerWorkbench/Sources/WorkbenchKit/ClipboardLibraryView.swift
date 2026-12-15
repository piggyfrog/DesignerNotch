import IslandCore
import SwiftUI

@MainActor struct ClipboardLibraryView: View {
  @ObservedObject var model: WorkbenchModel
  let inIsland: Bool
  @State private var expandedText: UUID?
  @FocusState private var searchFocused: Bool

  var body: some View {
    let items = model.filteredClipboardItems
    VStack(alignment: .leading, spacing: 10) {
      toolbar
      status(visible: items)
      if items.isEmpty {
        let emptyLibrary = model.clipboardItems.isEmpty
        (emptyLibrary ? WorkbenchSymbol.clipboard : .search).label(emptyLibrary ? "剪贴板库为空" : "没有匹配的记录")
          .font(.callout).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(14)
      } else {
        WorkbenchScrollView(surface: .black, inset: 0, reach: inIsland ? 9 : 0) {
          LazyVStack(spacing: 0) {
            ForEach(items) { item in
              row(item)
              if item.id != items.last?.id {
                Divider().padding(.leading, 44)
              }
            }
          }
          .background(LibraryStyle.card, in: RoundedRectangle(cornerRadius: LibraryStyle.cardCorner))
          .overlay {
            RoundedRectangle(cornerRadius: LibraryStyle.cardCorner)
              .strokeBorder(LibraryStyle.stroke)
              .allowsHitTesting(false)
          }
        }
      }
    }
  }

  private var toolbar: some View {
    HStack(spacing: 8) {
      HStack(spacing: 7) {
        WorkbenchGlyph(.search)
          .foregroundStyle(LibraryStyle.muted)
          .accessibilityHidden(true)
        TextField("搜索剪贴板", text: $model.clipboardQuery)
          .textFieldStyle(.plain)
          .focused($searchFocused)
          .accessibilityLabel("搜索剪贴板")
        if !model.clipboardQuery.isEmpty {
          Button {
            model.clipboardQuery = ""
          } label: {
            WorkbenchGlyph(.closeCircle).foregroundStyle(LibraryStyle.muted)
          }
          .buttonStyle(.plain)
          .help("清除搜索")
          .accessibilityLabel("清除搜索")
        }
      }
      .font(.callout)
      .padding(.horizontal, 9)
      .frame(height: 30)
      .libraryField(focused: searchFocused, fill: .white.opacity(0.055))

      Button {
        _ = model.importClipboard()
      } label: {
        Label {
          Text("粘贴并保存")
        } icon: {
          WorkbenchGlyph(.paste, size: 12).frame(width: 13, height: 13)
        }
      }
      .buttonStyle(LibraryButtonStyle(height: 30))
    }
  }

  @ViewBuilder private func status(visible: [ShelfItem]) -> some View {
    let count = model.clipboardRetryCount
    let summary = count > 1 || (count == 1 && !model.clipboardIntents.contains { intent in
      model.clipboardNeedsRetry(intent) && visible.contains { $0.id == intent.clipboardID }
    })
    if let notice = model.clipboardNotice ?? (summary ? "\(count) 张图片入库未完成" : nil) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(notice)
          .frame(maxWidth: .infinity, alignment: .leading)
          .fixedSize(horizontal: false, vertical: true)
        if summary { retryButton(id: nil, count: count) }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }

  private func retryButton(id: UUID?, count: Int) -> some View {
    let reason = !model.mayWrite ? "资料库暂不可写" : !model.clipboardPauseReasons.isEmpty ? "入库已暂停" : nil
    return Button(count > 1 ? "全部重试" : "重试入库") {
      model.retryClipboardPromotions(only: id)
    }
    .buttonStyle(LibraryButtonStyle(height: 22, padding: 7, cornerRadius: 5))
    .disabled(reason != nil)
    .help(reason ?? (count > 1 ? "重试所有 \(count) 张未完成的图片" : "重新将这张图片加入灵感库"))
  }

  private func row(_ item: ShelfItem) -> some View {
    let intent = model.clipboardIntents.first { $0.clipboardID == item.id }
    let retry = intent.map { model.clipboardNeedsRetry($0) } ?? false
    let isImage = item.text == nil
    let isExpanded = expandedText == item.id

    return VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        Button {
          if isImage {
            model.previewingImage = item
          } else {
            expandedText = isExpanded ? nil : item.id
          }
        } label: {
          HStack(spacing: 8) {
            if isImage {
              GalleryThumbnail(file: model.clipboardLibrary?.fileURL(for: item))
                .frame(width: 26, height: 26)
                .background(LibraryStyle.well)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(LibraryStyle.stroke))
                .help("预览图片")
            } else {
              WorkbenchGlyph(.text, size: 13)
                .frame(width: 26, height: 24)
                .foregroundStyle(LibraryStyle.muted)
                .accessibilityHidden(true)
            }
            WorkbenchFittingText(item.title, truncation: isImage ? .middle : .tail)
              .foregroundStyle(LibraryStyle.text)
            if isImage {
              Text(item.created, format: .dateTime.month(.twoDigits).day(.twoDigits).hour().minute().second())
                .font(.caption.monospacedDigit()).foregroundStyle(LibraryStyle.muted)
                .lineLimit(1).layoutPriority(1)
            } else {
              WorkbenchGlyph(isExpanded ? .collapse : .openBelow, size: 10)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
        }
        .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 24, padding: 0))
        .accessibilityLabel(item.title)
        .imageCopyMenu(when: isImage, enabled: model.clipboardLibrary?.fileURL(for: item) != nil) {
          model.copyClipboardItem(item)
        }
        .accessibilityValue(isImage ? item.created.formatted(date: .abbreviated, time: .standard) : "")
        .accessibilityHint(isImage ? "预览图片" : isExpanded ? "收起文字" : "展开文字")

        HStack(spacing: 2) {
          if let intent {
            rowAction(
              retry ? "结束重试" : "取消固定和入库", symbol: retry ? .close : .unpin,
              help: retry ? "结束重试，保留剪贴板副本" : PinStripAccessoryMode.clipboardCancel.actionHelp
            ) {
              model.cancelClipboardPin(intent.id)
            }
            .disabled(!model.mayWrite)
          } else if isImage {
            let target = model.pinTargetID(item)
            let pinned = model.isPinned(target)
            let reason = model.pinActionUnavailableReason(for: target)
            rowAction(pinned ? "取消固定" : "固定到图钉栏", symbol: pinned ? .unpin : .pin,
              help: reason ?? (pinned ? "取消固定，保留灵感库和剪贴板副本" : "固定并加入灵感库")) {
              if pinned { model.unpin(target) }
              else { _ = model.pinClipboardRecord(item) }
            }
            .disabled(reason != nil)
          }
          LibraryCopyButton(title: isImage ? "复制图片" : "复制文字", iconOnly: true) {
            model.copyClipboardItem(item)
          }
          let needsResolution = intent?.phase == .committing
          rowAction("删除剪贴板记录 " + item.title, symbol: .trash,
            help: needsResolution ? "请先重试入库或结束重试" :
              intent != nil ? "删除剪贴板记录并取消入库" : "删除剪贴板记录") {
            model.removeClipboardItem(item)
          }
          .disabled(!model.mayWrite || needsResolution)
        }
      }
      if isExpanded, let text = item.text {
        ScrollView {
          Text(text)
            .textSelection(.enabled)
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 120)
        .padding(.leading, 34)
      }
      if let intent {
        HStack(spacing: 6) {
          if retry {
            Text("入库未完成").foregroundStyle(.orange)
            retryButton(id: intent.id, count: 1)
              .accessibilityLabel("重新入库 \(item.title)")
          } else {
            Text("\(intent.secondsRemaining(at: model.clipboardNow)) 秒后加入灵感库")
              .foregroundStyle(.secondary)
          }
        }
        .font(.caption2.monospacedDigit())
        .padding(.leading, 34)
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
  }

  private func rowAction(
    _ title: String, symbol: WorkbenchSymbol, help: String? = nil, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      WorkbenchGlyph(symbol, size: 13)
        .frame(width: 26, height: 24)
        .contentShape(Rectangle())
    }
    .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 24, padding: 0))
    .help(help ?? title)
    .accessibilityLabel(title)
  }
}
