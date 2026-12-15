import Foundation
import MCP
import Testing

@testable import PaperlessAPI
@testable import PaperlessMCP

@Suite struct AuthTests {
  let auth = BearerAuth(token: "0123456789abcdef0123456789abcdef")

  @Test func acceptsExactBearer() {
    #expect(auth.allows("Bearer 0123456789abcdef0123456789abcdef"))
    #expect(auth.allows("bearer 0123456789abcdef0123456789abcdef"))
  }

  @Test func rejectsEverythingElse() {
    #expect(!auth.allows(nil))
    #expect(!auth.allows(""))
    #expect(!auth.allows("Bearer"))
    #expect(!auth.allows("Bearer "))
    #expect(!auth.allows("Basic 0123456789abcdef0123456789abcdef"))
    #expect(!auth.allows("Bearer 0123456789abcdef0123456789abcde"))
    #expect(!auth.allows("Bearer 0123456789abcdef0123456789abcdef0"))
    #expect(!auth.allows("Token 0123456789abcdef0123456789abcdef"))
  }
}

@Suite struct ConfigTests {
  let base = [
    "PAPERLESS_URL": "http://paperless:8000", "PAPERLESS_TOKEN": "abc",
    "MCP_TOKEN": String(repeating: "x", count: 32),
  ]

  @Test func defaults() throws {
    let c = try Config.fromEnvironment(base)
    #expect(c.port == 8080)
    #expect(!c.readOnly)
    #expect(c.allowedHosts.isEmpty)
    #expect(c.maxDownloadBytes == 25 << 20)
  }

  @Test func refusesShortOrMissingTokens() {
    var env = base
    env["MCP_TOKEN"] = "short"
    #expect(throws: Config.Problem.self) { try Config.fromEnvironment(env) }
    env["MCP_TOKEN"] = nil
    #expect(throws: Config.Problem.self) { try Config.fromEnvironment(env) }
    var env2 = base
    env2["PAPERLESS_TOKEN"] = ""
    #expect(throws: Config.Problem.self) { try Config.fromEnvironment(env2) }
    var env3 = base
    env3["PAPERLESS_URL"] = "file:///etc/passwd"
    #expect(throws: Config.Problem.self) { try Config.fromEnvironment(env3) }
  }

  @Test func readsSecretFiles() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "mcp-token-\(UUID())")
    try (String(repeating: "y", count: 40) + "\n").write(to: file, atomically: true, encoding: .utf8)
    var env = base
    env["MCP_TOKEN"] = nil
    env["MCP_TOKEN_FILE"] = file.path
    env["MCP_ALLOWED_HOSTS"] = "paperless-mcp.example.com, nas:*"
    env["MCP_READ_ONLY"] = "true"
    let c = try Config.fromEnvironment(env)
    #expect(c.mcpToken == String(repeating: "y", count: 40))
    #expect(c.allowedHosts == ["paperless-mcp.example.com", "nas:*"])
    #expect(c.readOnly)
  }
}

@Suite struct ToolTests {
  func tools(readOnly: Bool) async throws -> [String] {
    let server = Server(name: "t", version: "0")
    let config = Config(
      paperlessURL: URL(string: "http://127.0.0.1:9")!, paperlessToken: "t",
      mcpToken: String(repeating: "x", count: 32), readOnly: readOnly)
    await registerTools(on: server, paperless: Paperless(address: config.paperlessURL, token: "t"), config: config)
    return await server.registeredTools.map(\.name)
  }

  @Test func noDeleteTools() async throws {
    let names = try await tools(readOnly: false)
    #expect(Set(names) == Set(ToolNames.read + ToolNames.write))
    #expect(!names.contains { $0.contains("delete") || $0.contains("bulk") || $0.contains("permission") })
  }

  @Test func readOnlyLeavesOutWrites() async throws {
    #expect(Set(try await tools(readOnly: true)) == Set(ToolNames.read))
  }

  @Test func specHasNoDeleteOperations() throws {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appending(path: "Sources/PaperlessAPI/openapi.json")
    let spec = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    let paths = spec["paths"] as! [String: [String: Any]]
    for (path, ops) in paths {
      #expect(ops["delete"] == nil, "DELETE \(path)")
      #expect(!path.contains("bulk_edit"), "\(path)")
    }
  }

  @Test func safeFilenames() {
    #expect(Paperless.safeFilename("../../etc/passwd", id: 1) == "passwd")
    #expect(Paperless.safeFilename("a\"b\n.pdf", id: 1) == "ab.pdf")
    #expect(Paperless.safeFilename("..", id: 7) == "document-7")
    #expect(Paperless.safeFilename("", id: 7) == "document-7")
  }

  @Test func untrustedWrapping() {
    #expect(untrusted("hi").hasPrefix("<document_text"))
    #expect(untrusted("hi").hasSuffix("</document_text>"))
  }
}

@Suite struct FilterTests {
  func args(_ json: String) throws -> SearchArgs {
    try JSONDecoder().decode(SearchArgs.self, from: Data(json.utf8))
  }

  @Test func labelOrList() throws {
    let a = try args(#"{"correspondent": "Consumers Energy", "document_type": ["Invoice", 4], "has_storage_path": false}"#)
    let q = try a.documentQuery(fields: ["id"], pageSize: 10)
    #expect(q.correspondents == [.name("Consumers Energy")])
    #expect(q.documentTypes == [.name("Invoice"), .id(4)])
    #expect(q.hasStoragePath == false)
    let labels = Labels([.correspondent: [(1, "Consumers Energy")], .documentType: [(4, "Receipt"), (5, "Invoice")]])
    let input = try q.input(page: 1, labels: labels)
    #expect(input.correspondentIdIn == [1])
    #expect(input.documentTypeIdIn == [5, 4])
    #expect(input.storagePathIsnull == true)
  }

  @Test func missingLabels() throws {
    let q = try args(#"{"has_correspondent": false, "not_document_type": "Invoice"}"#).documentQuery(fields: [], pageSize: 1)
    let input = try q.input(page: 1, labels: Labels([.documentType: [(5, "Invoice")]]))
    #expect(input.correspondentIsnull == true)
    #expect(input.documentTypeIdNone == [5])
  }

  @Test func addedDates() throws {
    let from = try SearchArgs.instant("2026-12-01", endOfDay: false)
    let to = try SearchArgs.instant("2026-12-01", endOfDay: true)
    #expect(to.timeIntervalSince(from) > 86_399)
    #expect(throws: PaperlessError.self) { try SearchArgs.instant("Dec 1", endOfDay: false) }
    _ = try SearchArgs.instant("2026-12-01T10:00:00Z", endOfDay: false)
  }
}
