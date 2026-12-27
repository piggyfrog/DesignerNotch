import AppKit
import SwiftUI

/// A read-only comparison of the two versions already retained for undo.
struct LibraryGenerationChanges: Equatable {
  struct Version: Equatable {
    let name: String
    let tags: [String]
    let description: String?
  }

  let before: Version
  let current: Version
  var changedName: Bool { before.name != current.name }
  var changedTags: Bool { before.tags != current.tags }
  var changedDescription: Bool { before.description != current.description }
  var reordered: Bool { changedTags && Set(before.tags) == Set(current.tags) }

  var fields: [String] {
    var result: [String] = []
    if changedName { result.append("名称") }
    if changedTags { result.append(reordered ? "标签顺序" : "标签") }
    if changedDescription { result.append("描述") }
    return result
  }

  var help: String {
    "对比生成前后的" + fields.joined(separator: "、")
  }
}

struct LibraryGenerationComparison: View {
  @ObservedObject var prompts: ImagePromptCoordinator
  let id: UUID
  let dismiss: () -> Void
  let undo: (ImagePromptCoordinator.Regeneration) -> Void

  private var change: ImagePromptCoordinator.Regeneration? {
    guard let last = prompts.lastRegeneration, last.id == id else { return nil }
    return last
  }

  var body: some View {
    VStack(spacing: 14) {
      if let change {
        let values = change.comparison
        columns {
          Text("生成前").foregroundStyle(LibraryStyle.muted)
        } right: {
          Text("当前").foregroundStyle(LibraryStyle.accent)
        }
        .font(.headline).accessibilityAddTraits(.isHeader)
        LibraryStyle.divider
        let limit = min(320, max(180, (NSScreen.main?.visibleFrame.height ?? 720) - 214))
        ScrollView { detail(values) }
          .scrollBounceBehavior(.basedOnSize)
          .frame(maxHeight: limit)
          .fixedSize(horizontal: false, vertical: true)
      } else {
        Text("素材信息已变化，请关闭后查看最新内容。")
          .foregroundStyle(LibraryStyle.muted).padding(.vertical, 18)
      }
      LibraryStyle.divider
      HStack(spacing: 10) {
        if let change {
          Button("撤销生成", systemImage: "arrow.uturn.backward") { undo(change) }
            .buttonStyle(LibraryButtonStyle())
            .disabled(!prompts.canUndoRegeneration(change))
            .help(change.help).accessibilityHint(change.help)
          if !change.comparison.changedName {
            WorkbenchFittingText(change.item.title).font(.caption).foregroundStyle(LibraryStyle.muted)
          }
        }
        Spacer(minLength: 4)
        Button("关闭", action: dismiss)
          .buttonStyle(LibraryButtonStyle(emphasis: .primary))
          .keyboardShortcut(.cancelAction).fixedSize()
      }
    }
    .padding(20)
    .frame(width: min(608, (NSScreen.main?.visibleFrame.width ?? 900) - 44))
    .foregroundStyle(LibraryStyle.text)
    .background(LibraryStyle.chrome)
    .preferredColorScheme(.dark)
  }

  private func detail(_ values: LibraryGenerationChanges) -> some View {
    VStack(alignment: .leading, spacing: 18) {
      if values.changedName {
        row("名称") {
          value(values.before.name, version: "生成前")
        } right: {
          value(values.current.name, version: "当前")
        }
      }
      if values.changedTags {
        row(values.reordered ? "标签顺序" : "标签") {
          tags(values.before.tags, comparing: values.current.tags, added: false)
        } right: {
          tags(values.current.tags, comparing: values.before.tags, added: true)
        }
      }
      if values.changedDescription {
        row("描述") {
          value(values.before.description, version: "生成前")
        } right: {
          value(values.current.description, version: "当前")
        }
      }
    }
  }

  private func columns<L: View, R: View>(@ViewBuilder left: () -> L, @ViewBuilder right: () -> R) -> some View {
    HStack(alignment: .top, spacing: 24) {
      left().frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
      right().frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }
  }

  private func row<L: View, R: View>(_ name: String, @ViewBuilder left: () -> L, @ViewBuilder right: () -> R) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      Text(name).font(.subheadline.weight(.medium)).foregroundStyle(LibraryStyle.muted)
        .accessibilityAddTraits(.isHeader)
      columns(left: left, right: right)
    }
    .accessibilityElement(children: .contain)
  }

  private func value(_ text: String?, version: String) -> some View {
    Text(verbatim: text ?? "暂无")
      .foregroundStyle(text == nil ? LibraryStyle.muted : LibraryStyle.text)
      .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
      .textSelection(.enabled)
      .accessibilityLabel(version + "，" + (text ?? "暂无"))
  }

  @ViewBuilder private func tags(_ tags: [String], comparing other: [String], added: Bool) -> some View {
    if tags.isEmpty {
      value(nil, version: added ? "当前" : "生成前")
    } else {
      LibraryTagFlow {
        ForEach(tags, id: \.self) { tag in
          let changed = !other.contains(tag)
          let ink = changed ? (added ? LibraryStyle.accent : Color.orange) : LibraryStyle.muted
          HStack(spacing: 4) {
            if changed {
              Image(systemName: added ? "plus" : "minus").font(.system(size: 9, weight: .semibold))
            }
            Text(verbatim: tag).lineLimit(1)
          }
          .font(.callout).padding(.horizontal, 8).padding(.vertical, 4)
          .foregroundStyle(ink)
          .background(ink.opacity(changed ? 0.14 : 0.08), in: RoundedRectangle(cornerRadius: 6))
          .help(tag)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel((changed ? (added ? "新增" : "移除") : "保留") + "标签，" + tag)
        }
      }
    }
  }
}
