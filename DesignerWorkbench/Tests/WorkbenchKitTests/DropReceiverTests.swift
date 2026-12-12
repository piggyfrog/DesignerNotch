import AppKit
import UniformTypeIdentifiers
import XCTest

@testable import WorkbenchKit

private final class URLDeliveryGate: @unchecked Sendable {
  private let lock = NSLock()
  private var callback: ((NSSecureCoding?, Error?) -> Void)?
  func hold(_ callback: @escaping (NSSecureCoding?, Error?) -> Void) {
    lock.withLock { self.callback = callback }
  }
  var ready: Bool { lock.withLock { callback != nil } }
  func finish() {
    let callback = lock.withLock { let saved = self.callback; self.callback = nil; return saved }
    callback?(URL(string: "https://example.com/late.png")! as NSURL, nil)
  }
}
final class DropReceiverTests: XCTestCase {
  @MainActor func waitForItem(_ model: WorkbenchModel) async throws {
    for _ in 0..<100 {
      if !model.items.isEmpty || model.error != nil { return }
      try await Task.sleep(for: .milliseconds(10))
    }
  }
  @MainActor func testDroppedFileIsCopiedAndOriginalRetained() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("original.txt")
    let data = Data("disposable file".utf8)
    try data.write(to: file)
    let model = WorkbenchModel(root: root.appendingPathComponent("app"))
    XCTAssertTrue(
      WorkbenchDropReceiver.accept([NSItemProvider(object: file as NSURL)], model: model))
    try await waitForItem(model)
    XCTAssertEqual(model.items.count, 1)
    XCTAssertNil(model.error)
    XCTAssertEqual(try Data(contentsOf: file), data)
    XCTAssertEqual(model.selectedTab, 1)
  }
  @MainActor func testDroppedProviderImageSurvivesProviderTemporaryFile() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let image = root.appendingPathComponent("image.png")
    try TestRaster.writePNG(to: image)
    let provider = NSItemProvider()
    provider.suggestedName = "Design image.png"
    provider.registerFileRepresentation(
      forTypeIdentifier: UTType.png.identifier, fileOptions: [], visibility: .all
    ) { completion in
      completion(image, false, nil)
      return nil
    }
    let model = WorkbenchModel(root: root.appendingPathComponent("app"))
    XCTAssertTrue(WorkbenchDropReceiver.accept([provider], model: model))
    try await waitForItem(model)
    XCTAssertEqual(model.items.first?.title, "Design image.png")
    let copy = try XCTUnwrap(model.items.first.flatMap { model.url(for: $0) })
    XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: image))
  }
  @MainActor func testDroppedURLIsStoredWithoutOpeningNetwork() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root)
    let url = URL(string: "https://example.com/design")!
    XCTAssertTrue(
      WorkbenchDropReceiver.accept([NSItemProvider(object: url as NSURL)], model: model))
    try await waitForItem(model)
    XCTAssertEqual(model.items.first?.text, url.absoluteString)
    XCTAssertTrue(model.shelfNotice?.contains("链接") == true)
  }
  @MainActor func testDroppedTextPreservesUnicode() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root)
    let value = "中文灵感 · local only"
    XCTAssertTrue(
      WorkbenchDropReceiver.accept([NSItemProvider(object: value as NSString)], model: model))
    try await waitForItem(model)
    XCTAssertEqual(model.items.first?.text, value)
  }

  @MainActor func testImageDataAndURLProviderImportsPixelsInsteadOfJustBookmark() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let original = root.appendingPathComponent("TEST-browser.png")
    try TestRaster.writePNG(to: original)
    let bytes = try Data(contentsOf: original)
    let provider = NSItemProvider(
      object: URL(string: "https://example.com/selected-image.png")! as NSURL)
    provider.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all)
    { completion in
      completion(bytes, nil)
      return nil
    }
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    XCTAssertTrue(WorkbenchDropReceiver.accept([provider], model: model))
    try await waitForItem(model)
    XCTAssertEqual(model.items.count, 1)
    let item = try XCTUnwrap(model.items.first)
    XCTAssertNil(item.text)
    XCTAssertNotNil(model.url(for: item))
    XCTAssertNil(model.error)
  }

  @MainActor func testFailedImageDeliverySavesOnlyAdvertisedWebLink() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root)
    model.shelfQuery = "unrelated filter"
    let link = URL(string: "https://example.com/TEST-page")!
    let provider = NSItemProvider(object: link as NSURL)
    provider.registerFileRepresentation(forTypeIdentifier: UTType.png.identifier,
      fileOptions: [], visibility: .all) { completion in
      completion(nil, false, CocoaError(.fileReadNoSuchFile)); return nil
    }
    XCTAssertTrue(WorkbenchDropReceiver.accept([provider], model: model))
    try await waitForItem(model)
    XCTAssertEqual(model.items.count, 1)
    XCTAssertEqual(model.items.first?.text, link.absoluteString)
    XCTAssertNil(model.items.first?.filename)
    XCTAssertTrue(model.shelfNotice?.contains("已保存链接") == true)
    XCTAssertEqual(model.shelfQuery, "")
    XCTAssertEqual(model.pendingImports, 0)
    XCTAssertTrue(model.pinnedImages.isEmpty)
    XCTAssertTrue(model.recoveryItems.isEmpty)
    XCTAssertNil(model.error)
  }

  @MainActor func testFailedImageRejectsNonWebFallback() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root)
    let provider = NSItemProvider()
    provider.registerDataRepresentation(forTypeIdentifier: UTType.url.identifier,
      visibility: .all) { completion in completion(Data("custom://TEST".utf8), nil); return nil }
    provider.registerFileRepresentation(forTypeIdentifier: UTType.png.identifier,
      fileOptions: [], visibility: .all) { completion in
      completion(nil, false, CocoaError(.fileReadNoSuchFile)); return nil
    }
    XCTAssertTrue(WorkbenchDropReceiver.accept([provider], model: model))
    try await waitForItem(model)
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertNotNil(model.error)
    XCTAssertEqual(model.pendingImports, 0)
  }

  func testURLMetadataIsBoundedBeforeDecoding() {
    XCTAssertNil(WorkbenchDropReceiver.decodedURL(Data(repeating: 65, count: 16_385) as NSData))
    XCTAssertNil(WorkbenchDropReceiver.decodedURL(String(repeating: "a", count: 16_385) as NSString))
  }

  func testLinkedImageUsesImageSourceAndDecodesHTMLAttributes() {
    let markup = """
      <a data-example="<img src='https://example.invalid/embedded'>" href="https://example.invalid/page">
        <IMG alt="Reference > caption" SRC="//cdn.example.invalid/image?id=4&amp;size=large">
      </a>
      """
    XCTAssertEqual(BrowserImageDrop.source(in: Data(markup.utf8))?.absoluteString,
      "https://cdn.example.invalid/image?id=4&size=large")
  }

  func testImageSourceRejectsNonWebAndAmbiguousHTML() {
    for markup in [
      "<a href='https://example.invalid/page'><img src='blob:https://example.invalid/image'></a>",
      "<a href='https://example.invalid/page'><img src='/relative.png'></a>",
      "<img src='https://example.invalid/a'><img src='https://example.invalid/b'>",
      "<!-- <img src='https://example.invalid/comment'> --><script><img src='https://example.invalid/js'></script>"
    ] {
      XCTAssertNil(BrowserImageDrop.source(in: Data(markup.utf8)))
    }
    let withBase = "<base href='https://example.invalid/sub/'><img src='photo.png'>"
    XCTAssertEqual(BrowserImageDrop.source(in: Data(withBase.utf8))?.absoluteString,
      "https://example.invalid/sub/photo.png")
  }

  @MainActor func testCancelledFallbackCannotRecreateClearedMaterial() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root)
    let gate = URLDeliveryGate()
    let provider = NSItemProvider()
    provider.registerItem(forTypeIdentifier: UTType.url.identifier) { done, _, _ in
      if let done { gate.hold(done) }
    }
    provider.registerFileRepresentation(forTypeIdentifier: UTType.png.identifier,
      fileOptions: [], visibility: .all) { completion in
      completion(nil, false, CocoaError(.fileReadNoSuchFile)); return nil
    }
    XCTAssertTrue(WorkbenchDropReceiver.accept([provider], model: model))
    for _ in 0..<100 {
      if gate.ready { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertTrue(gate.ready)
    model.clear()
    XCTAssertTrue(model.addText("TEST new idea"))
    gate.finish()
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(model.items.map(\.text), ["TEST new idea"])
    XCTAssertEqual(model.pendingImports, 0)
    XCTAssertNil(model.error)
  }

}
