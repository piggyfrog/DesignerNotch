import SwiftUI
import WorkbenchKit

struct GuideLookupView: View {
  @ObservedObject var lookup: GuideLookup
  let back: () -> Void
  let openExercise: () -> Void
  @FocusState private var focused: Bool
  @State private var hovering: GuideTopic.ID?
  private let fade: CGFloat = 8
  private var startsPractice: Bool {
    lookup.startsPractice && lookup.returnTopic == nil && lookup.current?.id == .collect
  }
  private var backTitle: String {
    if let topic = lookup.returnTopic { return "返回" + topic.rawValue }
    return startsPractice ? "练习拖图" : "返回练习"
  }

  private func returnFromArticle() {
    if !lookup.goBack() { back() }
  }

  var body: some View {
    VStack(spacing: 14) {
      HStack(spacing: 14) {
        Button(action: returnFromArticle) {
          Label(backTitle, systemImage: startsPractice ? "cursorarrow" : "chevron.left")
            .lineLimit(1)
            .frame(height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(GuideView.accent)
        .help(startsPractice ? "用示例图片练习拖到刘海" : backTitle)
        Spacer(minLength: 0)
        searchField.frame(width: 294)
      }
      if let topic = lookup.current {
        HStack(alignment: .top, spacing: 0) {
          topics.frame(width: 146)
          Divider()
          Group {
            if let exercise = Binding($lookup.batch) {
              GuideBatchView(batch: exercise)
            } else if lookup.showingModelExample {
              LibraryAnnotationExample()
            } else {
              GuideInstructions(topic: topic, follow: lookup.follow, practice: lookup.practiceBatch,
                example: lookup.showModelExample, openExercise: openExercise,
                showsExercise: !startsPractice)
            }
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
          .padding(.horizontal, 19).padding(.vertical, 16)
        }
        .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.09)).allowsHitTesting(false))
        .clipShape(RoundedRectangle(cornerRadius: 12))
      } else {
        VStack(spacing: 15) {
          Image(systemName: "magnifyingglass").font(.system(size: 27)).foregroundStyle(.secondary)
            .accessibilityHidden(true)
          Text("没有匹配的操作").font(.headline)
          Button("查看全部操作") { clear() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .padding(.horizontal, 24).padding(.top, 10).padding(.bottom, 20)
    .onAppear { focused = true }
  }

  private var searchField: some View {
    HStack(spacing: 5) {
      WorkbenchSearchButton(focused: $focused, query: $lookup.query) {
        Image(systemName: "magnifyingglass").frame(width: 24, height: 26).contentShape(Rectangle())
      }
      .buttonStyle(.plain).foregroundStyle(.secondary)
      .keyboardShortcut("f").accessibilityLabel("搜索操作").help("搜索操作 ⌘F")
      TextField("搜索操作或快捷键", text: $lookup.query)
        .textFieldStyle(.plain).focused($focused)
        .accessibilityHint("可搜索 Qwen、Eagle 等用法，用上下方向键切换结果")
        .onExitCommand {
          if lookup.query.isEmpty || lookup.returnTopic != nil { returnFromArticle() }
          else { clear() }
        }
      if !lookup.query.isEmpty {
        Button(action: clear) {
          Image(systemName: "xmark.circle.fill").frame(width: 24, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(.secondary)
        .accessibilityLabel("清除搜索").help("清除搜索")
      }
    }
    .padding(.horizontal, 4).frame(height: 32)
    .background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
    .overlay(RoundedRectangle(cornerRadius: 8)
      .strokeBorder(focused ? GuideView.accent.opacity(0.8) : .white.opacity(0.13))
      .allowsHitTesting(false))
  }

  private func clear() {
    lookup.query = ""
    focused = true
  }

  private var topics: some View {
    ScrollViewReader { scroll in
      WorkbenchScrollView(surface: Color(white: 0.12), inset: 4, reach: fade) {
        VStack(spacing: 3 - 2 * fade) {
          ForEach(lookup.matches) { topic in
            let selected = topic.id == lookup.selection
            Button { lookup.selection = topic.id } label: {
              HStack(spacing: 7) {
                Image(systemName: topic.symbol).frame(width: 16).accessibilityHidden(true)
                Text(topic.id.rawValue).lineLimit(1)
              }
              .font(.system(size: 12, weight: .medium))
              .foregroundStyle(selected ? GuideView.accent : Color(white: 0.87))
              .padding(.horizontal, 8)
              .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
              .background {
                RoundedRectangle(cornerRadius: 7)
                  .fill(selected ? GuideView.accent.opacity(0.15) :
                    .white.opacity(hovering == topic.id ? 0.08 : 0))
              }
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(topic.heading)
            .onHover { active in
              if active { hovering = topic.id }
              else if hovering == topic.id { hovering = nil }
            }
            // Reveal the whole row clear of the scroll-edge fade without
            // increasing spacing or the button's hit area.
            .padding(.vertical, fade)
            .id(topic.id.rawValue)
          }
        }
        .padding(.horizontal, 8)
      }
      .background(.black.opacity(0.12))
      .task(id: lookup.selection) {
        await Task.yield()
        guard let id = lookup.selection, !Task.isCancelled else { return }
        scroll.scrollTo(id.rawValue)
      }
    }
  }
}

struct GuideInstructions: View {
  let topic: GuideTopic
  var follow: (GuideTopic.ID) -> Void = { _ in }
  var practice: () -> Void = {}
  var example: () -> Void = {}
  var openExercise: () -> Void = {}
  var showsExercise = true

  var body: some View {
    VStack(alignment: .leading, spacing: topic.keys.isEmpty ? 15 : 11) {
      HStack(spacing: 6) {
        Text(topic.heading)
          .font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
        if topic.id == .model {
          Spacer(minLength: 0)
          Button("标注示例", action: example)
            .buttonStyle(.bordered).controlSize(.small)
            .foregroundStyle(GuideView.accent).fixedSize()
            .textSelection(.disabled)
            .help("用预设图片对比标注前后的搜索结果，无需安装模型")
        } else if showsExercise, let title = topic.exerciseLabel {
          Spacer(minLength: 0)
          Button(title, action: openExercise)
            .buttonStyle(.bordered).controlSize(.small)
            .foregroundStyle(GuideView.accent).fixedSize()
            .textSelection(.disabled)
            .help(topic.id == .capture ? "在示例图上练习，不会截取桌面" : topic.heading)
            .accessibilityHint("用示例图练习" + topic.id.rawValue)
        }
      }
      ForEach(topic.instructions.indices, id: \.self) { index in
        HStack(alignment: topic.keys.isEmpty ? .firstTextBaseline : .center, spacing: 9) {
          if topic.keys.isEmpty {
            Text("\(index + 1)").font(.system(size: 12, weight: .semibold)).monospacedDigit()
              .foregroundStyle(GuideView.accent)
          }
          Text(topic.instructions[index]).lineSpacing(3)
            .font(.system(size: 13)).foregroundStyle(Color(white: 0.84))
            .fixedSize(horizontal: false, vertical: true)
          if topic.keys.indices.contains(index) {
            Spacer(minLength: 0)
            Text(topic.keys[index]).font(.system(size: 12, weight: .medium))
              .frame(minWidth: 32, minHeight: 22)
              .padding(.horizontal, 7)
              .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
          }
        }
        .accessibilityElement(children: .combine)
      }
      if !topic.related.isEmpty {
        HStack(spacing: 8) {
          if topic.id == .chrome {
            Button("练习勾选", action: practice).help("用三张示例图练习批量收藏")
          }
          ForEach(topic.related, id: \.self) { destination in
            Button(destination.rawValue) { follow(destination) }
          }
          if topic.offersChromeGuide {
            Link(destination: ChromeListing.store) {
              Label("前往商店", systemImage: "arrow.up.right")
            }
            .help("在浏览器中打开「设计岛 · 网页收藏」商店页面")
            Link(destination: ChromeListing.connection) {
              Label("连接说明", systemImage: "arrow.up.right")
            }
            .help("在浏览器中打开 GitHub 上的 Mac 接收端连接说明")
          }
        }
        .buttonStyle(.bordered).controlSize(.small)
        .foregroundStyle(GuideView.accent)
        .fixedSize()
        .textSelection(.disabled)
      }
    }
    .textSelection(.enabled)
  }
}
