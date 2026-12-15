import Foundation

/// A document search, sent as `GET /api/documents/` filters. Labels are given by name or id
/// and resolved through `Labels`. Paperless takes only one of `fullText`, `text`,
/// `titleSearch` and `moreLike`.
public struct DocumentQuery: Sendable, Hashable {
  /// Paperless's full-text query language (`query=`), e.g. `invoice AND created:[2026 to 2027]`.
  public var fullText: String?
  /// Plain words, matched in title and content (`text=`).
  public var text: String?
  /// Plain words, matched in the title only (`title_search=`).
  public var titleSearch: String?
  /// Documents similar to this one (`more_like_id=`).
  public var moreLike: Int?
  /// Has every one of these tags.
  public var tagsAll: [LabelRef] = []
  /// Has at least one of these tags.
  public var tagsAny: [LabelRef] = []
  /// Has none of these tags.
  public var tagsNone: [LabelRef] = []
  public var documentTypes: [LabelRef] = []
  public var correspondents: [LabelRef] = []
  public var storagePaths: [LabelRef] = []
  /// Has none of these document types / correspondents.
  public var documentTypesNone: [LabelRef] = []
  public var correspondentsNone: [LabelRef] = []
  /// true: has one set; false: has none.
  public var hasDocumentType: Bool?
  public var hasCorrespondent: Bool?
  public var hasStoragePath: Bool?
  /// Added to Paperless on or after / on or before.
  public var addedFrom: Date?
  public var addedTo: Date?
  /// Created on or after / on or before, as `YYYY-MM-DD`.
  public var createdFrom: String?
  public var createdTo: String?
  public var asn: Int?
  /// true: has an archive serial number; false: has none.
  public var hasASN: Bool?
  public var ids: [Int] = []
  public var inInbox: Bool?
  public var customFields: CustomFieldQuery?
  /// e.g. `-created`, `title`, `archive_serial_number`.
  public var ordering: String?
  /// Only these document fields in answers (e.g. `["id", "title"]`); nil for all.
  public var fields: [String]?
  public var pageSize = 100

  public init(
    fullText: String? = nil, text: String? = nil, titleSearch: String? = nil, moreLike: Int? = nil,
    tagsAll: [LabelRef] = [], tagsAny: [LabelRef] = [], tagsNone: [LabelRef] = [],
    documentTypes: [LabelRef] = [], correspondents: [LabelRef] = [], storagePaths: [LabelRef] = [],
    documentTypesNone: [LabelRef] = [], correspondentsNone: [LabelRef] = [],
    hasDocumentType: Bool? = nil, hasCorrespondent: Bool? = nil, hasStoragePath: Bool? = nil,
    addedFrom: Date? = nil, addedTo: Date? = nil,
    createdFrom: String? = nil, createdTo: String? = nil, asn: Int? = nil, hasASN: Bool? = nil,
    ids: [Int] = [], inInbox: Bool? = nil, customFields: CustomFieldQuery? = nil,
    ordering: String? = nil, fields: [String]? = nil, pageSize: Int = 100
  ) {
    self.fullText = fullText
    self.text = text
    self.titleSearch = titleSearch
    self.moreLike = moreLike
    self.tagsAll = tagsAll
    self.tagsAny = tagsAny
    self.tagsNone = tagsNone
    self.documentTypes = documentTypes
    self.correspondents = correspondents
    self.storagePaths = storagePaths
    self.documentTypesNone = documentTypesNone
    self.correspondentsNone = correspondentsNone
    self.hasDocumentType = hasDocumentType
    self.hasCorrespondent = hasCorrespondent
    self.hasStoragePath = hasStoragePath
    self.addedFrom = addedFrom
    self.addedTo = addedTo
    self.createdFrom = createdFrom
    self.createdTo = createdTo
    self.asn = asn
    self.hasASN = hasASN
    self.ids = ids
    self.inInbox = inInbox
    self.customFields = customFields
    self.ordering = ordering
    self.fields = fields
    self.pageSize = pageSize
  }

  /// The label kinds this query names (what `Labels` must hold).
  public var labelKinds: Set<Labels.Kind> {
    var kinds = Set<Labels.Kind>()
    func note(_ refs: [LabelRef], _ kind: Labels.Kind) {
      if refs.contains(where: { if case .name = $0 { true } else { false } }) { kinds.insert(kind) }
    }
    note(tagsAll + tagsAny + tagsNone, .tag)
    note(documentTypes + documentTypesNone, .documentType)
    note(correspondents + correspondentsNone, .correspondent)
    note(storagePaths, .storagePath)
    if customFields != nil { kinds.insert(.customField) }  // select option labels → ids
    return kinds
  }

  /// The generated client's query for page `page`.
  public func input(page: Int, labels: Labels) throws -> Operations.DocumentsList.Input.Query {
    let searches = [fullText != nil, text != nil, titleSearch != nil, moreLike != nil].filter { $0 }.count
    guard searches <= 1 else {
      throw PaperlessError.invalidValue("use only one of fullText, text, titleSearch and moreLike")
    }
    for date in [createdFrom, createdTo].compactMap({ $0 }) where !Self.isDate(date) {
      throw PaperlessError.invalidValue("created date \"\(date)\" is not YYYY-MM-DD")
    }
    func resolve(_ refs: [LabelRef], _ kind: Labels.Kind) throws -> [Int]? {
      refs.isEmpty ? nil : try refs.map { try labels.id(kind, $0) }
    }
    return .init(
      query: fullText, text: text, titleSearch: titleSearch, moreLikeId: moreLike,
      customFieldQuery: try customFields?.json(labels: labels),
      tagsIdAll: try resolve(tagsAll, .tag), tagsIdIn: try resolve(tagsAny, .tag), tagsIdNone: try resolve(tagsNone, .tag),
      documentTypeIdIn: try resolve(documentTypes, .documentType),
      correspondentIdIn: try resolve(correspondents, .correspondent),
      storagePathIdIn: try resolve(storagePaths, .storagePath),
      archiveSerialNumber: asn, archiveSerialNumberIsnull: hasASN.map { !$0 },
      createdGte: createdFrom, createdLte: createdTo, idIn: ids.isEmpty ? nil : ids, isInInbox: inInbox,
      ordering: ordering, fields: fields, page: page, pageSize: pageSize,
      correspondentIsnull: hasCorrespondent.map { !$0 }, documentTypeIsnull: hasDocumentType.map { !$0 },
      storagePathIsnull: hasStoragePath.map { !$0 },
      correspondentIdNone: try resolve(correspondentsNone, .correspondent),
      documentTypeIdNone: try resolve(documentTypesNone, .documentType),
      addedGte: addedFrom, addedLte: addedTo)
  }

  public static func isDate(_ s: String) -> Bool {
    s.count == 10 && s.enumerated().allSatisfy { i, c in [4, 7].contains(i) ? c == "-" : c.isASCII && c.isNumber }
  }
}

/// Paperless's `custom_field_query`: a JSON array such as `["Tax year", "exact", 2026]` or
/// `["AND", [[...], [...]]]`. Fields are named or given by id.
public indirect enum CustomFieldQuery: Sendable, Hashable {
  case and([CustomFieldQuery])
  case or([CustomFieldQuery])
  case not(CustomFieldQuery)
  case field(LabelRef, Op, FieldValue)

  public enum Op: String, Sendable, Hashable, CaseIterable {
    /// `exists` (true/false), `isnull` (true/false), `exact`, `in` (list), `range` ([low, high]),
    /// `contains` (document links: list of ids), and comparisons for numbers, dates and text.
    case exists, isnull, exact, `in`, range, contains
    case icontains, istartswith, iendswith, gt, gte, lt, lte
  }

  /// `field` `op` `value`, e.g. `.where("Tax year", .exact, 2026)`.
  public static func `where`(_ field: LabelRef, _ op: Op, _ value: FieldValue) -> CustomFieldQuery {
    .field(field, op, value)
  }

  /// The query as JSON. With `labels` holding custom fields, a select field's option labels
  /// become the option ids Paperless compares against.
  func value(_ labels: Labels?) throws -> FieldValue {
    switch self {
    case .and(let items): return ["AND", .list(try items.map { try $0.value(labels) })]
    case .or(let items): return ["OR", .list(try items.map { try $0.value(labels) })]
    case .not(let item): return ["NOT", try item.value(labels)]
    case .field(let ref, let op, var value):
      if let labels, labels.kinds.contains(.customField), let field = try? labels.field(ref), field.dataType == "select",
        [.exact, .in].contains(op)
      {
        if case .list(let items) = value {
          value = .list(try items.map { try labels.storedValue($0, for: field) })
        } else {
          value = try labels.storedValue(value, for: field)
        }
      }
      switch ref {
      case .id(let id): return [.int(id), .string(op.rawValue), value]
      case .name(let name): return [.string(name), .string(op.rawValue), value]
      }
    }
  }

  /// The JSON text Paperless takes.
  public func json(labels: Labels? = nil) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]
    return String(decoding: try encoder.encode(try value(labels)), as: UTF8.self)
  }
}

/// The documents a query matches, fetched a page at a time as the sequence is read.
public struct DocumentSequence: AsyncSequence, Sendable {
  public typealias Element = Components.Schemas.Document
  let fetch: @Sendable (Int) async throws -> Components.Schemas.PaginatedDocumentList

  public struct AsyncIterator: AsyncIteratorProtocol {
    let fetch: @Sendable (Int) async throws -> Components.Schemas.PaginatedDocumentList
    var page = 0
    var buffer: [Element] = []
    var more = true

    public mutating func next() async throws -> Element? {
      while buffer.isEmpty {
        guard more else { return nil }
        page += 1
        let result = try await fetch(page)
        buffer = result.results.reversed()
        more = result.next != nil && !result.results.isEmpty
      }
      return buffer.popLast()
    }
  }

  public func makeAsyncIterator() -> AsyncIterator { AsyncIterator(fetch: fetch) }
}
