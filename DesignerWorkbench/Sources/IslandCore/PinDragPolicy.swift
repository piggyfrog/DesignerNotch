import CoreGraphics
import Foundation

public enum PinDragIntent: Sendable { case reference, exportCopy }
public struct PinDragTransaction: Equatable, Sendable {
  public let nonce: UUID
  public let itemID: UUID
  public let intent: PinDragIntent
  public init(itemID: UUID, intent: PinDragIntent) {
    self.nonce = UUID()
    self.itemID = itemID
    self.intent = intent
  }
  public var payload: Data { Data((nonce.uuidString + "|" + itemID.uuidString).utf8) }
  public func matches(_ data: Data) -> Bool { data.count <= 80 && data == payload }
}
public enum PinDropTarget: Equatable, Sendable {
  case pin(UUID)
  case trash
  case reference(CGPoint)
  case cancelled, externalCopy
}
public enum PinDropAction: Equatable, Sendable {
  case none
  case reorder(UUID, UUID)
  case unpin(UUID)
  case reference(UUID, CGPoint)
}
public enum PinDragPolicy {
  public static func action(
    transaction: PinDragTransaction?, payload: Data,
    pinnedIDs: Set<UUID>, target: PinDropTarget
  ) -> PinDropAction {
    guard let transaction, transaction.matches(payload), pinnedIDs.contains(transaction.itemID),
      transaction.intent == .reference
    else { return .none }
    switch target {
    case .pin(let target):
      return target != transaction.itemID && pinnedIDs.contains(target)
        ? .reorder(transaction.itemID, target) : .none
    case .trash: return .unpin(transaction.itemID)
    case .reference(let point):
      return point.x.isFinite && point.y.isFinite ? .reference(transaction.itemID, point) : .none
    case .cancelled, .externalCopy: return .none
    }
  }
}
