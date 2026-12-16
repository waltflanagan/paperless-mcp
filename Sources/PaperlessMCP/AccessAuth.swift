import Crypto
import Foundation
import _CryptoExtras

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Settings for trusting Cloudflare Access in front of the server.
public struct AccessSettings: Sendable, Equatable {
  /// Team domain, e.g. `myteam.cloudflareaccess.com`. The JWT issuer is `https://<teamDomain>`.
  public var teamDomain: String
  /// The Access application's audience (AUD) tag.
  public var audience: String
  /// Emails allowed in the token. Empty: any identity the Access policy let through.
  public var allowedEmails: Set<String>

  public init(teamDomain: String, audience: String, allowedEmails: Set<String> = []) {
    self.teamDomain = teamDomain
    self.audience = audience
    self.allowedEmails = Set(allowedEmails.map { $0.lowercased() })
  }

  public var issuer: String { "https://\(teamDomain)" }
  public var certsURL: URL { URL(string: "https://\(teamDomain)/cdn-cgi/access/certs")! }
}

/// Verifies the `Cf-Access-Jwt-Assertion` header Cloudflare Access adds to requests it let through:
/// RS256 signature against the team's published keys, issuer, audience, expiry and (optionally) email.
/// Cloudflare requires origins behind Managed OAuth to do this, so a request that reaches the server
/// some other way can't pass by sending a made-up header.
public actor AccessAuth {
  public static let header = "Cf-Access-Jwt-Assertion"

  public typealias Fetch = @Sendable (URL) async throws -> Data

  let settings: AccessSettings
  let fetch: Fetch
  let now: @Sendable () -> Date
  /// Keys by `kid`.
  var keys: [String: _RSA.Signing.PublicKey] = [:]
  var lastFetch: Date?
  /// Unknown `kid`s refetch the key set at most this often (Cloudflare rotates keys every 6 weeks).
  static let refetchInterval: TimeInterval = 60
  static let leeway: TimeInterval = 60

  public init(
    settings: AccessSettings, fetch: @escaping Fetch = AccessAuth.defaultFetch,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.settings = settings
    self.fetch = fetch
    self.now = now
  }

  init(settings: AccessSettings, keys: [String: _RSA.Signing.PublicKey], now: @escaping @Sendable () -> Date) {
    self.settings = settings
    self.fetch = { _ in throw Failure.keys("no fetch") }
    self.now = now
    self.keys = keys
    self.lastFetch = now()
  }

  public enum Failure: Error, Equatable, CustomStringConvertible {
    case missing, malformed, algorithm, unknownKey, signature, issuer, audience, expired, notYetValid, email
    case keys(String)

    public var description: String {
      switch self {
      case .keys(let why): "can't load Access keys: \(why)"
      default: "\(self)"
      }
    }
  }

  /// The verified email (or empty when the token has none), or throws why the token is refused.
  @discardableResult
  public func verify(_ token: String?) async throws(Failure) -> String {
    guard let token, !token.isEmpty else { throw .missing }
    let parts = token.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3,
      let headerData = Base64URL.decode(parts[0]), let payloadData = Base64URL.decode(parts[1]),
      let signature = Base64URL.decode(parts[2]),
      let header = try? JSONDecoder().decode(Header.self, from: headerData),
      let claims = try? JSONDecoder().decode(Claims.self, from: payloadData)
    else { throw .malformed }
    guard header.alg == "RS256" else { throw .algorithm }
    guard let kid = header.kid, let key = try await key(for: kid) else { throw .unknownKey }
    let signed = Data("\(parts[0]).\(parts[1])".utf8)
    guard key.isValidSignature(_RSA.Signing.RSASignature(rawRepresentation: signature), for: signed,
      padding: .insecurePKCS1v1_5)
    else { throw .signature }
    guard claims.iss == settings.issuer else { throw .issuer }
    guard claims.aud.contains(settings.audience) else { throw .audience }
    let t = now().timeIntervalSince1970
    guard let exp = claims.exp, t < exp + Self.leeway else { throw .expired }
    if let nbf = claims.nbf, t + Self.leeway < nbf { throw .notYetValid }
    let email = (claims.email ?? "").lowercased()
    if !settings.allowedEmails.isEmpty, !settings.allowedEmails.contains(email) { throw .email }
    return email
  }

  /// Loads the key set once at start, so a wrong team domain shows up in the log right away.
  public func preload() async throws(Failure) {
    try await refresh()
  }

  private func key(for kid: String) async throws(Failure) -> _RSA.Signing.PublicKey? {
    if let key = keys[kid] { return key }
    if let lastFetch, now().timeIntervalSince(lastFetch) < Self.refetchInterval { return nil }
    try await refresh()
    return keys[kid]
  }

  private func refresh() async throws(Failure) {
    lastFetch = now()
    let data: Data
    do { data = try await fetch(settings.certsURL) } catch { throw .keys("\(error)") }
    keys = try Self.parseKeySet(data)
  }

  static func parseKeySet(_ data: Data) throws(Failure) -> [String: _RSA.Signing.PublicKey] {
    guard let set = try? JSONDecoder().decode(KeySet.self, from: data) else { throw .keys("not a JWK set") }
    var keys: [String: _RSA.Signing.PublicKey] = [:]
    for jwk in set.keys where jwk.kty == "RSA" && (jwk.alg ?? "RS256") == "RS256" {
      guard let kid = jwk.kid, let n = jwk.n.flatMap(Base64URL.decode), let e = jwk.e.flatMap(Base64URL.decode),
        let key = try? _RSA.Signing.PublicKey(n: n, e: e)
      else { continue }
      keys[kid] = key
    }
    guard !keys.isEmpty else { throw .keys("no RS256 keys") }
    return keys
  }

  public static let defaultFetch: Fetch = { url in
    var request = URLRequest(url: url, timeoutInterval: 10)
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200 else {
      throw URLError(.badServerResponse)
    }
    return data
  }

  struct Header: Decodable {
    var alg: String
    var kid: String?
  }

  struct Claims: Decodable {
    var iss: String?
    var aud: [String]
    var exp: Double?
    var nbf: Double?
    var email: String?

    enum CodingKeys: String, CodingKey { case iss, aud, exp, nbf, email }

    init(from decoder: any Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      iss = try c.decodeIfPresent(String.self, forKey: .iss)
      if let one = try? c.decode(String.self, forKey: .aud) {
        aud = [one]
      } else {
        aud = try c.decodeIfPresent([String].self, forKey: .aud) ?? []
      }
      exp = try c.decodeIfPresent(Double.self, forKey: .exp)
      nbf = try c.decodeIfPresent(Double.self, forKey: .nbf)
      email = try c.decodeIfPresent(String.self, forKey: .email)
    }
  }

  struct KeySet: Decodable {
    struct Key: Decodable {
      var kid: String?
      var kty: String
      var alg: String?
      var n: String?
      var e: String?
    }
    var keys: [Key]
  }
}

enum Base64URL {
  static func decode(_ s: some StringProtocol) -> Data? {
    var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    b = b.trimmingCharacters(in: CharacterSet(charactersIn: "="))
    while b.count % 4 != 0 { b += "=" }
    return Data(base64Encoded: b)
  }

  static func encode(_ d: Data) -> String {
    d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }
}
