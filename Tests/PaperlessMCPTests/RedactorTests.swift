import Foundation
import MCP
import Testing

@testable import PaperlessAPI
@testable import PaperlessMCP

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Suite struct RedactorTests {
  let settings = RedactionSettings(url: URL(string: "http://litellm:4000")!, key: "sk-test")

  /// A guardrail that replaces "123-45-6789" with "<US_SSN>", or answers `status` with `body`.
  func redactor(status: Int = 200, body: String? = nil, seen: Box? = nil) -> Redactor {
    Redactor(settings: settings) { request in
      seen?.set(request)
      let sent = try JSONDecoder().decode([String: String].self, from: request.httpBody ?? Data())
      let masked = try JSONEncoder().encode(
        ["response_text": sent["text"]!.replacingOccurrences(of: "123-45-6789", with: "<US_SSN>")])
      let answer = body ?? String(decoding: masked, as: UTF8.self)
      let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
      return (Data(answer.utf8), response)
    }
  }

  final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var request: URLRequest?
    func set(_ r: URLRequest) { lock.withLock { request = r } }
    var value: URLRequest? { lock.withLock { request } }
  }

  @Test func masksEveryTextBlock() async throws {
    let seen = Box()
    let result = await redactor(seen: seen).redact(
      CallTool.Result(content: [.text("SSN 123-45-6789"), .text("no pii")], isError: false))
    #expect(result.content.compactMap(\.textValue) == ["SSN <US_SSN>", "no pii"])
    #expect(result.isError == false)
    let request = try #require(seen.value)
    #expect(request.url?.absoluteString == "http://litellm:4000/guardrails/apply_guardrail")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
    let body = try JSONDecoder().decode([String: String].self, from: request.httpBody ?? Data())
    #expect(body["guardrail_name"] == "presidio-pii")
  }

  @Test func failsClosedWithoutLeaking() async {
    for r in [redactor(status: 500, body: "{\"detail\": \"123-45-6789\"}"), redactor(body: "{}")] {
      let result = await r.redact(CallTool.Result(content: [.text("SSN 123-45-6789")], isError: false))
      #expect(result.isError == true)
      let text = result.content.first?.textValue ?? ""
      #expect(text.hasPrefix("This server masks"))
      #expect(text.range(of: "6789") == nil)
    }
  }

  @Test func refusesFiles() async {
    let result = await redactor().redact(
      CallTool.Result(content: [.resource(.binary(Data("x".utf8), uri: "paperless://documents/1/original"))], isError: false))
    #expect(result.isError == true)
  }

  @Test func redactsThrownErrors() async {
    struct Oops: LocalizedError { var errorDescription: String? { "bad 123-45-6789" } }
    let result = await redactor().run { throw Oops() }
    #expect(result.isError == true)
    #expect(result.content.first?.textValue == "bad <US_SSN>")
  }
}

@Suite struct RedactionConfigTests {
  let base = [
    "PAPERLESS_URL": "http://paperless:8000", "PAPERLESS_TOKEN": "abc",
    "MCP_TOKEN": String(repeating: "x", count: 32),
  ]

  @Test func offByDefault() throws {
    #expect(try Config.fromEnvironment(base).redaction == nil)
  }

  @Test func readsSettings() throws {
    var env = base
    env["REDACT_LITELLM_URL"] = "http://litellm:4000"
    env["REDACT_LITELLM_KEY"] = "sk-abc"
    #expect(try Config.fromEnvironment(env).redaction == RedactionSettings(url: URL(string: "http://litellm:4000")!, key: "sk-abc"))
    env["REDACT_GUARDRAIL"] = "other"
    #expect(try Config.fromEnvironment(env).redaction?.guardrail == "other")
  }

  @Test func refusesHalfSet() {
    var env = base
    env["REDACT_LITELLM_URL"] = "http://litellm:4000"
    #expect(throws: Config.Problem.self) { try Config.fromEnvironment(env) }
    env = base
    env["REDACT_LITELLM_KEY"] = "sk-abc"
    #expect(throws: Config.Problem.self) { try Config.fromEnvironment(env) }
  }

  @Test func leavesOutDownload() async {
    let server = Server(name: "t", version: "0")
    let config = Config(
      paperlessURL: URL(string: "http://127.0.0.1:9")!, paperlessToken: "t",
      mcpToken: String(repeating: "x", count: 32), readOnly: true,
      redaction: RedactionSettings(url: URL(string: "http://litellm:4000")!, key: "k"))
    await registerTools(on: server, paperless: Paperless(address: config.paperlessURL, token: "t"), config: config)
    let names = Set(await server.registeredTools.map(\.name))
    #expect(names == Set(ToolNames.read).subtracting(ToolNames.unredactable))
  }
}

/// Against a live LiteLLM with a Presidio guardrail: set REDACT_IT_URL and REDACT_IT_KEY.
@Suite struct RedactorLiveTests {
  @Test(.enabled(if: ProcessInfo.processInfo.environment["REDACT_IT_URL"] != nil))
  func masksThroughLiteLLM() async throws {
    let env = ProcessInfo.processInfo.environment
    let redactor = Redactor(
      settings: RedactionSettings(url: URL(string: env["REDACT_IT_URL"]!)!, key: env["REDACT_IT_KEY"] ?? ""))
    let result = await redactor.redact(.text(#"{"title": "Call 616-555-0142 or mike@example.com"}"#))
    let text = try #require(result.content.first?.textValue)
    #expect(result.isError == false)
    #expect(text.range(of: "0142") == nil && text.range(of: "example.com") == nil)
    #expect(try JSONSerialization.jsonObject(with: Data(text.utf8)) is [String: Any])
  }
}
