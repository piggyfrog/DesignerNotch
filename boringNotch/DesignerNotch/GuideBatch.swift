import SwiftUI

/// Matches the extension's empty initial selection, select-all and confirm
/// behavior. This exercise has no browser, file or library destination.
struct GuideBatch: Equatable {
  typealias Item = GuidePractice.Print
  private(set) var selected: Set<Item> = []
  private(set) var submitted = false

  var items: [Item] { Item.allCases.filter(selected.contains) }
  var all: Bool { selected.count == Item.allCases.count }

  mutating func toggle(_ item: Item) {
    guard !submitted else { return }
    if !selected.insert(item).inserted { selected.remove(item) }
  }

  mutating func toggleAll() {
    guard !submitted else { return }
    selected = all ? [] : Set(Item.allCases)
  }

  mutating func confirm() {
    guard !selected.isEmpty else { return }
    submitted = true
  }
}

struct GuideBatchView: View {
  @Binding var batch: GuideBatch
  @State private var hovered: GuideBatch.Item?

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      Text("批量收藏练习").font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
      if batch.submitted {
        Spacer(minLength: 4)
        HStack(spacing: 10) {
          ForEach(batch.items, id: \.self) { item in
            GuidePractice.artwork(item, side: 76).accessibilityLabel(item.rawValue)
          }
        }
        .frame(maxWidth: .infinity)
        Label("已选中 \(batch.selected.count) 张示例图", systemImage: "checkmark.circle.fill")
          .font(.system(size: 14, weight: .medium)).foregroundStyle(GuideView.accent)
          .frame(maxWidth: .infinity).padding(.top, 7)
        Text("练习不会把示例图存入灵感库。")
          .foregroundStyle(.secondary).frame(maxWidth: .infinity)
        Spacer(minLength: 4)
        action("重新练习") { batch = GuideBatch() }
      } else {
        HStack {
          Text("已选 \(batch.selected.count) / \(GuideBatch.Item.allCases.count)")
            .monospacedDigit().foregroundStyle(.secondary)
          Spacer()
          Button(batch.all ? "取消全选" : "全选") { batch.toggleAll() }
            .buttonStyle(.plain).foregroundStyle(GuideView.accent)
        }
        VStack(spacing: 6) {
          ForEach(GuideBatch.Item.allCases, id: \.self) { item in
            row(item)
          }
        }
        Spacer(minLength: 0)
        action("添加选中素材", enabled: !batch.selected.isEmpty) {
          hovered = nil
          batch.confirm()
        }
          .help("只练习选择，不会添加到真实灵感库")
      }
    }
    .font(.system(size: 13))
  }

  private func row(_ item: GuideBatch.Item) -> some View {
    let selected = batch.selected.contains(item)
    return Button { batch.toggle(item) } label: {
      HStack(spacing: 10) {
        Image(systemName: selected ? "checkmark.square.fill" : "square")
          .font(.system(size: 15)).foregroundStyle(selected ? GuideView.accent : Color(white: 0.65))
        GuidePractice.artwork(item, side: 40)
        Text(item.rawValue)
        Spacer()
      }
      .frame(height: 54)
      .padding(.horizontal, 10)
      .background {
        RoundedRectangle(cornerRadius: 7)
          .fill(selected ? GuideView.accent.opacity(hovered == item ? 0.20 : 0.13)
            : .white.opacity(hovered == item ? 0.10 : 0.04))
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { inside in
      if inside { hovered = item }
      else if hovered == item { hovered = nil }
    }
    .accessibilityLabel(item.rawValue)
    .accessibilityValue(selected ? "已选" : "未选")
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func action(_ label: String, enabled: Bool = true, _ press: @escaping () -> Void) -> some View {
    Button(action: press) {
      Text(label).fontWeight(.medium).frame(maxWidth: .infinity, minHeight: 30)
        .foregroundStyle(enabled ? Color(white: 0.12) : .white.opacity(0.58))
        .background(enabled ? GuideView.accent : .white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain).disabled(!enabled)
  }
}
