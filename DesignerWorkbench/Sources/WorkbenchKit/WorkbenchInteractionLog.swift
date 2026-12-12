import Foundation
import OSLog

/// Local diagnostic events only: no titles, paths, clipboard values or image contents.
public enum WorkbenchInteractionLog {
  private static let logger = Logger(subsystem: "io.github.piggyfrog.DesignerNotch", category: "interaction")
  public static func record(_ event: String) {
    logger.notice("\(event, privacy: .public)")
  }
}
