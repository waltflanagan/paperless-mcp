import Foundation
import OpenAPIRuntime

/// Tag, correspondent, document type, storage path and custom field names ↔ ids, read once
/// from Paperless (`Paperless.labels`). Names are matched exactly; a name used twice is an error.
public struct Labels: Sendable {
  public enum Kind: String, CaseIterable, Sendable {
    case tag, correspondent, documentType = "document type", storagePath = "storage path", customField = "custom field"
  }

  /// A custom field's type (`string`, `url`, `date`, `boolean`, `integer`, `float`, `monetary`,
  /// `documentlink`, `select`, `longtext`) and, for `select`, its options (id, label).
  public struct Field: Sendable, Hashable {
    public var id: Int
    public var name: String
    public var dataType: String
    public var options: [Option]
    public struct Option: Sendable, Hashable {
      public var id: String
      public var label: String
    }
  }

  private(set) var ids: [Kind: [String: [Int]]] = [:]
  private(set) var names: [Kind: [Int: String]] = [:]
  private(set) var fields: [Int: Field] = [:]
  /// The kinds that were read (a lookup in another kind is a programming error, not a miss).
  public private(set) var kinds: Set<Kind> = []

  public init(_ objects: [Kind: [(id: Int, name: String)]] = [:], fields: [Field] = []) {
    for (kind, list) in objects { set(kind, list) }
    if !fields.isEmpty { setFields(fields) }
  }

  mutating func set(_ kind: Kind, _ list: [(id: Int, name: String)]) {
    ids[kind] = Dictionary(grouping: list, by: \.name).mapValues { $0.map(\.id) }
    names[kind] = Dictionary(list.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
    kinds.insert(kind)
  }

  mutating func setFields(_ list: [Field]) {
    set(.customField, list.map { ($0.id, $0.name) })
    fields = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
  }

  /// Records a label made after the cache was read.
  public mutating func add(_ kind: Kind, id: Int, name: String) {
    ids[kind, default: [:]][name, default: []].append(id)
    names[kind, default: [:]][id] = name
    kinds.insert(kind)
  }

  public mutating func add(_ field: Field) {
    add(.customField, id: field.id, name: field.name)
    fields[field.id] = field
  }

  public func id(_ kind: Kind, _ name: String) throws -> Int {
    let matches = ids[kind]?[name] ?? []
    guard !matches.isEmpty else { throw PaperlessError.unknownLabel(kind, name) }
    guard matches.count == 1 else { throw PaperlessError.ambiguousLabel(kind, name, count: matches.count) }
    return matches[0]
  }

  public func id(_ kind: Kind, _ ref: LabelRef) throws -> Int {
    switch ref {
    case .id(let id): id
    case .name(let name): try self.id(kind, name)
    }
  }

  public func name(_ kind: Kind, _ id: Int) -> String? { names[kind]?[id] }

  public func field(_ ref: LabelRef) throws -> Field {
    let id = try id(.customField, ref)
    guard let field = fields[id] else { throw PaperlessError.unknownLabel(.customField, "#\(id)") }
    return field
  }

  public func field(id: Int) -> Field? { fields[id] }

  /// `value` as Paperless stores it in `field`: a select option's label becomes its id.
  public func storedValue(_ value: FieldValue, for field: Field) throws -> FieldValue {
    guard field.dataType == "select", case .string(let label) = value else { return value }
    if let option = field.options.first(where: { $0.label == label }) { return .string(option.id) }
    if field.options.contains(where: { $0.id == label }) { return value }
    let known = field.options.map { "\"\($0.label)\"" }.joined(separator: ", ")
    throw PaperlessError.invalidValue("custom field \"\(field.name)\" has no option \"\(label)\" (options: \(known))")
  }

  /// A stored value as a person reads it: a select option's id becomes its label.
  public func readableValue(_ value: FieldValue, for field: Field) -> FieldValue {
    guard field.dataType == "select", case .string(let id) = value,
      let option = field.options.first(where: { $0.id == id })
    else { return value }
    return .string(option.label)
  }
}

extension Labels.Field {
  init(_ schema: Components.Schemas.CustomField) {
    var options: [Option] = []
    if let extra = schema.extraData?.value as? [String: (any Sendable)?],
      let list = extra["select_options"] as? [(any Sendable)?]
    {
      for case let item as [String: (any Sendable)?] in list {
        guard let label = item["label"] as? String else { continue }
        // Paperless ≥ 2.15 gives each option an id; older data used the position.
        let id = (item["id"] as? String) ?? "\(options.count)"
        options.append(.init(id: id, label: label))
      }
    }
    self.init(id: schema.id, name: schema.name, dataType: schema.dataType, options: options)
  }
}
