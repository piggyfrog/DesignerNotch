import SwiftUI

enum LibraryStyle {
  static let chrome = Color(red: 0.126, green: 0.129, blue: 0.147)
  static let canvas = Color(red: 0.073, green: 0.076, blue: 0.088)
  static let panel = Color(red: 0.100, green: 0.103, blue: 0.120)
  static let card = Color(red: 0.145, green: 0.150, blue: 0.173)
  static let well = Color.black.opacity(0.22)
  static let accent = Color(red: 0.78, green: 0.71, blue: 0.99)
  static let text = Color(white: 0.94)
  static let muted = Color(red: 0.64, green: 0.66, blue: 0.72)
  static let stroke = Color.white.opacity(0.09)
  static let selection = accent.opacity(0.15)
  static let corner: CGFloat = 8
  static let cardCorner: CGFloat = 10
  static let sidebarInset: CGFloat = 10
  static let inspectorInset: CGFloat = 14

  static var divider: some View { Divider().overlay(stroke).accessibilityHidden(true) }
}

/// Measure with the actual font and available space. Only the clipped variant has a tooltip.
public struct WorkbenchFittingText: View {
  let text: String
  let lines: Int
  let truncation: Text.TruncationMode
  private var highlighted: AttributedString?

  public init(_ text: String, lines: Int = 1, truncation: Text.TruncationMode = .middle) {
    self.text = text
    self.lines = lines
    self.truncation = truncation
  }

  init(_ text: String, matching query: ShelfGalleryQuery, lines: Int) {
    self.init(text, lines: lines)
    highlighted = query.highlighted(text)
  }

  public var body: some View {
    let label = highlighted.map { Text($0) } ?? Text(verbatim: text)
    let clipped = label.lineLimit(lines).truncationMode(truncation)
    if lines == 1 {
      ViewThatFits(in: .horizontal) {
        if !text.contains(where: \.isNewline) {
          label.fixedSize(horizontal: true, vertical: false)
        }
        clipped.help(text)
      }
    } else {
      // Use the limited paragraph as the vertical budget, including in a scroll view.
      clipped.hidden().overlay(alignment: .topLeading) {
        ViewThatFits(in: .vertical) {
          label.lineLimit(nil).fixedSize(horizontal: false, vertical: true)
          clipped.help(text)
        }
      }
    }
  }
}

extension ShelfGalleryQuery {
  /// Only the inspector and a revealed card render emphasis. Attributed
  /// text is never persisted or generated for the whole search result.
  func highlights(_ value: String) -> Bool {
    guard !text.isEmpty else { return false }
    return value.localizedStandardContains(text) || searchTerms.contains(where: value.localizedStandardContains)
  }

  func highlighted(_ value: String) -> AttributedString? {
    guard !text.isEmpty, !value.isEmpty, value.utf8.count <= 65_536 else { return nil }
    let terms = value.localizedStandardContains(text) ? [text] : searchTerms
    var content = AttributedString(value)
    var marked = 0
    for term in terms where !term.isEmpty {
      var start = value.startIndex
      while marked < 32, start < value.endIndex, let match = value.range(of: term,
        options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
        range: start..<value.endIndex, locale: .current), !match.isEmpty
      {
        start = match.upperBound
        guard let span = Range(match, in: content) else { continue }
        content[span].foregroundColor = Color.white
        content[span].backgroundColor = LibraryStyle.accent.opacity(0.28)
        marked += 1
      }
    }
    return marked == 0 ? nil : content
  }

  func label(_ value: String) -> Text {
    highlighted(value).map { Text($0) } ?? Text(verbatim: value)
  }
}

struct LibrarySourceLink: View {
  let source: URL
  let open: (URL) -> Void
  @State private var hovered = false

  private static let readableSegment = CharacterSet.alphanumerics.union(.nonBaseCharacters)
    .union(CharacterSet(charactersIn: " -._~()"))
  private static let previewParameters: Set<String> = ["size", "w", "h", "width", "height", "format", "quality", "fit"]

  static func hoverAddress(_ source: URL) -> String {
    let address = source.absoluteString
    let base = address.prefix { $0 != "?" && $0 != "#" }
    var display = String(base)
    let path = source.path(percentEncoded: true)
    if path.contains("%"), base.hasSuffix(path) {
      // Keep escaped separators and control characters literal. Decode ordinary names as a unit.
      let readable = path.split(separator: "/", omittingEmptySubsequences: false).map { part -> String in
        guard let name = part.removingPercentEncoding,
          name.unicodeScalars.allSatisfy(readableSegment.contains) else { return String(part) }
        return name
      }
      display = String(base.dropLast(path.count)) + readable.joined(separator: "/")
    }
    if base.endIndex != address.endIndex {
      // A short link can still include a private share token. Keep the actual open/copy URL intact.
      if address.count <= 112, source.fragment == nil,
        let query = URLComponents(url: source, resolvingAgainstBaseURL: false)?.queryItems, !query.isEmpty,
        query.allSatisfy({ previewParameters.contains($0.name.lowercased()) }) {
        display += address[base.endIndex...]
      } else {
        display += "…"
      }
    }
    guard display.count > 112 else { return display }
    var prefix = display.prefix(111)
    if let escape = prefix.suffix(2).lastIndex(of: "%") { prefix = prefix[..<escape] }
    return prefix + "…"
  }

  var body: some View {
    let host = source.host ?? "打开来源"
    Button { open(source) } label: {
      HStack(spacing: 4) {
        Text(verbatim: host).lineLimit(1).truncationMode(.middle).underline(hovered)
        Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
          .accessibilityHidden(true)
      }
      .foregroundStyle(hovered ? LibraryStyle.text : LibraryStyle.accent)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .onDisappear { hovered = false }
    .help(Self.hoverAddress(source))
    .accessibilityLabel("打开来源 · \(host)")
  }
}

struct LibraryCopyButton: View {
  let title: String
  var iconOnly = false
  let copy: () -> Bool
  private struct Feedback: Identifiable {
    let id = UUID()
    let success: Bool
    var title: String { success ? "已复制" : "复制失败" }
    var symbol: WorkbenchSymbol { success ? .selected : .warning }
  }
  @State private var feedback: Feedback?

  var body: some View {
    let label = feedback?.title ?? title
    Button { feedback = Feedback(success: copy()) } label: {
      let content = Group {
        if iconOnly {
          WorkbenchGlyph(feedback?.symbol ?? .copy, size: 13).frame(width: 26, height: 24)
            .help(label)
        } else {
          // Keep the same width while the success or failure text is visible.
          Text(title).hidden().overlay { Text(label) }
        }
      }
      if let feedback {
        content.foregroundStyle(feedback.success ? LibraryStyle.accent : Color.orange)
      } else {
        content
      }
    }
    .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: iconOnly ? 24 : 28, padding: iconOnly ? 0 : 7))
    .accessibilityLabel(label)
    .task(id: feedback?.id) {
      guard let current = feedback else { return }
      do { try await Task.sleep(for: .milliseconds(current.success ? 1200 : 2400)) }
      catch { return }
      if feedback?.id == current.id { feedback = nil }
    }
    .onDisappear { feedback = nil }
  }
}

struct LibraryButtonStyle: ButtonStyle {
  enum Emphasis { case primary, control, quiet, selected, segment }

  var emphasis: Emphasis = .control
  var height: CGFloat = 28
  var padding: CGFloat = 9
  var cornerRadius: CGFloat = LibraryStyle.corner

  func makeBody(configuration: Configuration) -> some View {
    LibraryButtonFace(configuration: configuration, emphasis: emphasis, height: height, padding: padding,
      cornerRadius: cornerRadius)
  }
}

private struct LibraryButtonFace: View {
  @Environment(\.isEnabled) private var enabled
  @Environment(\.colorSchemeContrast) private var contrast
  @State private var hovered = false
  let configuration: ButtonStyleConfiguration
  let emphasis: LibraryButtonStyle.Emphasis
  let height: CGFloat
  let padding: CGFloat
  let cornerRadius: CGFloat

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius)
    configuration.label
      .font(.subheadline.weight(.medium))
      .foregroundStyle(foreground)
      .padding(.horizontal, padding)
      .frame(minWidth: height, minHeight: height)
      .background {
        shape.fill(background)
        shape.fill(interaction)
      }
      .overlay(shape.strokeBorder(outline).allowsHitTesting(false))
      .contentShape(shape)
      .onHover { hovered = $0 }
      .onDisappear { hovered = false }
  }

  private var foreground: Color {
    if !enabled { return Color(white: contrast == .increased ? 0.69 : 0.55) }
    if contrast == .increased && emphasis != .primary { return .white }
    return switch emphasis {
    case .primary: LibraryStyle.canvas
    case .selected: LibraryStyle.accent
    case .quiet: hovered || configuration.isPressed ? LibraryStyle.text : LibraryStyle.muted
    case .control, .segment: LibraryStyle.text
    }
  }

  private var interaction: Color {
    guard enabled && (hovered || configuration.isPressed) else { return .clear }
    if emphasis == .primary {
      return configuration.isPressed ? .black.opacity(0.12) : .white.opacity(0.16)
    }
    return .white.opacity(configuration.isPressed ? 0.12 : 0.07)
  }

  private var outline: Color {
    if emphasis == .segment { return .clear }
    if contrast == .increased && enabled && (emphasis != .quiet || hovered || configuration.isPressed) {
      return .white.opacity(0.50)
    }
    return enabled && emphasis == .control ? LibraryStyle.stroke : .clear
  }

  private var background: Color {
    if !enabled { return emphasis == .quiet ? .clear : .white.opacity(0.035) }
    return switch emphasis {
    case .primary: LibraryStyle.accent
    case .selected: LibraryStyle.selection
    case .quiet, .segment: .clear
    case .control: LibraryStyle.card
    }
  }
}

extension View {
  /// Track the entire button, including the padding around the symbol.
  func libraryMenuButton(height: CGFloat, padding: CGFloat = 0) -> some View {
    menuStyle(.button).menuIndicator(.hidden)
      .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: height, padding: padding))
      .fixedSize()
  }

  func libraryField(focused: Bool, fill: Color = LibraryStyle.well) -> some View {
    let shape = RoundedRectangle(cornerRadius: LibraryStyle.corner)
    return self
      .background(fill, in: shape)
      .overlay(shape.strokeBorder(focused ? LibraryStyle.accent.opacity(0.70) : LibraryStyle.stroke)
        .allowsHitTesting(false))
  }
}

struct LibraryEmptyState: View {
  struct Action {
    let title: String
    let perform: @MainActor () -> Void

    init(_ title: String, perform: @escaping @MainActor () -> Void) {
      self.title = title
      self.perform = perform
    }
  }

  let title: String
  let symbol: String
  var detail: String? = nil
  var action: Action?
  var secondaryAction: Action?

  /// Only for an unfiltered, empty "All" listing. Legacy links still take
  /// up slots, and a library with deleted items can offer recovery first.
  @MainActor static func emptyLibrary(
    model: WorkbenchModel, inWindow: Bool, manage: (@MainActor () -> Void)?,
    recentlyDeleted: (@MainActor () -> Void)? = nil, guide: (@MainActor () -> Void)? = nil
  ) -> Self {
    let icon = inWindow ? "photo.on.rectangle" : WorkbenchSymbol.library.rawValue
    guard model.mayWrite else { return Self(title: "暂无可显示的素材", symbol: icon) }
    if model.remainingLibraryItems == 0, model.pendingImports == 0 {
      return Self(title: "本资料库已满", symbol: "externaldrive",
        detail: "\(model.items.count.formatted()) 条隐藏链接已占用全部名额",
        action: manage.map { Action("资料库管理…", perform: $0) })
    }
    let restore = model.deletedItems.isEmpty ? nil : recentlyDeleted.map {
      Action("最近删除 · \(model.deletedItems.count.formatted())", perform: $0)
    }
    let hidden = model.items.isEmpty || model.pendingImports > 0 ? nil : "\(model.items.count.formatted()) 条旧链接已隐藏"
    return Self(title: inWindow ? "把图片或视频拖到这里" : (hidden == nil ? "灵感库为空" : "暂无可显示的素材"),
      symbol: icon, detail: hidden,
      action: Action("导入素材…") { model.chooseFiles(revealShelf: !inWindow) },
      secondaryAction: restore ?? guide.map { Action("导入指南", perform: $0) })
  }

  var body: some View {
    VStack(spacing: 9) {
      Image(systemName: symbol)
        .font(.system(size: 21, weight: .medium))
        .foregroundStyle(LibraryStyle.muted)
        .frame(width: 48, height: 48)
        .background(LibraryStyle.card, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityHidden(true)
      Text(title).font(.headline).foregroundStyle(LibraryStyle.text)
      if let detail {
        Text(detail).font(.callout).foregroundStyle(LibraryStyle.muted)
      }
      if let action {
        HStack(spacing: 6) {
          Button(action.title, action: action.perform)
            .buttonStyle(LibraryButtonStyle(emphasis: .selected, height: 28))
          if let secondaryAction {
            Button(secondaryAction.title, action: secondaryAction.perform)
              .buttonStyle(LibraryButtonStyle(emphasis: .quiet, height: 28))
          }
        }
        .padding(.top, 3)
      }
    }
    .multilineTextAlignment(.center)
    .padding(16)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
