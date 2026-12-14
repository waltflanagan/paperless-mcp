import Foundation
import PaperlessMCP

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

// `paperless-mcp healthcheck`: exit 0 when the local server answers GET /healthz
// (the container image has no curl).
if CommandLine.arguments.dropFirst().first == "healthcheck" {
  let port = ProcessInfo.processInfo.environment["MCP_PORT"].flatMap(Int.init) ?? 8080
  let url = URL(string: "http://127.0.0.1:\(port)/healthz")!
  do {
    let (_, response) = try await URLSession.shared.data(from: url)
    exit((response as? HTTPURLResponse)?.statusCode == 200 ? 0 : 1)
  } catch {
    exit(1)
  }
}

do {
  let config = try Config.fromEnvironment()
  let server = try await MCPHTTPServer(config: config)
  try await server.run()
} catch {
  FileHandle.standardError.write(Data("[paperless-mcp] fatal: \(error)\n".utf8))
  exit(1)
}
