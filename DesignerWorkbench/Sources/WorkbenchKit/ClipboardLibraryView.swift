import IslandCore
import SwiftUI

@MainActor struct ClipboardLibraryView: View {
  @ObservedObject var model: WorkbenchModel
  @State private var expandedText: UUID?
  @FocusState private var searchFocused: Bool

  var body: some View {
    let items = model.filteredClipboardItems
    VStack(alignment: .leading, spacing: 10) {
      toolbar
      status
      if items.isEmpty {
        let emptyLibrary = model.clipboardItems.isEmpty
        (emptyLibrary ? WorkbenchSymbol.clipboard : .search).label(emptyLibrary ? "剪贴板库为空" : "没有匹配的记录")
          .font(.callout).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(14)
      } else {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(items) { item in
              row(item)
              if item.id != items.last?.id {
                Divider().padding(.leading, 36)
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

  @ViewBuilder private var status: some View {
    let canRetry = model.clipboardIntents.contains { $0.phase == .committing }
    if let notice = model.clipboardNotice ?? (canRetry ? "图片待加入灵感库" : nil) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(notice)
          .frame(maxWidth: .infinity, alignment: .leading)
          .fixedSize(horizontal: false, vertical: true)
        if canRetry {
          Button("重试") { model.retryClipboardPromotions() }
            .buttonStyle(.borderless)
        }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }

  private func row(_ item: ShelfItem) -> some View {
    let intent = model.clipboardIntents.first { $0.clipboardID == item.id }
    let isImage = item.text == nil
    let isExpanded = expandedText == item.id

    return VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        WorkbenchGlyph(isImage ? .photo : .text, size: 13)
          .frame(width: 16, height: 16)
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
        Button {
          if isImage {
            model.previewingImage = item
          } else {
            expandedText = isExpanded ? nil : item.id
          }
        } label: {
          HStack(spacing: 5) {
            Text(item.title).lineLimit(1)
            if !isImage {
              WorkbenchGlyph(isExpanded ? .collapse : .openBelow, size: 10)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(item.title)
        .accessibilityHint(isImage ? "预览图片" : isExpanded ? "收起文字" : "展开文字")

        HStack(spacing: 2) {
          if let intent {
            let pending = intent.phase == .pending
            rowAction(pending ? "取消固定" : "结束重试", symbol: pending ? .unpin : .close) {
              model.cancelClipboardPin(intent.id)
            }
          } else if isImage {
            rowAction("固定图片", symbol: .pin) {
              _ = model.pinClipboardRecord(item)
            }
          }
          rowAction("复制", symbol: .copy) { model.copyClipboardItem(item) }
          rowAction("删除剪贴板记录 " + item.title, symbol: .trash,
            help: "删除剪贴板记录") {
            model.removeClipboardItem(item)
          }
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
        .padding(.leading, 24)
      }
      if let intent, intent.phase == .pending {
        let seconds = max(0, Int(ceil(intent.deadline.timeIntervalSince(model.clipboardNow))))
        Text("\(seconds) 秒后加入灵感库")
          .font(.caption2.monospacedDigit())
          .foregroundStyle(.secondary)
          .padding(.leading, 24)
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
    .buttonStyle(.borderless)
    .help(help ?? title)
    .accessibilityLabel(title)
  }
}
