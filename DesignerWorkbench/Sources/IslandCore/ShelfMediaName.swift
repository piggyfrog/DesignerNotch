import Foundation
import UniformTypeIdentifiers

/// Editing a library title is independent of the generated-name heuristics.
/// A title can include project numbers, dots, emoji and internal whitespace.
public struct ShelfMediaName: Sendable {
  public enum Problem: LocalizedError, Equatable {
    case empty, invalid, extensionChange(String), tooLong(Int), tooManyBytes

    public var errorDescription: String? {
      switch self {
      case .empty: "请输入名称。"
      case .invalid: "名称不能以点开头，也不能包含路径分隔符、换行或控制字符。"
      case .extensionChange(let suffix): "格式保持为 \(suffix)。要更改格式，请右键选择「转换格式」。"
      case .tooLong(let limit): "名称最多可用 \(limit) 个字符，不含扩展名。"
      case .tooManyBytes: "名称过长，请缩短后再保存。"
      }
    }
  }

  public let stem: String
  public let suffix: String
  public let originalStem: String?
  public let isVideo: Bool
  public var limit: Int { 160 - suffix.count }

  public init?(_ item: ShelfItem) {
    guard let filename = item.filename, item.text == nil else { return nil }
    // Online images keep a thumbnail locally, sometimes in a different format.
    let ext = item.onlineImage?.fileExtension ?? (filename as NSString).pathExtension
    let type = ext.lowercased()
    guard !ext.isEmpty, ext.utf8.count <= 16 else { return nil }
    if ImageContentTitle.imageExtensions.contains(type) { isVideo = false }
    else if ["mov", "mp4", "m4v"].contains(type) || UTType(filenameExtension: type)?.conforms(to: .movie) == true {
      isVideo = true
    } else { return nil }

    let ending = (item.title as NSString).pathExtension
    suffix = "." + (ending.lowercased() == type ? ending : ext)
    stem = Self.withoutMediaExtension(item.title)
    let source = isVideo ? item.originalVideoTitle : item.originalImageTitle
    originalStem = source.map(Self.withoutMediaExtension)
  }

  private static func withoutMediaExtension(_ title: String) -> String {
    let ext = (title as NSString).pathExtension.lowercased()
    guard isMediaExtension(ext) else { return title }
    return String(title.dropLast(ext.count + 1))
  }

  private static func isMediaExtension(_ ext: String) -> Bool {
    !ext.isEmpty && ext.utf8.count <= 16 &&
      (ImageContentTitle.imageExtensions.contains(ext) || ImageContentTitle.isVideoExtension(ext))
  }

  public func title(for draft: String) throws -> String {
    guard draft.utf8.count <= 4096 else { throw Problem.tooManyBytes }
    var name = draft.trimmingCharacters(in: .whitespaces)
    guard !name.unicodeScalars.contains(where: { scalar in
      scalar.properties.generalCategory == .control || CharacterSet.newlines.contains(scalar)
        || "/\\:".unicodeScalars.contains(scalar) || (0x202A...0x202E).contains(scalar.value)
        || (0x2066...0x2069).contains(scalar.value)
    }) else { throw Problem.invalid }
    if name != stem && name != originalStem {
      // Accept a pasted full filename without adding the fixed extension twice.
      let ext = (name as NSString).pathExtension.lowercased()
      if Self.isMediaExtension(ext) {
        guard "." + ext == suffix.lowercased() else { throw Problem.extensionChange(suffix) }
        name = String(name.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
      }
    }
    guard !name.isEmpty else { throw Problem.empty }
    guard !name.hasPrefix(".") else { throw Problem.invalid }
    guard name.count <= limit else { throw Problem.tooLong(limit) }
    let title = name + suffix
    guard title.utf8.count <= 1024 else { throw Problem.tooManyBytes }
    return title
  }
}
