// Hand-written glue around the generated `Client` (Types.swift / Client.swift are
// produced at build time from openapi.json by swift-openapi-generator).
import Foundation
import HTTPTypes
import OpenAPIRuntime
import OpenAPIURLSession

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Sends `Authorization: Token <token>` (a Paperless API token, from My Profile).
struct TokenMiddleware: ClientMiddleware {
  let token: String
  func intercept(
    _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String,
    next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
  ) async throws -> (HTTPResponse, HTTPBody?) {
    var request = request
    request.headerFields[.authorization] = "Token \(token)"
    return try await next(request, body, baseURL)
  }
}

/// Asks for API version `version` on JSON calls (`Accept: application/json; version=N`), so a
/// Paperless upgrade that changes its default version doesn't change the answers' shape.
/// File downloads ask for `*/*`, which Paperless serves the same with or without a version.
struct APIVersionMiddleware: ClientMiddleware {
  let version: Int
  func intercept(
    _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String,
    next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
  ) async throws -> (HTTPResponse, HTTPBody?) {
    var request = request
    if let accept = request.headerFields[.accept] {
      request.headerFields[.accept] = Self.versioned(accept, version)
    }
    return try await next(request, body, baseURL)
  }

  static func versioned(_ accept: String, _ version: Int) -> String {
    accept.split(separator: ",").map { entry in
      let entry = entry.trimmingCharacters(in: .whitespaces)
      let parts = entry.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
      guard parts.first?.lowercased() == "application/json", !parts.contains(where: { $0.hasPrefix("version=") }) else {
        return entry
      }
      return (parts + ["version=\(version)"]).joined(separator: "; ")
    }.joined(separator: ", ")
  }
}

extension Client {
  /// A client for the Paperless at `address` (e.g. https://papers.example.com).
  public init(address: URL, token: String, timeout: TimeInterval = 30) {
    self.init(address: address, token: token, transport: urlSessionTransport(timeout: timeout))
  }

  /// A client that sends through `transport` (tests pass a fake one).
  public init(address: URL, token: String, transport: any ClientTransport) {
    self.init(
      serverURL: address, transport: transport,
      middlewares: [TokenMiddleware(token: token), APIVersionMiddleware(version: paperlessAPIVersion)])
  }
}

func urlSessionTransport(timeout: TimeInterval) -> URLSessionTransport {
  let config = URLSessionConfiguration.ephemeral
  config.timeoutIntervalForRequest = timeout
  return URLSessionTransport(configuration: .init(session: URLSession(configuration: config)))
}

/// The Paperless-ngx version whose spec openapi.json was generated from. Paperless
/// reports its own version in the `X-Version` header of authenticated answers.
public let paperlessSpecVersion = "3.5.1"

/// The REST API version the client asks for. Paperless 3.5.1 reports it in `X-Api-Version`
/// (and accepts 9 and 10); the spec was generated for it.
public let paperlessAPIVersion = 10
