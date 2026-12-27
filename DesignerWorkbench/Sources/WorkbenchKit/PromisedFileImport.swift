import AppKit
import IslandCore
import SwiftUI
import UniformTypeIdentifiers

/// File promises use a drag pasteboard, not the user's copy-and-paste clipboard.
@MainActor enum PromisedFileImport {
  static func canRead(_ board: NSPasteboard) -> Bool {
    guard board.availableType(from: [.init(PinnedImageDrag.typeIdentifier)]) == nil else {
      return false
    }
    return board.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil)
  }
  // Must be called synchronously inside the native performDragOperation callback.
  static func accept(
    _ board: NSPasteboard, model: WorkbenchModel, pinImages: Bool = false, imagesOnly: Bool = false
  ) -> Bool {
    guard model.mayWrite, canRead(board),
      let receivers = board.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil)
        as? [NSFilePromiseReceiver],
      !receivers.isEmpty
    else { return false }
    let counts = receivers.map { max(1, max($0.fileNames.count, $0.fileTypes.count)) }
    let limit = WorkbenchModel.importBatchLimit
    let total = counts.count <= limit && counts.allSatisfy({ $0 <= limit }) ? counts.reduce(0, +) : limit + 1
    if let reason = model.importLimitReason(count: total) {
      model.error = reason
      return false
    }
    let generation = model.beginImports(count: total)
    let browserMetadata: BrowserDropMetadata? = if receivers.count == 1, counts.first == 1 {
      BrowserDropMetadata(
        link: board.data(forType: .URL).flatMap { WorkbenchDropReceiver.decodedURL($0 as NSData) }
          .flatMap(ShelfImageOrigin.webURL),
        image: board.data(forType: .html).flatMap(BrowserImageDrop.source))
    } else { nil }
    for (receiver, count) in zip(receivers, counts) {
      do {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
          "designer-island-promise-" + UUID().uuidString)
        try LocalStateIO.ensureDirectory(folder, create: true)
        let batch = PromisedFileBatch(
          folder: folder, model: model, generation: generation, expected: count,
          pinImages: pinImages, imagesOnly: imagesOnly, browserMetadata: browserMetadata)
        receiver.receivePromisedFiles(
          atDestination: folder, options: [:], operationQueue: batch.queue
        ) { file, error in
          let failed = error != nil
          Task { @MainActor in batch.receive(file, failed: failed) }
        }
      } catch {
        for _ in 0..<count {
          model.completeImport(generation) { model.error = "无法接收文件。请通过「导入文件」添加。" }
        }
      }
    }
    return true
  }
}

@MainActor final class PromisedFileBatch {
  let id = UUID()
  let queue: OperationQueue
  private let folder: URL
  private weak var model: WorkbenchModel?
  private let generation: UUID
  private var remaining: Int
  private var seen = Set<URL>()
  private var finished = false
  private let pinImages: Bool
  private let imagesOnly: Bool
  private let browserMetadata: BrowserDropMetadata?
  private var deadline: Task<Void, Never>?
  init(
    folder: URL, model: WorkbenchModel, generation: UUID, expected: Int, timeout: TimeInterval = 60,
    pinImages: Bool = false, imagesOnly: Bool = false, browserMetadata: BrowserDropMetadata? = nil
  ) {
    self.folder = folder
    self.model = model
    self.generation = generation
    remaining = expected
    self.pinImages = pinImages
    self.imagesOnly = imagesOnly
    self.browserMetadata = browserMetadata
    queue = OperationQueue()
    queue.name = "designer-island.file-promises"
    queue.maxConcurrentOperationCount = 2
    // Retain the batch for a bounded lifetime even if a source never calls its completion.
    deadline = Task { @MainActor [self] in
      do { try await Task.sleep(for: .seconds(timeout)) } catch { return }
      expire()
    }
    model.trackPromise(self)
  }
  func receive(_ file: URL, failed: Bool) {
    guard !finished else {
      // A slow source may recreate its old staging folder after timeout/clear. Only clean our batch.
      try? FileManager.default.removeItem(at: folder)
      return
    }
    guard seen.insert(file.standardizedFileURL).inserted else { return }
    remaining -= 1
    if failed, let image = browserMetadata?.downloadableImage {
      model?.saveDroppedWebImage(image, fallback: imagesOnly ? nil : browserMetadata?.link,
        pinImages: pinImages, generation: generation)
      if remaining <= 0 { finish() }
      return
    }
    model?.completeImport(generation) { [self] in
      guard !failed, owns(file), (try? LocalStateIO.regularFileSize(file)) != nil else {
        model?.error = "无法读取拖入的文件。"
        return
      }
      if imagesOnly && !ThumbnailLoader.supportedExtensions.contains(file.pathExtension.lowercased()) {
        model?.error = "图钉栏仅支持图片。"
        return
      }
      if model?.importDroppedFile(file, pinImage: pinImages,
        sourceURL: browserMetadata?.link ?? browserMetadata?.image, originalImageURL: browserMetadata?.image) == true {
        if !pinImages, model?.imageSaveReceipt == nil { model?.shelfNotice = "文件已导入。" }
      } else {
        _ = model?.retainFailedTransfer(file)
      }
    }
    if remaining <= 0 { finish() }
  }
  private func owns(_ file: URL) -> Bool {
    guard file.isFileURL else { return false }
    let canonicalFolder = folder.resolvingSymlinksInPath().standardizedFileURL
    let parent = file.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
    return parent.pathComponents.starts(with: canonicalFolder.pathComponents)
      && file.standardizedFileURL != canonicalFolder
  }
  func expire() {
    guard !finished else { return }
    for _ in 0..<max(0, remaining) {
      model?.completeImport(generation) { [weak model] in model?.error = "导入超时。请重试。" }
    }
    finish()
  }
  func cancel() { finish() }
  private func finish() {
    guard !finished else { return }
    finished = true
    model?.untrackPromise(id)
    deadline?.cancel()
    deadline = nil
    // Only the freshly created application-owned batch directory is removed.
    try? FileManager.default.removeItem(at: folder)
  }
}

/// Adapts the explicit drag pasteboard to the workbench's import pipeline.
@MainActor public enum NativeWorkbenchDrop {
  private static let imageFileTypes: [NSPasteboard.PasteboardType] = {
    let formats = ThumbnailLoader.supportedExtensions.compactMap {
      UTType(filenameExtension: $0)?.identifier
    } + [UTType.image.identifier]
    let promises = NSFilePromiseReceiver.readableDraggedTypes
    return Array(Set((formats + promises).map { NSPasteboard.PasteboardType($0) } + [.fileURL]))
  }()

  // Chrome uses this flavor instead of public.html when it also exposes image bytes.
  private static let chromiumImageHTML = NSPasteboard.PasteboardType("org.chromium.image-html")
  private static let libraryType = NSPasteboard.PasteboardType(InspirationFolders.dragType)
  static let imageTypes: [NSPasteboard.PasteboardType] = imageFileTypes + [.URL, .html, chromiumImageHTML, libraryType]
  public static var types: [NSPasteboard.PasteboardType] { imageTypes + [.string] }

  fileprivate static func isLibraryDrag(_ board: NSPasteboard) -> Bool {
    board.availableType(from: [libraryType]) != nil
  }

  public static func canReceiveAtNotch(_ sender: any NSDraggingInfo, session: WorkbenchSession?) -> Bool {
    guard let session else { return false }
    if isLibraryDrag(sender.draggingPasteboard) {
      return canReceiveImage(sender, model: session.model)
    }
    return sender.draggingSource == nil && session.model.mayWrite && canRead(sender.draggingPasteboard)
  }

  public static func acceptAtNotch(_ sender: any NSDraggingInfo, session: WorkbenchSession) -> Bool {
    if isLibraryDrag(sender.draggingPasteboard) { return pinImage(sender, model: session.model) }
    guard canReceiveAtNotch(sender, session: session) else { return false }
    return accept(sender.draggingPasteboard, session: session, pinImages: true, chromeNotchTarget: true)
  }

  static func canReceiveImage(_ sender: any NSDraggingInfo, model: WorkbenchModel?) -> Bool {
    let board = sender.draggingPasteboard
    guard board.availableType(from: [.init(PinnedImageDrag.typeIdentifier)]) == nil else { return false }
    if isLibraryDrag(board) {
      return sender.draggingSource != nil && model?.libraryDragSource?.canPinDrag == true
    }
    guard model?.mayWrite == true else { return false }
    if PromisedFileImport.canRead(board)
      || board.availableType(from: imageFileTypes + [.html, chromiumImageHTML]) != nil {
      return true
    }
    return board.data(forType: .URL).flatMap { WorkbenchDropReceiver.decodedURL($0 as NSData) }
      .flatMap(BrowserImageDrop.directImageURL) != nil
  }

  static func pinImage(_ sender: any NSDraggingInfo, model: WorkbenchModel?) -> Bool {
    guard let model, canReceiveImage(sender, model: model) else { return false }
    if isLibraryDrag(sender.draggingPasteboard) {
      guard let items = sender.draggingPasteboard.pasteboardItems, items.count == 1,
        let ticket = items.first?.data(forType: libraryType) else { return false }
      return model.libraryDragSource?.pinDrag(ticket) == true
    }
    return accept(sender.draggingPasteboard, model: model, pinImages: true,
      imagesOnly: true, chromeNotchTarget: true)
  }

  public static func canRead(_ board: NSPasteboard) -> Bool {
    guard board.availableType(from: [.init(PinnedImageDrag.typeIdentifier), libraryType]) == nil else { return false }
    return PromisedFileImport.canRead(board)
      || board.availableType(from: types) != nil
  }
  public static func accept(
    _ board: NSPasteboard, session: WorkbenchSession, pinImages: Bool, chromeNotchTarget: Bool = false
  ) -> Bool {
    accept(board, model: session.model, pinImages: pinImages, chromeNotchTarget: chromeNotchTarget)
  }

  private static func chromeNotchToken(_ board: NSPasteboard) -> UUID? {
    for type in [chromiumImageHTML, .html] where board.types?.contains(type) == true {
      if let data = board.data(forType: type), let token = ChromeNotchDrag.token(in: data) {
        return token
      }
      if let text = board.string(forType: type),
        let token = ChromeNotchDrag.token(in: Data(text.utf8.prefix(BrowserImageDrop.htmlLimit))) {
        return token
      }
    }
    return nil
  }

  private static func accept(
    _ board: NSPasteboard, model: WorkbenchModel, pinImages: Bool, imagesOnly: Bool = false,
    chromeNotchTarget: Bool = false
  ) -> Bool {
    guard !isLibraryDrag(board) else { return false }
    WorkbenchInteractionLog.record("external-drop native pin=\(pinImages) strip=\(imagesOnly)")
    if chromeNotchTarget, canRead(board), let token = chromeNotchToken(board) {
      guard model.mayWrite else { return false }
      do {
        try ChromeNotchDrag(root: model.root).claim(token)
        return true
      } catch {
        model.error = error.localizedDescription
        return false
      }
    }
    if PromisedFileImport.canRead(board) {
      return PromisedFileImport.accept(board, model: model, pinImages: pinImages, imagesOnly: imagesOnly)
    }
    guard canRead(board), let items = board.pasteboardItems, !items.isEmpty else { return false }
    guard items.count <= WorkbenchModel.importBatchLimit else {
      model.error = model.importLimitReason(count: items.count)
      return false
    }
    // A Finder file URL is stable beyond this callback. A browser pasteboard
    // may include temporary files, HTML or promised data. Leave it intact.
    if items.allSatisfy({ $0.types.contains(.fileURL) && $0.availableType(from: [.html, chromiumImageHTML]) == nil }) {
      guard model.mayWrite, model.store != nil else { model.error = "灵感库不可写。"; return false }
      if let reason = model.importLimitReason(count: items.count) { model.error = reason; return false }
      let urls = items.compactMap { item -> URL? in
        guard let data = item.data(forType: .fileURL),
          let url = WorkbenchDropReceiver.decodedURL(data as NSData), url.isFileURL,
          url.host?.isEmpty != false || url.host == "localhost",
          !imagesOnly || ThumbnailLoader.supportedExtensions.contains(url.pathExtension.lowercased())
        else { return nil }
        return url
      }
      if urls.count == items.count {
        model.selectedFiles.enqueue(urls, model: model, revealShelf: pinImages, source: .drop(pinImages: pinImages))
        return true
      }
    }
    let hasImageFile = items.contains { $0.availableType(from: imageFileTypes) != nil }
    var providers: [NSItemProvider] = []
    for item in items {
      if imagesOnly && hasImageFile && item.availableType(from: imageFileTypes + [.html]) == nil {
        continue
      }
      let provider = NSItemProvider()
      for type in item.types {
        let identifier = type == .string ? UTType.utf8PlainText.identifier : type.rawValue
        guard let uniform = UTType(identifier),
          uniform.conforms(to: .image) || uniform.conforms(to: .url) || uniform.conforms(to: .html)
            || (!imagesOnly && uniform.conforms(to: .plainText)),
          let data = item.data(forType: type),
          data.count <= (uniform.conforms(to: .html) ? BrowserImageDrop.htmlLimit : 100_000_000)
        else { continue }
        provider.registerDataRepresentation(forTypeIdentifier: identifier, visibility: .all) { completion in
          completion(data, nil)
          return nil
        }
      }
      if !provider.registeredTypeIdentifiers.isEmpty { providers.append(provider) }
    }
    return WorkbenchDropReceiver.accept(
      providers, model: model, pinImages: pinImages, imagesOnly: imagesOnly)
  }
}

/// Receive the original pasteboard here. A second SwiftUI image target inside
/// this view would turn Finder URLs into temporary image copies and lose names,
/// ordering, video files and browser metadata before the importer sees them.
@MainActor public final class PromiseAwareHostingView<Content: View>: NSHostingView<Content> {
  public weak var workbenchSession: WorkbenchSession?
  public var didAcceptPromise: (() -> Void)?
  public var didEnterExternalDrag: (() -> Void)?
  public var pinsDroppedImages = false
  public var acceptsChromeNotchDrag = false

  public override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    registerForDraggedTypes(Array(Set(registeredDraggedTypes + NativeWorkbenchDrop.types)))
    if window == nil { highlightLibrary(false) }
  }

  private func highlightLibrary(_ active: Bool) {
    guard !pinsDroppedImages, let model = workbenchSession?.model, model.libraryDropTargeted != active else { return }
    model.libraryDropTargeted = active
  }

  private func allowsDrop(_ sender: any NSDraggingInfo) -> Bool {
    if pinsDroppedImages { return NativeWorkbenchDrop.canReceiveAtNotch(sender, session: workbenchSession) }
    // The window itself must never re-import a library item. Individual folder
    // rows and pin tiles register their own more specific destinations.
    return sender.draggingSource == nil && workbenchSession?.model.mayWrite == true
      && NativeWorkbenchDrop.canRead(sender.draggingPasteboard)
  }

  public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    let accepted = allowsDrop(sender)
    highlightLibrary(accepted)
    if accepted { didEnterExternalDrag?() }
    return accepted ? .copy : []
  }
  public override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    let accepted = allowsDrop(sender)
    highlightLibrary(accepted)
    return accepted ? .copy : []
  }
  public override func draggingExited(_ sender: (any NSDraggingInfo)?) { highlightLibrary(false) }
  public override func draggingEnded(_ sender: any NSDraggingInfo) { highlightLibrary(false) }
  public override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    let accepted = allowsDrop(sender)
    if !accepted { highlightLibrary(false) }
    return accepted
  }
  public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    highlightLibrary(false)
    guard let session = workbenchSession, allowsDrop(sender) else { return false }
    let accepted = NativeWorkbenchDrop.isLibraryDrag(sender.draggingPasteboard)
      ? NativeWorkbenchDrop.pinImage(sender, model: session.model)
      : NativeWorkbenchDrop.accept(sender.draggingPasteboard, session: session,
        pinImages: pinsDroppedImages, chromeNotchTarget: acceptsChromeNotchDrag)
    if accepted || session.model.error != nil { didAcceptPromise?() }
    return accepted
  }
}
