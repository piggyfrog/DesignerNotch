import Foundation
import Hub
import MLXLMCommon
import Tokenizers

struct LocalTokenizerLoader: MLXLMCommon.TokenizerLoader {
  func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
    // Pure local parsing: do not create HubApi, access auth tokens or instantiate a downloader.
    var config = try JSONDecoder().decode(
      Config.self, from: Data(contentsOf: directory.appendingPathComponent("tokenizer_config.json"))
    )
    let jinja = directory.appendingPathComponent("chat_template.jinja")
    let json = directory.appendingPathComponent("chat_template.json")
    var template: String?
    if FileManager.default.fileExists(atPath: jinja.path) {
      template = try String(contentsOf: jinja, encoding: .utf8)
    } else if FileManager.default.fileExists(atPath: json.path) {
      let data = try JSONDecoder().decode(Config.self, from: Data(contentsOf: json))
      template = data.chatTemplate.string()
    }
    if let template {
      var dictionary = config.dictionary() ?? [:]
      dictionary["chat_template"] = Config(template)
      config = Config(dictionary)
    }
    let data = try JSONDecoder().decode(
      Config.self, from: Data(contentsOf: directory.appendingPathComponent("tokenizer.json")))
    return LocalTokenizer(
      upstream: try AutoTokenizer.from(tokenizerConfig: config, tokenizerData: data, strict: true))
  }
}
struct LocalTokenizer: MLXLMCommon.Tokenizer {
  let upstream: any Tokenizers.Tokenizer
  func encode(text: String, addSpecialTokens: Bool) -> [Int] {
    upstream.encode(text: text, addSpecialTokens: addSpecialTokens)
  }
  func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String {
    upstream.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens)
  }
  func convertTokenToId(_ token: String) -> Int? { upstream.convertTokenToId(token) }
  func convertIdToToken(_ id: Int) -> String? { upstream.convertIdToToken(id) }
  var bosToken: String? { upstream.bosToken }
  var eosToken: String? { upstream.eosToken }
  var unknownToken: String? { upstream.unknownToken }
  func applyChatTemplate(
    messages: [[String: any Sendable]], tools: [[String: any Sendable]]?,
    additionalContext: [String: any Sendable]?
  ) throws -> [Int] {
    try upstream.applyChatTemplate(
      messages: messages, tools: tools, additionalContext: additionalContext)
  }
}
