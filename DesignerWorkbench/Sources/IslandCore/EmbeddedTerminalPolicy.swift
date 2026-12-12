import Foundation

public struct EmbeddedShellLaunch: Equatable, Sendable {
  public let executable = "/bin/zsh"
  public let arguments = ["-f", "-i"]
  public let directory: String
  public let environment: [String]
  public init?(home: String, username: String, configurationDirectory: String) {
    guard home.hasPrefix("/"), configurationDirectory.hasPrefix("/"), !username.isEmpty,
      [home, username, configurationDirectory].allSatisfy({
        !$0.contains("\0") && !$0.contains("\n") && !$0.contains("\r")
      })
    else { return nil }
    directory = home
    environment = [
      "TERM=xterm-256color", "COLORTERM=truecolor",
      "PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
      "HOME=" + home, "USER=" + username, "LOGNAME=" + username, "LANG=en_US.UTF-8",
      "HISTFILE=/dev/null", "HISTSIZE=0", "SAVEHIST=0", "ZDOTDIR=" + configurationDirectory,
    ]
  }
}
public enum EmbeddedTerminalSize {
  public static func clamped(cols: Int, rows: Int) -> (cols: Int, rows: Int) {
    (min(240, max(10, cols)), min(120, max(4, rows)))
  }
}

/// Only a newly created, unreaped child may receive teardown signals. Never PID 0/1 or a stale session.
public struct OwnedTerminalChild: Equatable, Sendable {
  public private(set) var pid: Int32?
  public private(set) var isEnding = false
  public init() {}
  @discardableResult public mutating func attach(_ candidate: Int32) -> Bool {
    guard pid == nil, candidate > 1 else { return false }
    pid = candidate
    isEnding = false
    return true
  }
  public mutating func beginEnding() -> Int32? {
    guard let pid, !isEnding else { return nil }
    isEnding = true
    return pid
  }
  public func killCandidate(expected: Int32) -> Int32? {
    isEnding && pid == expected ? pid : nil
  }
  @discardableResult public mutating func didReap(_ expected: Int32) -> Bool {
    guard pid == expected else { return false }
    pid = nil
    isEnding = false
    return true
  }
}
