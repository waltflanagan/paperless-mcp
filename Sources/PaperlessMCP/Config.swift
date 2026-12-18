import Foundation

/// Settings, read from the environment. Every secret can come from `<NAME>_FILE` instead
/// (a Docker secret or a mounted file), so it never has to sit in a compose file.
public struct Config: Sendable {
  /// Paperless's base URL as the container reaches it, e.g. `http://paperless:8000`.
  public var paperlessURL: URL
  /// The Paperless API token of the user the server acts as.
  public var paperlessToken: String
  /// The bearer token MCP clients may send (`Authorization: Bearer <token>`). Nil: no bearer access.
  public var mcpToken: String?
  /// Cloudflare Access in front: requests with a valid Access JWT are let in. Nil: not trusted.
  public var access: AccessSettings?
  public var bindAddress: String
  public var port: Int
  /// `Host` header values the server answers (`host` or `host:port`, `host:*` for any port).
  /// Empty: any host. Requests with an `Origin` header (browsers) are always refused.
  public var allowedHosts: [String]
  /// Leave out every tool that writes (upload, update, create label).
  public var readOnly: Bool
  public var maxDownloadBytes: Int
  public var maxUploadBytes: Int
  /// How long `upload_document` waits for Paperless to consume a file.
  public var uploadWait: Duration
  /// Mask PII in every result through a LiteLLM guardrail. Nil: results are returned as is.
  public var redaction: RedactionSettings?

  public static let minimumTokenLength = 32

  public init(
    paperlessURL: URL, paperlessToken: String, mcpToken: String?, access: AccessSettings? = nil, bindAddress: String = "0.0.0.0", port: Int = 8080,
    allowedHosts: [String] = [], readOnly: Bool = false, maxDownloadBytes: Int = 25 << 20,
    maxUploadBytes: Int = 50 << 20, uploadWait: Duration = .seconds(120),
    redaction: RedactionSettings? = nil
  ) {
    self.paperlessURL = paperlessURL
    self.paperlessToken = paperlessToken
    self.mcpToken = mcpToken
    self.access = access
    self.bindAddress = bindAddress
    self.port = port
    self.allowedHosts = allowedHosts
    self.readOnly = readOnly
    self.maxDownloadBytes = maxDownloadBytes
    self.maxUploadBytes = maxUploadBytes
    self.uploadWait = uploadWait
    self.redaction = redaction
  }

  public struct Problem: Error, CustomStringConvertible {
    public var description: String
  }

  public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) throws -> Config {
    func secret(_ name: String) throws -> String? {
      if let path = env["\(name)_FILE"], !path.isEmpty {
        do {
          return try String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
          throw Problem(description: "can't read \(name)_FILE (\(path))")
        }
      }
      return env[name].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }
    func int(_ name: String, _ fallback: Int) throws -> Int {
      guard let raw = env[name], !raw.isEmpty else { return fallback }
      guard let value = Int(raw), value > 0 else { throw Problem(description: "\(name) must be a positive integer") }
      return value
    }
    guard let raw = env["PAPERLESS_URL"], let url = URL(string: raw), let scheme = url.scheme,
      ["http", "https"].contains(scheme), url.host() != nil
    else { throw Problem(description: "PAPERLESS_URL must be an http(s) URL, e.g. http://paperless:8000") }
    guard let paperlessToken = try secret("PAPERLESS_TOKEN"), !paperlessToken.isEmpty else {
      throw Problem(description: "set PAPERLESS_TOKEN or PAPERLESS_TOKEN_FILE")
    }
    let mcpToken = try secret("MCP_TOKEN").flatMap { $0.isEmpty ? nil : $0 }
    if let mcpToken, mcpToken.count < minimumTokenLength {
      throw Problem(description: "MCP_TOKEN must be at least \(minimumTokenLength) characters")
    }
    let access = try accessSettings(env)
    guard mcpToken != nil || access != nil else {
      throw Problem(
        description: "set MCP_TOKEN or MCP_TOKEN_FILE (e.g. openssl rand -hex 32), or CF_ACCESS_TEAM_DOMAIN + CF_ACCESS_AUD")
    }
    let hosts = (env["MCP_ALLOWED_HOSTS"] ?? "").split(separator: ",")
      .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    let readOnly = ["1", "true", "yes"].contains((env["MCP_READ_ONLY"] ?? "").lowercased())
    return Config(
      paperlessURL: url, paperlessToken: paperlessToken, mcpToken: mcpToken, access: access,
      bindAddress: env["MCP_BIND"].flatMap { $0.isEmpty ? nil : $0 } ?? "0.0.0.0",
      port: try int("MCP_PORT", 8080), allowedHosts: hosts, readOnly: readOnly,
      maxDownloadBytes: try int("MCP_MAX_DOWNLOAD_MB", 25) << 20,
      maxUploadBytes: try int("MCP_MAX_UPLOAD_MB", 50) << 20,
      uploadWait: .seconds(try int("MCP_UPLOAD_WAIT_SECONDS", 120)),
      redaction: try redactionSettings(env, key: try secret("REDACT_LITELLM_KEY")))
  }

  /// `REDACT_LITELLM_URL` (e.g. `http://litellm:4000`), `REDACT_LITELLM_KEY` / `_FILE`,
  /// optional `REDACT_GUARDRAIL` (default `presidio-pii`).
  static func redactionSettings(_ env: [String: String], key: String?) throws -> RedactionSettings? {
    let raw = env["REDACT_LITELLM_URL"].map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    let key = key.flatMap { $0.isEmpty ? nil : $0 }
    guard !raw.isEmpty || key != nil else { return nil }
    guard let url = URL(string: raw), let scheme = url.scheme, ["http", "https"].contains(scheme), url.host() != nil else {
      throw Problem(description: "REDACT_LITELLM_URL must be an http(s) URL, e.g. http://litellm:4000")
    }
    guard let key else { throw Problem(description: "set REDACT_LITELLM_KEY or REDACT_LITELLM_KEY_FILE") }
    let guardrail = env["REDACT_GUARDRAIL"].map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
    return RedactionSettings(url: url, key: key, guardrail: guardrail ?? "presidio-pii")
  }

  /// `CF_ACCESS_TEAM_DOMAIN` (`myteam.cloudflareaccess.com`), `CF_ACCESS_AUD` (the app's AUD tag),
  /// optional `CF_ACCESS_ALLOWED_EMAILS` (comma-separated).
  static func accessSettings(_ env: [String: String]) throws -> AccessSettings? {
    func value(_ name: String) -> String? {
      env[name].map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
    }
    let team = value("CF_ACCESS_TEAM_DOMAIN"), aud = value("CF_ACCESS_AUD")
    guard team != nil || aud != nil else { return nil }
    guard var team, let aud else { throw Problem(description: "set both CF_ACCESS_TEAM_DOMAIN and CF_ACCESS_AUD") }
    if team.hasPrefix("https://") { team.removeFirst("https://".count) }
    while team.hasSuffix("/") { team.removeLast() }
    guard !team.isEmpty, !team.contains("/"), team.contains(".") else {
      throw Problem(description: "CF_ACCESS_TEAM_DOMAIN must be a host name, e.g. myteam.cloudflareaccess.com")
    }
    let emails = (value("CF_ACCESS_ALLOWED_EMAILS") ?? "").split(separator: ",")
      .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    return AccessSettings(teamDomain: team, audience: aud, allowedEmails: Set(emails))
  }
}
