import Foundation

/// Checks `Authorization: Bearer <token>` against the configured secret.
public struct BearerAuth: Sendable {
  let expected: [UInt8]

  public init(token: String) { expected = Array(token.utf8) }

  /// True when `header` is exactly `Bearer <token>` (scheme case-insensitive).
  /// The comparison takes the same time wherever the first difference is.
  public func allows(_ header: String?) -> Bool {
    guard let header else { return false }
    let parts = header.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
    guard parts.count == 2, parts[0].lowercased() == "bearer" else { return false }
    return Self.constantTimeEqual(Array(parts[1].utf8), expected)
  }

  static func constantTimeEqual(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    var diff = UInt8(truncatingIfNeeded: a.count ^ b.count)
    let n = max(a.count, b.count)
    for i in 0..<n {
      let x = i < a.count ? a[i] : 0
      let y = i < b.count ? b[i] : 0
      diff |= x ^ y
    }
    return diff == 0
  }
}
