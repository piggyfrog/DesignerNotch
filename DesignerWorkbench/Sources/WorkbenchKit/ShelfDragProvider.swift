import AppKit
import IslandCore
import UniformTypeIdentifiers

/// Offers a COPY representation, never an open-in-place URL to a shelf-owned file.
/// Foundation copies it into a system temporary file before the consumer's load callback.
enum ShelfDragProvider {
  static func make(item: ShelfItem, file: URL, pipeline: OnlineImagePipeline) -> NSItemProvider {
    guard let original = item.onlineImage, let link = item.originalImageURL
    else { return make(file: file, title: item.title) }
    let provider = NSItemProvider()
    provider.suggestedName = item.title
    let type = UTType(filenameExtension: original.fileExtension) ?? .image
    provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) {
      completion in
      let callback = DragCompletion(completion)
      let task = Task {
        do {
          let data = try await pipeline.originalData(original, at: link)
          let dir = try OnlineImagePipeline.workspace()
          defer { try? FileManager.default.removeItem(at: dir) }
          let url = dir.appendingPathComponent("original." + original.fileExtension)
          try LocalStateIO.writeAtomic(data, to: url, maxBytes: original.bytes)
          callback.call(url, false, nil)
        } catch { callback.call(nil, false, error) }
      }
      let progress = Progress(totalUnitCount: 1)
      progress.cancellationHandler = { task.cancel() }
      return progress
    }
    return provider
  }

  private final class DragCompletion: @unchecked Sendable {
    let call: (URL?, Bool, Error?) -> Void
    init(_ call: @escaping (URL?, Bool, Error?) -> Void) { self.call = call }
  }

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
