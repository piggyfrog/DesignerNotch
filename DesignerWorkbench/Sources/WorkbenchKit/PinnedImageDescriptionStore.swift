import Foundation
import IslandCore
import PromptInferenceProtocol

/// Stores descriptions separately from image files, shelf names and pin order.
@MainActor final class PinnedImageDescriptionStore {
  fileprivate struct Entry: Codable, Equatable {
    let text: String?
    let updated: Date
    var tags: [String]? = nil
    var description: String? = nil
    var title: String? = nil
  }

  struct Replacement {
    fileprivate let id: UUID
    fileprivate let previous: Entry?
    fileprivate let generated: Entry
    var changed: Bool { previous != generated }
  }

  // Tags live as long as their assets, including images no longer pinned.
  private static let recordLimit = 2 * ShelfLimits.library.maxItems
  private static let byteLimit = recordLimit * 10_240
  private let file: URL
  private let writeAccess: () -> Bool
  private var entries: [UUID: Entry] = [:]
  private var lastData: Data?
  private(set) var readable = true
  nonisolated static let maximumTags = 24
  nonisolated static let maximumDescriptionBytes = 2_700
  var legacyDescriptions: [UUID: String] {
    entries.compactMapValues { entry in
      guard let text = entry.text, Self.legacyTags(text) == nil else { return nil }
      return text
    }
  }
  func hasSearchMetadata(for id: UUID) -> Bool {
    guard readable, let entry = entries[id] else { return false }
    return Self.tags(entry)?.isEmpty == false && Self.description(entry)?.isEmpty == false
  }

  var tagsByImage: [UUID: [String]] { entries.compactMapValues(Self.tags) }
  func tags(for id: UUID) -> [String]? { entries[id].flatMap(Self.tags) }
  func description(for id: UUID) -> String? { entries[id].flatMap(Self.description) }
  var descriptionsByImage: [UUID: String] { entries.compactMapValues(Self.description) }
  var titlesByImage: [UUID: String] { entries.compactMapValues(\.title) }

  func savedImageTitle(for id: UUID) -> String? {
    guard let entry = entries[id] else { return nil }
    return entry.title ?? ImageContentTitle.fallback(description: Self.description(entry), tags: Self.tags(entry))
  }

  func savedVideoTitle(for id: UUID) -> String? {
    guard let entry = entries[id], Self.description(entry) != nil, Self.tags(entry) != nil else { return nil }
    return entry.title
  }

  init(root: URL, writeAccess: @escaping () -> Bool) {
    file = root.appendingPathComponent("pinned-image-descriptions.json")
    self.writeAccess = writeAccess
    do {
      try LocalStateIO.ensureDirectory(root, create: false)
      guard let data = try LocalStateIO.readIfPresent(file, maxBytes: Self.byteLimit) else {
        return
      }
      let loaded = try JSONDecoder().decode([UUID: Entry].self, from: data)
      guard loaded.count <= Self.recordLimit,
        loaded.values.allSatisfy({
          ($0.text != nil || $0.tags != nil || $0.description != nil || $0.title != nil)
            && ($0.text.map { Self.clean($0) == $0 } ?? true)
            && ($0.description.map { Self.cleanDescription($0) == $0 } ?? true)
            && ($0.title.map { ImageContentTitle.clean($0) == $0 } ?? true)
            && $0.updated.timeIntervalSinceReferenceDate.isFinite && Self.validTags($0.tags)
        })
      else { throw CocoaError(.fileReadCorruptFile) }
      lastData = data
      entries = loaded
    } catch {
      readable = false
    }
  }

  private static func clean(_ raw: String) -> String? {
    let words = raw.split { character in
      character.isWhitespace
        || character.unicodeScalars.contains {
          $0.properties.generalCategory == .control
        }
    }
    let text = words.joined(separator: " ")
    var result = String(text.prefix(80))
    while result.utf8.count > 512 { result.removeLast() }
    result = result.trimmingCharacters(in: .whitespacesAndNewlines)
    return result.isEmpty ? nil : result
  }

  static let labelSeparator = " · "
  nonisolated private static let labelCharacters = CharacterSet.alphanumerics.union(.nonBaseCharacters)
    .union(CharacterSet(charactersIn: " -–_+/&#"))
  private static let legacySentencePrefixes = [
    "这张图", "这幅图", "这是一", "这个图", "此图", "该图", "图中", "画面中", "画面里",
    "可见到", "可以看到", "背景是", "主体是", "左侧有", "右侧有", "中间有",
  ]
  private static let englishSentenceWords: Set<String> = [
    "a", "an", "the", "it", "this", "that", "there", "is", "are", "was", "were", "has", "have",
    "shows", "showing",
  ]

  private static func validTags(_ tags: [String]?) -> Bool {
    guard let tags else { return true }
    return tags.count <= maximumTags && Set(tags).count == tags.count && tags.allSatisfy(isCompactLabel)
  }

  static func manualTag(_ input: String) -> String? {
    let label = input.trimmingCharacters(in: .whitespacesAndNewlines)
    return isLegacyLabel(label) ? label : nil
  }

  nonisolated static func importedTag(_ input: String) -> String? {
    let label = input.trimmingCharacters(in: .whitespacesAndNewlines)
    return isCompactLabel(label) ? label : nil
  }

  /// External libraries keep their original metadata in the import receipt. Only values
  /// supported by the current editor are mapped into its editable fields.
  @discardableResult func mergeImported(tags: [String], description: String?, for id: UUID) throws
    -> (tags: [String]?, description: String?) {
    try checkWritable()
    guard Self.validTags(tags), description.map({ Self.cleanDescription($0) == $0 }) ?? true
    else { throw CocoaError(.coderInvalidValue) }
    var entry = entries[id] ?? Entry(text: nil, updated: Date())
    if Self.tags(entry) == nil { entry.tags = tags }
    if Self.description(entry) == nil { entry.description = description }
    if entries[id] != entry {
      var updated = entries
      updated[id] = entry
      try persist(updated)
    }
    return (Self.tags(entry), Self.description(entry))
  }

  nonisolated private static func isCompactLabel(_ label: String) -> Bool {
    let wordCount = label.split(separator: " ").count
    let lengthLimit = wordCount > 1 || label.unicodeScalars.allSatisfy(\.isASCII) ? 24 : 12
    return label == label.trimmingCharacters(in: .whitespaces) && (1...3).contains(wordCount)
      && label.count <= lengthLimit
      && label.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains)
      && label.unicodeScalars.allSatisfy(labelCharacters.contains)
  }

  private static func isLegacyLabel(_ label: String) -> Bool {
    guard isCompactLabel(label), !legacySentencePrefixes.contains(where: label.hasPrefix) else { return false }
    return label.lowercased().split(separator: " ").allSatisfy { !englishSentenceWords.contains(String($0)) }
  }

  private static func tags(_ entry: Entry) -> [String]? {
    entry.tags ?? entry.text.flatMap(legacyTags)
  }

  private static func description(_ entry: Entry) -> String? {
    entry.description ?? entry.text.flatMap { legacyTags($0) == nil ? $0 : nil }
  }

  enum DescriptionError: Error { case empty, tooLong, controlCharacter }

  nonisolated static func validateDescription(_ raw: String) -> Result<String, DescriptionError> {
    let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return .failure(.empty) }
    guard text.utf8.count <= maximumDescriptionBytes else { return .failure(.tooLong) }
    guard text.unicodeScalars.allSatisfy({
      $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control
    }) else { return .failure(.controlCharacter) }
    return .success(text)
  }

  nonisolated static func cleanDescription(_ raw: String) -> String? {
    try? validateDescription(raw).get()
  }

  private static func legacyTags(_ text: String) -> [String]? {
    if let known = PinnedImageTagRecipe.tags(from: text) { return known }
    // Older records used the same text field for hand-authored keywords and descriptions.
    guard text.count <= 48 else { return nil }
    let parts = text.components(separatedBy: CharacterSet(charactersIn: "·、，,；;"))
      .map { $0.trimmingCharacters(in: .whitespaces) }
    guard (1...4).contains(parts.count), parts.allSatisfy(isLegacyLabel) else { return nil }
    var seen = Set<String>()
    return parts.filter { seen.insert($0).inserted }
  }

  @discardableResult func merge(
    _ generated: [UUID: [String]], descriptions: [UUID: String] = [:], titles: [UUID: String] = [:],
    eligibleIDs: Set<UUID>, existingFiles: Set<UUID>?
  ) throws -> Set<UUID> {
    try checkWritable()
    var updated = entries
    if let existingFiles {
      updated = entries.filter { existingFiles.contains($0.key) }
    }
    var saved = Set<UUID>()
    for id in Set(generated.keys).union(descriptions.keys).union(titles.keys)
    where eligibleIDs.contains(id) && existingFiles?.contains(id) != false {
      var entry = updated[id] ?? Entry(text: nil, updated: Date())
      if let tags = generated[id], (!tags.isEmpty || descriptions[id] != nil),
        tags.count <= 6, Self.validTags(tags), Self.tags(entry) == nil {
        entry.tags = tags
      }
      if let description = descriptions[id].flatMap(Self.cleanDescription), Self.description(entry) == nil {
        entry.description = description
      }
      if entry.title == nil { entry.title = titles[id].flatMap(ImageContentTitle.clean) }
      guard (entry.tags != nil || entry.description != nil || entry.title != nil),
        entry != updated[id] else { continue }
      updated[id] = entry
      saved.insert(id)
    }
    try persist(updated)
    return saved
  }

  @discardableResult func replaceDescription(
    _ text: String, for id: UUID, expected: String?, suggestedTags: [String]? = nil
  ) throws -> Replacement {
    try checkWritable()
    guard entries[id].flatMap(Self.description) == expected else { throw CocoaError(.fileWriteFileExists) }
    guard let text = Self.cleanDescription(text) else { throw CocoaError(.coderInvalidValue) }
    var updated = entries
    var entry = updated[id] ?? Entry(text: nil, updated: Date())
    entry.description = text
    if let suggestedTags, suggestedTags.count <= 6, Self.validTags(suggestedTags), Self.tags(entry) == nil {
      entry.tags = suggestedTags
    }
    updated[id] = entry
    let change = Replacement(id: id, previous: entries[id], generated: entry)
    try persist(updated)
    return change
  }

  @discardableResult func replaceTags(_ tags: [String], for id: UUID, expected: [String]?) throws -> Replacement {
    try checkWritable()
    guard entries[id].flatMap(Self.tags) == expected else { throw CocoaError(.fileWriteFileExists) }
    guard Self.validTags(tags) else { throw CocoaError(.coderInvalidValue) }
    var updated = entries
    var entry = updated[id] ?? Entry(text: nil, updated: Date())
    entry.tags = tags
    updated[id] = entry
    let change = Replacement(id: id, previous: entries[id], generated: entry)
    try persist(updated)
    return change
  }

  @discardableResult func replaceGeneratedMetadata(
    tags: [String], description: String, title: String, for id: UUID,
    expectedTags: [String]?, expectedDescription: String?, applyTitle: () throws -> Void
  ) throws -> Replacement {
    try checkWritable()
    guard entries[id].flatMap(Self.tags) == expectedTags,
      entries[id].flatMap(Self.description) == expectedDescription
    else { throw CocoaError(.fileWriteFileExists) }
    guard tags.count <= 6, Self.validTags(tags),
      let description = Self.cleanDescription(description), let title = ImageContentTitle.clean(title)
    else { throw CocoaError(.coderInvalidValue) }
    var entry = entries[id] ?? Entry(text: nil, updated: Date())
    entry.tags = tags
    entry.description = description
    entry.title = title
    let change = Replacement(id: id, previous: entries[id], generated: entry)
    try apply(entry, to: id, applyTitle: applyTitle)
    return change
  }

  func matches(_ change: Replacement) -> Bool {
    entries[change.id] == change.generated
  }

  func undo(_ change: Replacement, restoreTitle: () throws -> Void) throws {
    try checkWritable()
    guard matches(change) else { throw CocoaError(.fileWriteFileExists) }
    try apply(change.previous, to: change.id, applyTitle: restoreTitle)
  }

  private func apply(_ entry: Entry?, to id: UUID, applyTitle: () throws -> Void) throws {
    let previous = entries
    var updated = entries
    updated[id] = entry
    try persist(updated)
    do {
      try applyTitle()
    } catch {
      // Shelf titles and generated metadata use different manifests. Restore the metadata
      // when the shelf title could not be saved.
      try persist(previous)
      throw error
    }
  }

  private func checkWritable() throws {
    guard readable, writeAccess() else { throw CocoaError(.fileWriteNoPermission) }
    guard try LocalStateIO.readIfPresent(file, maxBytes: Self.byteLimit) == lastData else {
      throw CocoaError(.fileWriteFileExists)
    }
  }

  private func persist(_ updated: [UUID: Entry]) throws {
    guard updated != entries else { return }
    guard updated.count <= Self.recordLimit else { throw CocoaError(.fileWriteOutOfSpace) }
    let data = try JSONEncoder().encode(updated)
    try LocalStateIO.writeAtomic(data, to: file, maxBytes: Self.byteLimit)
    lastData = data
    entries = updated
  }
}
