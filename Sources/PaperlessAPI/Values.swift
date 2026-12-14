import Foundation
import OpenAPIRuntime

/// What the hand-written layer throws.
public enum PaperlessError: Error, Equatable, CustomStringConvertible, Sendable {
  /// Paperless answered `status`; `body` is the start of its answer.
  case http(call: String, status: Int, body: String)
  /// No answer: DNS, TLS, timeout, connection refused.
  case unreachable(call: String, reason: String)
  case unknownLabel(Labels.Kind, String)
  case ambiguousLabel(Labels.Kind, String, count: Int)
  /// A value a custom field can't take (e.g. a select option that doesn't exist).
  case invalidValue(String)
  /// The downloaded file isn't what Paperless recorded. The partial file was removed.
  case checksumMismatch(document: Int, expected: String, actual: String)
  /// Paperless already has this file (`inTrash`: only a trashed copy).
  case duplicate(of: Int, inTrash: Bool)
  /// The consume task failed; `message` is Paperless's `result_data` error.
  case taskFailed(task: String, message: String)
  /// The consume task ended without a document (e.g. a barcode split it); `reason` from Paperless.
  case taskStopped(task: String, reason: String)
  case timedOut(task: String, status: String)
  /// The token lookup found nothing.
  case noToken(String)

  public var description: String {
    switch self {
    case .http(let call, let status, let body): "\(call) → HTTP \(status)\(body.isEmpty ? "" : ": \(body)")"
    case .unreachable(let call, let reason): "\(call): cannot reach Paperless (\(reason))"
    case .unknownLabel(let kind, let name): "no \(kind.rawValue) named \"\(name)\" in Paperless"
    case .ambiguousLabel(let kind, let name, let count): "\(count) \(kind.rawValue)s are named \"\(name)\""
    case .invalidValue(let message): message
    case .checksumMismatch(let id, let expected, let actual):
      "document \(id): downloaded file has SHA-256 \(actual), Paperless recorded \(expected)"
    case .duplicate(let id, let inTrash): "Paperless already has this file as document \(id)\(inTrash ? " (in the trash)" : "")"
    case .taskFailed(let task, let message): "task \(task) failed: \(message)"
    case .taskStopped(let task, let reason): "task \(task) made no document: \(reason)"
    case .timedOut(let task, let status): "task \(task) still \(status) after the timeout"
    case .noToken(let message): message
    }
  }
}

/// A JSON value: a custom field value or a `custom_field_query` operand. Custom field
/// values are strings (text, url, monetary like "EUR12.50", dates as "YYYY-MM-DD", select
/// option labels before they're resolved), numbers, booleans, lists of document ids or null.
public enum FieldValue: Sendable, Hashable, Codable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral,
  ExpressibleByFloatLiteral, ExpressibleByBooleanLiteral, ExpressibleByNilLiteral, ExpressibleByArrayLiteral
{
  case string(String)
  case int(Int)
  case double(Double)
  case bool(Bool)
  case list([FieldValue])
  case null

  public init(stringLiteral value: String) { self = .string(value) }
  public init(integerLiteral value: Int) { self = .int(value) }
  public init(floatLiteral value: Double) { self = .double(value) }
  public init(booleanLiteral value: Bool) { self = .bool(value) }
  public init(nilLiteral: ()) { self = .null }
  public init(arrayLiteral elements: FieldValue...) { self = .list(elements) }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.singleValueContainer()
    if c.decodeNil() { self = .null }
    else if let b = try? c.decode(Bool.self) { self = .bool(b) }
    else if let i = try? c.decode(Int.self) { self = .int(i) }
    else if let d = try? c.decode(Double.self) { self = .double(d) }
    else if let s = try? c.decode(String.self) { self = .string(s) }
    else if let l = try? c.decode([FieldValue].self) { self = .list(l) }
    else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "not a custom field value") }
  }

  public func encode(to encoder: any Encoder) throws {
    var c = encoder.singleValueContainer()
    switch self {
    case .string(let s): try c.encode(s)
    case .int(let i): try c.encode(i)
    case .double(let d): try c.encode(d)
    case .bool(let b): try c.encode(b)
    case .list(let l): try c.encode(l)
    case .null: try c.encodeNil()
    }
  }

  /// The value as the generated types carry it.
  var container: OpenAPIValueContainer {
    get throws { try JSONDecoder().decode(OpenAPIValueContainer.self, from: JSONEncoder().encode(self)) }
  }

  public init(_ container: OpenAPIValueContainer?) throws {
    guard let container else {
      self = .null
      return
    }
    self = try JSONDecoder().decode(FieldValue.self, from: JSONEncoder().encode(container))
  }
}

/// A label by id or by name (resolved through `Labels`): `"Taxes"` or `.id(4)`.
public enum LabelRef: Sendable, Hashable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral {
  case id(Int)
  case name(String)
  public init(stringLiteral value: String) { self = .name(value) }
  public init(integerLiteral value: Int) { self = .id(value) }
}
