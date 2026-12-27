import Foundation
import XCTest

@testable import WorkbenchKit

@MainActor final class ChromeCaptureTests: XCTestCase {
  func testColdStartCollectionMarksBackgroundLaunchAndRetainsOnlyTheIsolatedRoot() {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
    let configuration = DesignerNotchChromeHost.launchConfiguration(environment: [
      "DESIGNER_ISLAND_DATA_ROOT": root, "UNRELATED_TEST_VALUE": "ignored"
    ])
    XCTAssertFalse(configuration.activates)
    XCTAssertEqual(configuration.arguments, [DesignerNotchChromeHost.captureLaunchArgument])
    XCTAssertEqual(configuration.environment, ["DESIGNER_ISLAND_DATA_ROOT": root])
    XCTAssertFalse(DesignerNotchChromeHost.launchConfiguration(environment: [:]).activates)
  }

  func testFramingRoundTripAndRejectsOversizePrefix() throws {
    let pipe = Pipe()
    try ChromeNativeFraming.write(.init(ok: true, title: "网页收藏"), to: pipe.fileHandleForWriting)
    try pipe.fileHandleForWriting.close()
    let record = try XCTUnwrap(ChromeNativeFraming.read(from: pipe.fileHandleForReading))
    XCTAssertEqual(try JSONDecoder().decode(ChromeCaptureReply.self, from: record).title, "网页收藏")
    XCTAssertNil(try ChromeNativeFraming.read(from: pipe.fileHandleForReading))

    let bad = Pipe()
    try bad.fileHandleForWriting.write(contentsOf: Data([255, 255, 255, 255]))
    try bad.fileHandleForWriting.close()
    XCTAssertThrowsError(try ChromeNativeFraming.read(from: bad.fileHandleForReading))
  }

  func testBrowserBytesAreValidatedAndSavedOnceWithSource() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root)
    let inbox = ChromeCaptureInbox(root: root)
    let job = try inbox.makeJob()
    try TestRaster.writePNG(to: job.payload)
    let data = try Data(contentsOf: job.payload)
    let page = try XCTUnwrap(URL(string: "https://example.invalid/reference"))
    try job.publish(.init(kind: .image, title: "色彩图形参考", source: URL(string: "https://cdn.example.org/a.png"), referer: page,
      mime: "image/png", byteCount: data.count))
    let importer = ChromeCaptureImport(model: model)
    importer.start()
    defer { importer.stop() }
    let received = try await receipt(job)
    XCTAssertTrue(received.ok, received.error ?? "")
    let stored = try XCTUnwrap(model.items.first)
    XCTAssertEqual(stored.sourceURL, page)
    XCTAssertEqual(stored.originalImageURL?.absoluteString, "https://cdn.example.org/a.png")
    XCTAssertNil(stored.onlineImage)
    XCTAssertEqual(stored.title, "色彩图形参考.png")
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(model.url(for: stored))), data)
    XCTAssertNil(try job.nextRequest())
    XCTAssertEqual(model.items.count, 1)
  }

  func testBrowserRejectsNonImagePayloadBeforeImport() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root)
    let job = try ChromeCaptureInbox(root: root).makeJob()
    let data = Data("<html>not an image</html>".utf8)
    try data.write(to: job.payload)
    try job.publish(.init(kind: .image, title: "样例", source: nil, referer: nil,
      mime: "image/png", byteCount: data.count))
    let importer = ChromeCaptureImport(model: model)
    importer.start()
    defer { importer.stop() }
    let rejected = try await receipt(job)
    XCTAssertFalse(rejected.ok)
    XCTAssertTrue(model.items.isEmpty)
  }

  func testBrowserFolderAndManualTagsStayWithSavedImage() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root)
    let folders = InspirationFolders(model: model)
    let selected = try folders.save(name: "配色参考", description: "颜色搭配")
    let prompts = ImagePromptCoordinator(model: model, root: root.appendingPathComponent("LocalModels"),
      writeAccess: { true })
    let inbox = ChromeCaptureInbox(root: root)
    let job = try inbox.makeJob()
    try TestRaster.writePNG(to: job.payload)
    let bytes = try Data(contentsOf: job.payload)
    let choices = try InspirationFolders.chromeChoices(root: root)
    XCTAssertEqual(choices.map(\.id), [selected.id])
    try job.publish(.init(kind: .image, title: "参考图", source: nil, referer: nil,
      mime: "image/png", byteCount: bytes.count, folderID: selected.id, tags: ["平面", "配色"],
      pinAfterNotchDrop: true))
    let importer = ChromeCaptureImport(model: model, folders: folders, prompts: prompts)
    importer.start()
    defer { importer.stop(); prompts.shutdown() }
    let reply = try await receipt(job)
    XCTAssertTrue(reply.ok, reply.error ?? "")
    XCTAssertNil(reply.warning)
    let item = try XCTUnwrap(model.items.first)
    XCTAssertEqual(folders.folderID(for: item.id), selected.id)
    XCTAssertEqual(prompts.imageTags[item.id], ["平面", "配色"])
    XCTAssertTrue(model.isPinned(item.id))
    XCTAssertEqual(InspirationFolders(model: model).folderID(for: item.id), selected.id)
  }

  private func receipt(_ job: ChromeCaptureJob) async throws -> ChromeCaptureReply {
    for _ in 0..<100 {
      if let received = try job.reply() { return received }
      try await Task.sleep(for: .milliseconds(30))
    }
    throw ChromeCaptureError.timeout
  }
}
