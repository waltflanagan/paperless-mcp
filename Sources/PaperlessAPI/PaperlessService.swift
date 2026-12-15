import Foundation
import HTTPTypes
import OpenAPIRuntime

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// The typed layer over the generated `Client`: labels by name, document search, verified
/// downloads, upload and wait, label changes. Ported from waltflanagan/homelab tools/paperless
/// (PaperlessAPI); the spec here has no DELETE operations, so this client cannot delete. `client` stays available for anything else the spec keeps.
public struct Paperless: Sendable {
  public let address: URL
  public let client: Client
  let transport: any ClientTransport
  let token: String
  /// How `waitForDocument` paces its polls (tests shorten it).
  public var backoff = Backoff()

  public init(address: URL, token: String, timeout: TimeInterval = 60) {
    self.init(address: address, token: token, transport: urlSessionTransport(timeout: timeout))
  }

  public init(address: URL, token: String, transport: any ClientTransport) {
    self.address = address
    self.token = token
    self.transport = transport
    client = Client(address: address, token: token, transport: transport)
  }

  // MARK: server

  public struct ServerVersion: Sendable, Equatable {
    /// Paperless-ngx's version (`X-Version`), e.g. "3.5.1".
    public var paperless: String?
    /// The newest REST API version it offers (`X-Api-Version`), e.g. "10".
    public var api: String?
  }

  /// Proves the token works and reads the server's versions from an authenticated answer.
  public func serverVersion() async throws -> ServerVersion {
    // /api/ itself redirects to the docs; any list answer carries the headers.
    let call = "GET /api/tags/"
    var request = HTTPRequest(method: .get, scheme: nil, authority: nil, path: "/api/tags/?page_size=1")
    request.headerFields[.authorization] = "Token \(token)"
    request.headerFields[.accept] = "application/json; version=\(paperlessAPIVersion)"
    let response: HTTPResponse
    let body: HTTPBody?
    do {
      (response, body) = try await transport.send(request, body: nil, baseURL: address, operationID: "serverVersion")
    } catch {
      throw PaperlessError.unreachable(call: call, reason: Self.reason(error))
    }
    guard response.status.code == 200 else { throw await Self.failure(call, response.status.code, body) }
    return ServerVersion(
      paperless: response.headerFields[HTTPField.Name("X-Version")!],
      api: response.headerFields[HTTPField.Name("X-Api-Version")!])
  }

  // MARK: labels

  /// Every label of `kinds`, following pagination.
  public func labels(_ kinds: Set<Labels.Kind> = Set(Labels.Kind.allCases)) async throws -> Labels {
    var labels = Labels()
    for kind in Labels.Kind.allCases where kinds.contains(kind) {
      if kind == .customField {
        labels.setFields(try await customFields())
      } else {
        labels.set(kind, try await named(kind))
      }
    }
    return labels
  }

  /// Every object of a named kind (tag, correspondent, document type, storage path), as (id, name).
  public func named(_ kind: Labels.Kind) async throws -> [(id: Int, name: String)] {
    try await namedWithCounts(kind).map { ($0.id, $0.name) }
  }

  /// Every object of a named kind with the number of documents Paperless says use it
  /// (`document_count`; nil if Paperless leaves it out).
  public func namedWithCounts(_ kind: Labels.Kind) async throws -> [(id: Int, name: String, documentCount: Int?)] {
    var out: [(id: Int, name: String, documentCount: Int?)] = []
    var page = 1
    let call = "GET \(Self.path(kind))"
    while true {
      let result: Components.Schemas.PaginatedNamedList = try await send(call) {
        switch kind {
        case .tag:
          switch try await client.tagsList(query: .init(page: page, pageSize: 100)) {
          case .ok(let ok): return try ok.body.json
          case .undocumented(let code, let payload): throw await Self.failure(call, code, payload)
          }
        case .correspondent:
          switch try await client.correspondentsList(query: .init(page: page, pageSize: 100)) {
          case .ok(let ok): return try ok.body.json
          case .undocumented(let code, let payload): throw await Self.failure(call, code, payload)
          }
        case .documentType:
          switch try await client.documentTypesList(query: .init(page: page, pageSize: 100)) {
          case .ok(let ok): return try ok.body.json
          case .undocumented(let code, let payload): throw await Self.failure(call, code, payload)
          }
        case .storagePath:
          switch try await client.storagePathsList(query: .init(page: page, pageSize: 100)) {
          case .ok(let ok): return try ok.body.json
          case .undocumented(let code, let payload): throw await Self.failure(call, code, payload)
          }
        case .customField:
          throw PaperlessError.invalidValue("custom fields are read with customFields()")
        }
      }
      out += result.results.map { ($0.id, $0.name, $0.documentCount) }
      guard result.next != nil, !result.results.isEmpty else { return out }
      page += 1
    }
  }

  public func customFields() async throws -> [Labels.Field] {
    var out: [Labels.Field] = []
    var page = 1
    let call = "GET /api/custom_fields/"
    while true {
      let result = try await send(call) {
        switch try await client.customFieldsList(query: .init(page: page, pageSize: 100)) {
        case .ok(let ok): try ok.body.json
        case .undocumented(let code, let payload): throw await Self.failure(call, code, payload)
        }
      }
      out += result.results.map(Labels.Field.init)
      guard result.next != nil, !result.results.isEmpty else { return out }
      page += 1
    }
  }

  /// Creates a tag, correspondent or document type; returns its id.
  public func create(
    _ kind: Labels.Kind, name: String, isInboxTag: Bool? = nil, color: String? = nil
  ) async throws -> Int {
    let call = "POST \(Self.path(kind))"
    return try await send(call) {
      switch kind {
      case .tag:
        switch try await client.tagsCreate(body: .json(.init(color: color, isInboxTag: isInboxTag, name: name))) {
        case .created(let ok): return try ok.body.json.id
        case .undocumented(let code, let payload): throw await Self.failure(call, code, payload)
        }
      case .correspondent:
        switch try await client.correspondentsCreate(body: .json(.init(name: name))) {
        case .created(let ok): return try ok.body.json.id
        case .undocumented(let code, let payload): throw await Self.failure(call, code, payload)
        }
      case .documentType:
        switch try await client.documentTypesCreate(body: .json(.init(name: name))) {
        case .created(let ok): return try ok.body.json.id
        case .undocumented(let code, let payload): throw await Self.failure(call, code, payload)
        }
      case .storagePath, .customField:
        throw PaperlessError.invalidValue("can't create a \(kind.rawValue) here")
      }
    }
  }

  /// Creates a custom field. `dataType`: string, url, date, boolean, integer, float, monetary,
  /// documentlink, select, longtext; `selectOptions` (labels) for select.
  public func createCustomField(name: String, dataType: String, selectOptions: [String] = []) async throws -> Labels.Field {
    let call = "POST /api/custom_fields/"
    var extra: OpenAPIValueContainer? = nil
    if !selectOptions.isEmpty {
      extra = try OpenAPIValueContainer(unvalidatedValue: ["select_options": selectOptions.map { ["label": $0] }])
    }
    return try await send(call) {
      switch try await client.customFieldsCreate(body: .json(.init(dataType: dataType, extraData: extra, name: name))) {
      case .created(let ok): Labels.Field(try ok.body.json)
      case .undocumented(let code, let payload): throw await Self.failure(call, code, payload)
      }
    }
  }

  // MARK: documents

  /// The documents `query` matches, read page by page. Label names are resolved first (with
  /// `labels`, else a fresh read of the kinds the query names), so an unknown name throws here.
  public func documents(_ query: DocumentQuery, labels: Labels? = nil) async throws -> DocumentSequence {
    let needed = query.labelKinds.subtracting(labels?.kinds ?? [])
    let labels = needed.isEmpty ? (labels ?? Labels()) : try await self.labels(needed.union(labels?.kinds ?? []))
    _ = try query.input(page: 1, labels: labels)  // fail early on bad names
    let client = client
    return DocumentSequence { page in
      let input = try query.input(page: page, labels: labels)
      let call = "GET /api/documents/"
      return try await Self.send(call) {
        switch try await client.documentsList(query: input) {
        case .ok(let ok): try ok.body.json
        case .undocumented(let code, let payload): throw await Self.failure(call, code, payload)
        }
      }
    }
  }

  /// One page of the documents `query` matches; label names resolve through `labels`.
  public func documentPage(_ query: DocumentQuery, page: Int, labels: Labels) async throws
    -> Components.Schemas.PaginatedDocumentList
  {
    let input = try query.input(page: page, labels: labels)
    let call = "GET /api/documents/"
    return try await send(call) {
      switch try await client.documentsList(query: input) {
      case .ok(let ok): try ok.body.json
      case .undocumented(let code, let payload): throw await Self.failure(call, code, payload)
      }
    }
  }

  public func document(_ id: Int, fields: [String]? = nil) async throws -> Components.Schemas.Document {
    let call = "GET /api/documents/\(id)/"
    return try await send(call) {
      switch try await client.documentsRetrieve(path: .init(id: id), query: .init(fields: fields)) {
      case .ok(let ok): try ok.body.json
      case .undocumented(let code, let payload): throw await Self.failure(call, code, payload)
      }
    }
  }

  public func metadata(_ id: Int) async throws -> Components.Schemas.Metadata {
    let call = "GET /api/documents/\(id)/metadata/"
    return try await send(call) {
      switch try await client.documentsMetadataRetrieve(path: .init(id: id)) {
      case .ok(let ok): try ok.body.json
      case .undocumented(let code, let payload): throw await Self.failure(call, code, payload)
      }
    }
  }

  /// A downloaded file, checked against the size and SHA-256 Paperless recorded.
  public struct Download: Sendable {
    public var data: Data
    public var filename: String
    public var mimeType: String
    public var sha256: String
  }

  /// Downloads document `id` into memory: the original file, or (when `original` is false and
  /// the document has one) the archived PDF/A. Refuses files over `maxBytes` before fetching,
  /// stops reading past it, and throws `.checksumMismatch` if the bytes differ from the record.
  public func download(_ id: Int, original: Bool = true, maxBytes: Int) async throws -> Download {
    let metadata = try await metadata(id)
    let archived = !original && (metadata.hasArchiveVersion ?? false)
    let expectedSize = archived ? metadata.archiveSize : metadata.originalSize
    let expectedSum = (archived ? metadata.archiveChecksum : metadata.originalChecksum)?.lowercased()
    if let expectedSize, expectedSize > maxBytes {
      throw PaperlessError.invalidValue("document \(id) is \(expectedSize) bytes, over the \(maxBytes)-byte download limit")
    }
    let call = "GET /api/documents/\(id)/download/"
    let body: HTTPBody = try await send(call) {
      switch try await client.documentsDownloadRetrieve(path: .init(id: id), query: .init(original: !archived)) {
      case .ok(let ok): try ok.body.any
      case .undocumented(let code, let payload): throw await Self.failure(call, code, payload)
      }
    }
    var data = Data()
    var hasher = SHA256Hasher()
    do {
      for try await chunk in body {
        guard data.count + chunk.count <= maxBytes else {
          throw PaperlessError.invalidValue("document \(id) is over the \(maxBytes)-byte download limit")
        }
        hasher.update(chunk)
        data.append(contentsOf: chunk)
      }
    } catch let error as PaperlessError {
      throw error
    } catch {
      throw PaperlessError.unreachable(call: call, reason: "download cut off: \(Self.reason(error))")
    }
    let actual = hasher.finalize()
    guard let expectedSum, actual == expectedSum, expectedSize == nil || data.count == expectedSize else {
      throw PaperlessError.checksumMismatch(document: id, expected: expectedSum ?? "none", actual: actual)
    }
    let base = (metadata.originalFilename ?? "document-\(id)") as NSString
    let filename = archived ? base.deletingPathExtension + ".pdf" : base as String
    return Download(
      data: data, filename: Self.safeFilename(filename, id: id),
      mimeType: archived ? "application/pdf" : (metadata.originalMimeType ?? "application/octet-stream"),
      sha256: actual)
  }

  /// Ids of documents whose original file has SHA-256 `checksum` (hex).
  public func documentIDs(checksum: String) async throws -> [Int] {
    let call = "GET /api/documents/"
    return try await send(call) {
      switch try await client.documentsList(query: .init(checksumIexact: checksum.lowercased(), fields: ["id"], pageSize: 25)) {
      case .ok(let ok): try ok.body.json.results.map(\.id)
      case .undocumented(let code, let payload): throw await Self.failure(call, code, payload)
      }
    }
  }

  /// A file name safe to hand on: no directories, control characters or quotes.
  static func safeFilename(_ name: String, id: Int) -> String {
    let last = name.split(separator: "/").last.map(String.init) ?? ""
    let cleaned = String(last.unicodeScalars.filter { $0.value >= 0x20 && $0 != "\"" && $0 != "\\" }.map(Character.init))
    return cleaned.isEmpty || cleaned == "." || cleaned == ".." ? "document-\(id)" : String(cleaned.prefix(200))
  }

  // MARK: upload

  /// A file to add, with labels by name or id and custom field values by field name.
  public struct Upload: Sendable {
    public var data: Data
    /// The file name Paperless records (its extension tells Paperless the file type).
    public var filename: String
    public var title: String?
    /// `YYYY-MM-DD` or an ISO 8601 date-time.
    public var created: String?
    public var tags: [LabelRef] = []
    public var correspondent: LabelRef?
    public var documentType: LabelRef?
    public var storagePath: LabelRef?
    public var asn: Int?
    /// Field name → value. A select field takes an option's label.
    public var customFields: [String: FieldValue] = [:]
    /// Look for a document with the same SHA-256 first and throw `.duplicate` instead of
    /// uploading. Paperless itself only rejects duplicates when
    /// PAPERLESS_CONSUMER_DELETE_DUPLICATES is on; otherwise it adds a second copy.
    public var checkDuplicates = true

    public init(
      data: Data, filename: String, title: String? = nil, created: String? = nil, tags: [LabelRef] = [],
      correspondent: LabelRef? = nil, documentType: LabelRef? = nil, storagePath: LabelRef? = nil,
      asn: Int? = nil, customFields: [String: FieldValue] = [:], checkDuplicates: Bool = true
    ) {
      self.data = data
      self.filename = filename
      self.title = title
      self.created = created
      self.tags = tags
      self.correspondent = correspondent
      self.documentType = documentType
      self.storagePath = storagePath
      self.asn = asn
      self.customFields = customFields
      self.checkDuplicates = checkDuplicates
    }

    var labelKinds: Set<Labels.Kind> {
      var kinds = Set<Labels.Kind>()
      func named(_ ref: LabelRef?) -> Bool { if case .name = ref { true } else { false } }
      if tags.contains(where: named) { kinds.insert(.tag) }
      if named(correspondent) { kinds.insert(.correspondent) }
      if named(documentType) { kinds.insert(.documentType) }
      if named(storagePath) { kinds.insert(.storagePath) }
      if !customFields.isEmpty { kinds.insert(.customField) }
      return kinds
    }
  }

  /// Uploads and waits for Paperless to consume the file; returns the new document's id.
  public func upload(_ upload: Upload, labels: Labels? = nil, timeout: Duration = .seconds(300)) async throws -> Int {
    let task = try await startUpload(upload, labels: labels)
    return try await waitForDocument(task: task, timeout: timeout)
  }

  /// Uploads and returns Paperless's consume task id without waiting.
  public func startUpload(_ upload: Upload, labels: Labels? = nil) async throws -> String {
    let needed = upload.labelKinds.subtracting(labels?.kinds ?? [])
    let labels = needed.isEmpty ? (labels ?? Labels()) : try await self.labels(needed.union(labels?.kinds ?? []))
    let parts = try Self.parts(upload, data: upload.data, labels: labels)
    if upload.checkDuplicates {
      var hasher = SHA256Hasher()
      hasher.update(upload.data)
      let checksum = hasher.finalize()
      let call = "GET /api/documents/"
      let found = try await send(call) {
        switch try await client.documentsList(query: .init(checksumIexact: checksum, fields: ["id"], pageSize: 1)) {
        case .ok(let ok): try ok.body.json
        case .undocumented(let code, let payload): throw await Self.failure(call, code, payload)
        }
      }
      if let existing = found.results.first { throw PaperlessError.duplicate(of: existing.id, inTrash: false) }
    }
    let call = "POST /api/documents/post_document/"
    return try await send(call) {
      switch try await client.documentsPostDocumentCreate(body: .multipartForm(.init(parts))) {
      case .ok(let ok): try ok.body.json
      case .undocumented(let code, let payload): throw await Self.failure(call, code, payload)
      }
    }
  }

  /// The multipart parts for an upload, labels resolved.
  static func parts(_ upload: Upload, data: Data, labels: Labels) throws -> [Components.Schemas.PostDocument] {
    func text(_ s: String) -> HTTPBody { HTTPBody(s) }
    var parts: [Components.Schemas.PostDocument] = [
      .document(.init(payload: .init(body: HTTPBody(data)), filename: upload.filename))
    ]
    if let title = upload.title { parts.append(.title(.init(payload: .init(body: text(title))))) }
    if let created = upload.created { parts.append(.created(.init(payload: .init(body: text(created))))) }
    for tag in upload.tags {
      parts.append(.tags(.init(payload: .init(body: text("\(try labels.id(.tag, tag))")))))
    }
    if let ref = upload.correspondent {
      parts.append(.correspondent(.init(payload: .init(body: text("\(try labels.id(.correspondent, ref))")))))
    }
    if let ref = upload.documentType {
      parts.append(.documentType(.init(payload: .init(body: text("\(try labels.id(.documentType, ref))")))))
    }
    if let ref = upload.storagePath {
      parts.append(.storagePath(.init(payload: .init(body: text("\(try labels.id(.storagePath, ref))")))))
    }
    if let asn = upload.asn { parts.append(.archiveSerialNumber(.init(payload: .init(body: text("\(asn)"))))) }
    if !upload.customFields.isEmpty {
      // {"<field id>": value}: Paperless validates each value against the field's type.
      var values: [String: FieldValue] = [:]
      for (name, value) in upload.customFields {
        let field = try labels.field(.name(name))
        values["\(field.id)"] = try labels.storedValue(value, for: field)
      }
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
      let json = String(decoding: try encoder.encode(values), as: UTF8.self)
      parts.append(.customFields(.init(payload: .init(body: text(json)))))
    }
    return parts
  }

  /// Poll pacing: `initial`, then × `factor` up to `maximum`.
  public struct Backoff: Sendable {
    public var initial: Duration = .milliseconds(500)
    public var factor = 1.5
    public var maximum: Duration = .seconds(5)
    public init(initial: Duration = .milliseconds(500), factor: Double = 1.5, maximum: Duration = .seconds(5)) {
      self.initial = initial
      self.factor = factor
      self.maximum = maximum
    }
  }

  /// Polls consume task `task` until it ends. Returns the new document's id, or throws
  /// `.duplicate` (Paperless rejected the file as one), `.taskFailed`, `.taskStopped` or `.timedOut`.
  public func waitForDocument(task: String, timeout: Duration = .seconds(300)) async throws -> Int {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    var delay = backoff.initial
    var status = "unknown"
    while true {
      if let found = try await self.task(task) {
        status = found.status
        if let outcome = try Self.outcome(found) { return outcome }
      }
      guard clock.now + delay <= deadline else { throw PaperlessError.timedOut(task: task, status: status) }
      try await Task.sleep(for: delay)
      delay = min(backoff.maximum, delay * backoff.factor)
    }
  }

  /// The task with Celery id `id`, if Paperless has recorded it yet.
  public func task(_ id: String) async throws -> Components.Schemas.Task? {
    let call = "GET /api/tasks/"
    return try await send(call) {
      switch try await client.tasksList(query: .init(taskId: id)) {
      case .ok(let ok): try ok.body.json.results.first
      case .undocumented(let code, let payload): throw await Self.failure(call, code, payload)
      }
    }
  }

  /// A finished task's document id, nil while it's still running, or the error it ended with.
  static func outcome(_ task: Components.Schemas.Task) throws -> Int? {
    let result = (task.resultData?.value as? [String: (any Sendable)?]) ?? [:]
    func int(_ key: String) -> Int? {
      switch result[key] {
      case let i as Int: i
      case let d as Double: Int(exactly: d)
      default: nil
      }
    }
    let message = (result["error_message"] as? String) ?? (result["reason"] as? String)
    switch task.status {
    case "pending", "started":
      return nil
    case "success":
      if let id = int("document_id") ?? task.relatedDocumentIds?.first { return id }
      throw PaperlessError.taskStopped(task: task.taskId, reason: message ?? "no document id in the result")
    default:  // failure, revoked
      if let existing = int("duplicate_of") {
        throw PaperlessError.duplicate(of: existing, inTrash: result["duplicate_in_trash"] as? Bool ?? false)
      }
      throw PaperlessError.taskFailed(task: task.taskId, message: message ?? task.status)
    }
  }

  // MARK: changing labels

  /// A partial update by label name. Tags: `tags` replaces them all, else `addTags` /
  /// `removeTags` change the current set. Custom fields are set by field name and merged with
  /// the document's other fields (Paperless drops fields a PATCH leaves out).
  public struct LabelChanges: Sendable {
    public var title: String?
    public var tags: [LabelRef]?
    public var addTags: [LabelRef] = []
    public var removeTags: [LabelRef] = []
    public var correspondent: LabelRef?
    public var documentType: LabelRef?
    public var asn: Int?
    /// `YYYY-MM-DD`.
    public var created: String?
    public var customFields: [String: FieldValue] = [:]

    public init(
      title: String? = nil, tags: [LabelRef]? = nil, addTags: [LabelRef] = [], removeTags: [LabelRef] = [],
      correspondent: LabelRef? = nil, documentType: LabelRef? = nil, asn: Int? = nil, created: String? = nil,
      customFields: [String: FieldValue] = [:]
    ) {
      self.title = title
      self.tags = tags
      self.addTags = addTags
      self.removeTags = removeTags
      self.correspondent = correspondent
      self.documentType = documentType
      self.asn = asn
      self.created = created
      self.customFields = customFields
    }

    var labelKinds: Set<Labels.Kind> {
      var kinds = Set<Labels.Kind>()
      func named(_ ref: LabelRef?) -> Bool { if case .name = ref { true } else { false } }
      if ((tags ?? []) + addTags + removeTags).contains(where: named) { kinds.insert(.tag) }
      if named(correspondent) { kinds.insert(.correspondent) }
      if named(documentType) { kinds.insert(.documentType) }
      if !customFields.isEmpty { kinds.insert(.customField) }
      return kinds
    }

    var needsCurrent: Bool { (tags == nil && !(addTags.isEmpty && removeTags.isEmpty)) || !customFields.isEmpty }
  }

  @discardableResult
  public func setLabels(_ id: Int, _ changes: LabelChanges, labels: Labels? = nil) async throws -> Components.Schemas.Document {
    let needed = changes.labelKinds.subtracting(labels?.kinds ?? [])
    let labels = needed.isEmpty ? (labels ?? Labels()) : try await self.labels(needed.union(labels?.kinds ?? []))
    let current = changes.needsCurrent ? try await document(id, fields: ["id", "tags", "custom_fields"]) : nil
    let update = try Self.update(changes, current: current, labels: labels)
    let call = "PATCH /api/documents/\(id)/"
    return try await send(call) {
      switch try await client.documentsPartialUpdate(path: .init(id: id), body: .json(update)) {
      case .ok(let ok): try ok.body.json
      case .undocumented(let code, let payload): throw await Self.failure(call, code, payload)
      }
    }
  }

  static func update(
    _ changes: LabelChanges, current: Components.Schemas.Document?, labels: Labels
  ) throws -> Components.Schemas.DocumentUpdate {
    var update = Components.Schemas.DocumentUpdate(archiveSerialNumber: changes.asn, created: changes.created, title: changes.title)
    if let created = changes.created, !DocumentQuery.isDate(created) {
      throw PaperlessError.invalidValue("created date \"\(created)\" is not YYYY-MM-DD")
    }
    if let tags = changes.tags {
      update.tags = try tags.map { try labels.id(.tag, $0) }
    } else if !changes.addTags.isEmpty || !changes.removeTags.isEmpty {
      let add = try changes.addTags.map { try labels.id(.tag, $0) }
      let remove = Set(try changes.removeTags.map { try labels.id(.tag, $0) })
      var tags = current?.tags ?? []
      for tag in add where !tags.contains(tag) { tags.append(tag) }
      update.tags = tags.filter { !remove.contains($0) }
    }
    if let ref = changes.correspondent { update.correspondent = try labels.id(.correspondent, ref) }
    if let ref = changes.documentType { update.documentType = try labels.id(.documentType, ref) }
    if !changes.customFields.isEmpty {
      var values = current?.customFields ?? []
      for (name, value) in changes.customFields.sorted(by: { $0.key < $1.key }) {
        let field = try labels.field(.name(name))
        let stored = try labels.storedValue(value, for: field).container
        if let i = values.firstIndex(where: { $0.field == field.id }) {
          values[i].value = stored
        } else {
          values.append(.init(field: field.id, value: stored))
        }
      }
      update.customFields = values
    }
    return update
  }

  // MARK: plumbing

  static func path(_ kind: Labels.Kind) -> String {
    switch kind {
    case .tag: "/api/tags/"
    case .correspondent: "/api/correspondents/"
    case .documentType: "/api/document_types/"
    case .storagePath: "/api/storage_paths/"
    case .customField: "/api/custom_fields/"
    }
  }

  func send<T>(_ call: String, _ body: () async throws -> T) async throws -> T {
    try await Self.send(call, body)
  }

  static func send<T>(_ call: String, _ body: () async throws -> T) async throws -> T {
    do {
      return try await body()
    } catch let error as PaperlessError {
      throw error
    } catch let error as ClientError {
      if let inner = error.underlyingError as? PaperlessError { throw inner }
      if error.response == nil {
        throw PaperlessError.unreachable(call: call, reason: reason(error.underlyingError))
      }
      throw PaperlessError.invalidValue("\(call): \(error.causeDescription): \(error.underlyingError)")
    }
  }

  static func reason(_ error: any Error) -> String {
    (error as? URLError)?.localizedDescription ?? "\(error)"
  }

  static func failure(_ call: String, _ status: Int, _ payload: UndocumentedPayload) async -> PaperlessError {
    await failure(call, status, payload.body)
  }

  static func failure(_ call: String, _ status: Int, _ body: HTTPBody?) async -> PaperlessError {
    var text = ""
    if let body, let data = try? await Data(collecting: body, upTo: 1 << 20) {
      text = String(decoding: data, as: UTF8.self)
    }
    return .http(call: call, status: status, body: String(text.prefix(2000)))
  }
}
