import Foundation

final class ImportCancellation: @unchecked Sendable {
  private let lock = NSLock()
  private var cancelled = false
  var isCancelled: Bool { lock.withLock { cancelled } }
  func cancel() { lock.withLock { cancelled = true } }
}

enum ImageTransferStage {
  // The provider file is ephemeral: copy while its callback is alive, on at most two callbacks.
  static let slots = DispatchSemaphore(value: 2)
  static func acquire(_ cancellation: ImportCancellation, slots: DispatchSemaphore = Self.slots)
    -> Bool
  {
    while !cancellation.isCancelled {
      if slots.wait(timeout: .now() + 0.1) == .success {
        if !cancellation.isCancelled { return true }
        slots.signal()
        return false
      }
    }
    return false
  }
}
