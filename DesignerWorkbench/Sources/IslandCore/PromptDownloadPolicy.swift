import Foundation

public enum PromptDownloadPolicy {
  public static func trusted(_ url: URL) -> Bool {
    guard url.scheme == "https", url.user == nil, url.password == nil,
      url.port == nil || url.port == 443, let host = url.host?.lowercased()
    else { return false }
    return host == "huggingface.co" || host.hasSuffix(".huggingface.co") || host == "hf.co"
      || host.hasSuffix(".hf.co")
  }
}
