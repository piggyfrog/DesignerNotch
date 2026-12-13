import AppKit
import Foundation
import IslandCore

struct ChromeNativeFraming {
  // Equally bounded in both directions, below Chrome's response limit.
  static let maximumFrame = 384 * 1024

  static func read(from input: FileHandle) throws -> Data? {
    guard let prefix = try readExactly(4, from: input, allowingEOF: true) else { return nil }
    let length = prefix.enumerated().reduce(0) { size, byte in size | (Int(byte.element) << (8 * byte.offset)) }
    guard length > 0, length <= maximumFrame else { throw ChromeCaptureError.protocolError }
    return try readExactly(length, from: input, allowingEOF: false)
  }

  private static func readExactly(_ count: Int, from input: FileHandle, allowingEOF: Bool) throws -> Data? {
    var data = Data()
    while data.count < count {
      guard let part = try input.read(upToCount: count - data.count), !part.isEmpty else {
        if allowingEOF && data.isEmpty { return nil }
        throw ChromeCaptureError.protocolError
      }
      data.append(part)
    }
    return data
  }

  static func write(_ reply: ChromeCaptureReply, to output: FileHandle) throws {
    let bytes = try JSONEncoder().encode(reply)
    guard bytes.count <= maximumFrame else { throw ChromeCaptureError.protocolError }
    var length = UInt32(bytes.count).littleEndian
    try withUnsafeBytes(of: &length) { try output.write(contentsOf: Data($0)) }
    try output.write(contentsOf: bytes)
  }
}

@MainActor public enum DesignerNotchChromeHost {
  private struct Message: Decodable {
    enum Operation: String, Decodable { case begin, chunk, finish, url }
    let op: Operation
    let request: ChromeCaptureRequest?
    let data: String?
  }

  private final class Transfer {
    let job: ChromeCaptureJob
    let request: ChromeCaptureRequest
    let size: Int
    let handle: FileHandle
    var received = 0

    init(job: ChromeCaptureJob, request: ChromeCaptureRequest, size: Int) throws {
      self.job = job
      self.request = request
      self.size = size
      guard FileManager.default.createFile(atPath: job.payload.path, contents: nil,
        attributes: [.posixPermissions: 0o600])
      else { throw CocoaError(.fileWriteUnknown) }
      handle = try FileHandle(forWritingTo: job.payload)
    }

    func discard() {
      try? handle.close()
      try? FileManager.default.removeItem(at: job.directory)
    }
  }

  public static func run() async {
    let input = FileHandle.standardInput
    let output = FileHandle.standardOutput
    let arguments = CommandLine.arguments
    var transfer: Transfer?
    defer { transfer?.discard() }
    do {
      guard arguments.count > 1, arguments[1].range(of: "^chrome-extension://[a-p]{32}/?$",
        options: .regularExpression) != nil
      else { throw ChromeCaptureError.protocolError }
      let executable = URL(fileURLWithPath: arguments[0]).resolvingSymlinksInPath()
      let appURL = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      guard appURL.pathExtension == "app", let app = Bundle(url: appURL) else { throw ChromeCaptureError.appMissing }
      let inbox = ChromeCaptureInbox(root: WorkbenchSession.dataRoot(bundle: app))

      while let bytes = try ChromeNativeFraming.read(from: input) {
        do {
          let message = try JSONDecoder().decode(Message.self, from: bytes)
          var reply = ChromeCaptureReply(ok: true)
          switch message.op {
          case .begin:
            guard transfer == nil, let request = message.request, let size = request.byteCount, size > 0
            else { throw ChromeCaptureError.protocolError }
            guard size <= ChromeCaptureInbox.maximumBytes else { throw ChromeCaptureError.tooLarge }
            let job = try inbox.makeJob()
            do { transfer = try Transfer(job: job, request: request, size: size) }
            catch {
              try? FileManager.default.removeItem(at: job.directory)
              throw error
            }
          case .chunk:
            guard let transfer, let encoded = message.data,
              let decoded = Data(base64Encoded: encoded), !decoded.isEmpty,
              decoded.count <= ChromeCaptureInbox.chunkSize, decoded.count <= transfer.size - transfer.received
            else { throw ChromeCaptureError.protocolError }
            try transfer.handle.write(contentsOf: decoded)
            transfer.received += decoded.count
          case .finish:
            guard let completed = transfer, completed.received == completed.size
            else { throw ChromeCaptureError.protocolError }
            try completed.handle.close()
            try completed.job.publish(completed.request)
            transfer = nil
            reply = try await save(completed.job, appURL: appURL)
          case .url:
            guard transfer == nil, let request = message.request, request.byteCount == nil,
              request.source.flatMap(ShelfImageOrigin.webURL) != nil
            else { throw ChromeCaptureError.unsupported }
            let job = try inbox.makeJob()
            do { try job.publish(request) } catch {
              try? FileManager.default.removeItem(at: job.directory)
              throw error
            }
            reply = try await save(job, appURL: appURL)
          }
          try ChromeNativeFraming.write(reply, to: output)
        } catch {
          transfer?.discard()
          transfer = nil
          try ChromeNativeFraming.write(.failure(error), to: output)
        }
      }
    } catch {
      try? ChromeNativeFraming.write(.failure(error), to: output)
    }
  }

  private static func save(_ job: ChromeCaptureJob, appURL: URL) async throws -> ChromeCaptureReply {
    let workspace = NSWorkspace.shared
    if !workspace.runningApplications.contains(where: { $0.bundleURL?.resolvingSymlinksInPath() == appURL }) {
      let configuration = NSWorkspace.OpenConfiguration()
      configuration.activates = false
      if let dataRoot = ProcessInfo.processInfo.environment["DESIGNER_ISLAND_DATA_ROOT"] {
        configuration.environment = ["DESIGNER_ISLAND_DATA_ROOT": dataRoot]
      }
      do { _ = try await workspace.openApplication(at: appURL, configuration: configuration) }
      catch {
        try? FileManager.default.removeItem(at: job.directory)
        throw ChromeCaptureError.appMissing
      }
    }
    DistributedNotificationCenter.default().post(
      name: ChromeCaptureInbox.notification, object: nil, userInfo: nil)
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(115))
    while clock.now < deadline {
      if let reply = try job.reply() {
        try? FileManager.default.removeItem(at: job.directory)
        return reply
      }
      try await Task.sleep(for: .milliseconds(180))
    }
    throw ChromeCaptureError.timeout
  }
}
