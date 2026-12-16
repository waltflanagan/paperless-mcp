import Foundation
import Testing
import _CryptoExtras

@testable import PaperlessMCP

@Suite struct AccessAuthTests {
  static let key = try! _RSA.Signing.PrivateKey(keySize: .bits2048)
  static let other = try! _RSA.Signing.PrivateKey(keySize: .bits2048)
  let settings = AccessSettings(
    teamDomain: "team.cloudflareaccess.com", audience: "aud123", allowedEmails: ["Mike@Example.com"])
  let t0 = Date(timeIntervalSince1970: 1_800_000_000)

  func token(
    _ claims: [String: Any], kid: String = "k1", alg: String = "RS256", signer: _RSA.Signing.PrivateKey = key
  ) throws -> String {
    let header = try JSONSerialization.data(withJSONObject: ["alg": alg, "kid": kid, "typ": "JWT"])
    let payload = try JSONSerialization.data(withJSONObject: claims)
    let input = Base64URL.encode(header) + "." + Base64URL.encode(payload)
    let sig = try signer.signature(for: Data(input.utf8), padding: .insecurePKCS1v1_5)
    return input + "." + Base64URL.encode(sig.rawRepresentation)
  }

  var good: [String: Any] {
    [
      "iss": "https://team.cloudflareaccess.com", "aud": ["aud123"], "email": "mike@example.com",
      "exp": t0.timeIntervalSince1970 + 300, "nbf": t0.timeIntervalSince1970 - 10, "type": "app",
    ]
  }

  func auth() -> AccessAuth {
    let t0 = t0
    return AccessAuth(settings: settings, keys: ["k1": Self.key.publicKey], now: { t0 })
  }

  func refusal(_ token: String?) async -> AccessAuth.Failure? {
    do {
      try await auth().verify(token)
      return nil
    } catch {
      return error as? AccessAuth.Failure
    }
  }

  @Test func acceptsValidToken() async throws {
    #expect(try await auth().verify(token(good)) == "mike@example.com")
    var single = good
    single["aud"] = "aud123"
    #expect(await refusal(try token(single)) == nil)
  }

  @Test func refusesBadTokens() async throws {
    #expect(await refusal(nil) == .missing)
    #expect(await refusal("a.b") == .malformed)
    #expect(await refusal(try token(good, alg: "HS256")) == .algorithm)
    #expect(await refusal(try token(good, kid: "nope")) == .unknownKey)
    #expect(await refusal(try token(good, signer: Self.other)) == .signature)
    var c = good
    c["iss"] = "https://evil.cloudflareaccess.com"
    #expect(await refusal(try token(c)) == .issuer)
    c = good
    c["aud"] = ["other"]
    #expect(await refusal(try token(c)) == .audience)
    c = good
    c["exp"] = t0.timeIntervalSince1970 - 120
    #expect(await refusal(try token(c)) == .expired)
    c = good
    c["exp"] = nil
    #expect(await refusal(try token(c)) == .expired)
    c = good
    c["nbf"] = t0.timeIntervalSince1970 + 600
    #expect(await refusal(try token(c)) == .notYetValid)
    c = good
    c["email"] = "someone@example.com"
    #expect(await refusal(try token(c)) == .email)
  }

  @Test func refusesTamperedPayload() async throws {
    let parts = try token(good).split(separator: ".")
    var c = good
    c["email"] = "mike@example.com"
    c["aud"] = ["aud123", "x"]
    let forged = parts[0] + "." + Base64URL.encode(try JSONSerialization.data(withJSONObject: c)) + "." + parts[2]
    #expect(await refusal(String(forged)) == .signature)
  }

  @Test func loadsKeySetAndRefetchesForNewKid() async throws {
    let primitives = try Self.key.publicKey.getKeyPrimitives()
    let (n, e) = (primitives.modulus, primitives.publicExponent)
    let jwks = try JSONSerialization.data(withJSONObject: [
      "keys": [["kid": "k1", "kty": "RSA", "alg": "RS256", "n": Base64URL.encode(n), "e": Base64URL.encode(e)]]
    ])
    let calls = Counter()
    let t0 = t0
    let auth = AccessAuth(
      settings: settings,
      fetch: { url in
        await calls.bump(url)
        return jwks
      }, now: { t0 })
    #expect(try await auth.verify(token(good)) == "mike@example.com")
    #expect(try await auth.verify(token(good)) == "mike@example.com")
    #expect(await calls.urls == ["https://team.cloudflareaccess.com/cdn-cgi/access/certs"])
    // An unknown kid right after a fetch doesn't fetch again (no hammering the certs endpoint).
    let unknown = try token(good, kid: "k2")
    var failure: AccessAuth.Failure?
    do { try await auth.verify(unknown) } catch { failure = error as? AccessAuth.Failure }
    #expect(failure == .unknownKey)
    #expect(await calls.urls.count == 1)
  }

  @Test func everyConfiguredCheckMustPass() async throws {
    let bearer = BearerAuth(token: String(repeating: "t", count: 32))
    let goodBearer = "Bearer " + String(repeating: "t", count: 32)
    let jwt = try token(good)
    func refusal(_ access: AccessAuth?, _ bearer: BearerAuth?, _ a: String?, _ h: String?) async -> String? {
      await MCPHTTPServer.refusal(access: access, bearer: bearer, assertion: a, authorization: h)
    }
    #expect(await refusal(auth(), bearer, jwt, goodBearer) == nil)
    #expect(await refusal(auth(), bearer, jwt, "Bearer wrong") == "bearer")
    #expect(await refusal(auth(), bearer, nil, goodBearer) != nil)
    #expect(await refusal(auth(), bearer, "x.y.z", goodBearer) != nil)
    #expect(await refusal(auth(), nil, jwt, nil) == nil)
    #expect(await refusal(nil, bearer, nil, goodBearer) == nil)
    #expect(await refusal(nil, bearer, jwt, nil) == "bearer")
    #expect(await refusal(nil, nil, nil, nil) != nil)
  }

  @Test func failuresPrintForTheLog() {
    #expect("\(AccessAuth.Failure.audience)" == "audience")
    #expect("\(AccessAuth.Failure.keys("x"))".contains("x"))
  }

  @Test func configFromEnvironment() throws {
    let base = ["PAPERLESS_URL": "http://paperless:8000", "PAPERLESS_TOKEN": "abc"]
    var env = base
    env["CF_ACCESS_TEAM_DOMAIN"] = "https://team.cloudflareaccess.com/"
    env["CF_ACCESS_AUD"] = "aud123"
    env["CF_ACCESS_ALLOWED_EMAILS"] = "a@x.com, B@x.com"
    let c = try Config.fromEnvironment(env)
    #expect(c.mcpToken == nil)
    #expect(c.access == AccessSettings(teamDomain: "team.cloudflareaccess.com", audience: "aud123",
      allowedEmails: ["a@x.com", "b@x.com"]))
    env["CF_ACCESS_AUD"] = nil
    #expect(throws: Config.Problem.self) { try Config.fromEnvironment(env) }
    #expect(throws: Config.Problem.self) { try Config.fromEnvironment(base) }
  }
}

actor Counter {
  var urls: [String] = []
  func bump(_ url: URL) { urls.append(url.absoluteString) }
}
