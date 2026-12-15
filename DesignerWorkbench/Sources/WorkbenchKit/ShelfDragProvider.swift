import AppKit
import IslandCore
import UniformTypeIdentifiers

/// Offers a COPY representation, never an open-in-place URL to a shelf-owned file.
/// Foundation copies it into a system temporary file before the consumer's load callback.
enum ShelfDragProvider {
  static func make(file: URL, title: String) -> NSItemProvider {
    let provider = NSItemProvider()
    provider.suggestedName = title
    let type = UTType(filenameExtension: file.pathExtension) ?? .data
    provider.registerFileRepresentation(
      forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all
    ) { completion in
      let fresh = URL(fileURLWithPath: file.path)
      guard file.isFileURL, let size = try? LocalStateIO.regularFileSize(fresh),
        size <= ShelfLimits.library.maxFileBytes,
        (try? fresh.resourceValues(forKeys: [.isAliasFileKey]))?.isAliasFile != true
      else {
        completion(nil, false, CocoaError(.fileNoSuchFile))
        return nil
      }
      completion(file, false, nil)
      return nil
    }
    return provider
  }
}
