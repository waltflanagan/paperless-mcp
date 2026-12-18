import Foundation
import MCP

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Masks PII in tool results before they leave the server, through a LiteLLM guardrail
/// (`POST /guardrails/apply_guardrail`, e.g. one backed by Microsoft Presidio).
public struct RedactionSettings: Sendable, Equatable {
  /// LiteLLM's base URL as the container reaches it, e.g. `http://litellm:4000`.
  public var url: URL
  /// A LiteLLM key allowed to call the guardrail endpoint.
  public var key: String
  /// The guardrail's `guardrail_name` in LiteLLM's config.
  public var guardrail: String

  public init(url: URL, key: String, guardrail: String = "presidio-pii") {
    self.url = url
    self.key = key
    self.guardrail = guardrail
  }
}

/// Sends text through the guardrail. Fails closed: when the guardrail can't be reached or
/// answers anything but masked text, the tool result is replaced by an error that carries none
/// of the original text.
public struct Redactor: Sendable {
  public typealias Send = @Sendable (URLRequest) async throws -> (Data, URLResponse)

  let settings: RedactionSettings
  let send: Send

  public init(settings: RedactionSettings, send: Send? = nil) {
    self.settings = settings
    self.send = send ?? { request in try await URLSession.shared.data(for: request) }
  }

  struct Failure: Error, CustomStringConvertible {
    var description: String
  }

  /// The text with PII replaced by placeholders such as `<US_BANK_NUMBER>`.
  public func redact(_ text: String) async throws -> String {
    guard !text.isEmpty else { return text }
    var request = URLRequest(url: settings.url.appending(path: "guardrails/apply_guardrail"))
    request.httpMethod = "POST"
    request.timeoutInterval = 60
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("Bearer \(settings.key)", forHTTPHeaderField: "Authorization")
    request.httpBody = try JSONEncoder().encode(
      ["guardrail_name": settings.guardrail, "text": text, "language": "en"])
    let (data, response) = try await send(request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    // Never echo the body: a guardrail error can quote the text it was given.
    guard status == 200 else {
      let hint = [401: ": check the LiteLLM key", 403: ": check the LiteLLM key", 404: ": no such guardrail or endpoint"][status] ?? ""
      throw Failure(description: "guardrail answered HTTP \(status)\(hint)")
    }
    struct Answer: Decodable { let response_text: String }
    guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else {
      throw Failure(description: "guardrail answer has no response_text")
    }
    return answer.response_text
  }

  /// Every text block of a result, redacted. Results with any other kind of content (files,
  /// images, structured content) are refused, since the guardrail can only read text.
  public func redact(_ result: CallTool.Result) async -> CallTool.Result {
    do {
      guard result.structuredContent == nil else { throw Failure(description: "structured content can't be redacted") }
      var content: [Tool.Content] = []
      for block in result.content {
        guard let text = block.textValue else { throw Failure(description: "only text can be redacted") }
        content.append(.text(try await redact(text)))
      }
      return CallTool.Result(content: content, isError: result.isError)
    } catch {
      log("redaction failed: \(error)")
      // The reason never carries the text: Failure is our own message, anything else is a transport error.
      let reason = (error as? Failure)?.description ?? "LiteLLM unreachable at \(settings.url.absoluteString)"
      return .error(
        "This server masks personal data in every result, and the masking service failed (\(reason)), so the result was withheld.")
    }
  }

  /// Runs a tool handler and redacts what it returns, thrown errors included (their messages can
  /// quote Paperless data).
  public func run(_ handler: () async throws -> CallTool.Result) async -> CallTool.Result {
    let result: CallTool.Result
    do {
      result = try await handler()
    } catch {
      result = .error(error.localizedDescription)
    }
    return await redact(result)
  }
}
