# Audit of the reference implementation

Reference: [nloui/paperless-mcp](https://github.com/nloui/paperless-mcp) at
`4ba74570e6161b955fd1f3071ce9472c5b689295` (2025-11-10), TypeScript. Read in full on 2026-12-14.
No code was copied; this repo reuses only the idea of the tool set.

## Exfiltration: none found

- The only outbound calls are `fetch` to `${baseUrl}/api/...` (`src/api/PaperlessAPI.ts`).
  No telemetry, analytics, update checks or third-party hosts.
- No `child_process`, `eval`, dynamic `require` or install scripts in the package.
- `package-lock.json`: 101 packages, all resolved from `registry.npmjs.org` with integrity
  hashes. Direct deps: `@modelcontextprotocol/sdk` 1.11.1, `express` 5.1.0, `zod`, `typescript`.
- `smithery.yaml` and the GitHub workflows publish to Smithery, npm and GHCR. Using their
  published image or npm package means trusting those pipelines, not this source.

## Security problems

| # | Severity | Problem |
|---|---|---|
| 1 | Critical | **HTTP mode has no authentication.** `/mcp`, `/sse` and `/messages` accept anyone who can reach port 3000, and every call runs with the Paperless token from `API_KEY`. |
| 2 | Critical | **Destructive tools.** `bulk_edit_documents` offers `delete`, `delete_pages`, `merge`/`split` with `delete_originals`, `set_permissions`; `delete_tag`; `bulk_edit_tags/correspondents/document_types` with `delete`. One prompt-injected document can tell an agent to wipe the archive. |
| 3 | High | **Cross-client response leak.** One `McpServer` is connected to a new transport on every request. That pattern is [CVE-2026-25536 / GHSA-345p-7cg4-v4c7](https://osv.dev/vulnerability/GHSA-345p-7cg4-v4c7) (SDK ≥ 1.10.0, < 1.26.0): concurrent clients can receive each other's responses. |
| 4 | High | **No DNS-rebinding protection.** SDK 1.11.1 predates [CVE-2025-66414](https://nvd.nist.gov/vuln/detail/CVE-2025-66414) (fixed in 1.24.0) and no Host/Origin check is added, so a web page in a LAN browser could drive the server. Express listens on all interfaces. |
| 5 | Medium | **Permission changes exposed** (`set_permissions`, `owner`) let an agent re-own or hide documents. |
| 6 | Medium | **Token on the command line** in stdio mode (`paperless-mcp <url> <token>`), visible in `ps` and shell history. |
| 7 | Medium | **Prompt injection surface.** `get_document` returns raw OCR text with nothing marking it as untrusted; documents arrive by mail and scanner. |
| 8 | Low | Error path logs the request `options` (including bodies) and the Paperless error body to stdout. |
| 9 | Low | Container runs as root on `node:20-slim` (Node 20 is end-of-life since April 2026); `latest` tag only. |
| 10 | Low | Asks for API `version=5` (Paperless 3.5 serves 9–10); `Content-Disposition` filename passed through unsanitised; Express's 100 KB JSON limit breaks uploads over ~75 KB. |

## How this implementation handles each

1. Every `/mcp` request needs `Authorization: Bearer <MCP_TOKEN>` (≥ 32 chars, constant-time
   compare). The server refuses to start without one. Only `/healthz` is open, and it says "ok".
2. No delete, merge, split, rotate, reprocess, page or bulk tool. The Paperless client is generated
   from an OpenAPI spec pruned to the calls used, with **no DELETE operation at all**
   (a unit test checks the spec). Run it with a Paperless user that has no delete permission
   (README) so Paperless itself refuses deletes too.
3. Swift SDK `StatelessHTTPServerTransport`: one shared server, but each request gets its own
   internal JSON-RPC id, so responses can't cross.
4. Any request with an `Origin` header (a browser) gets 403. `MCP_ALLOWED_HOSTS` pins the
   `Host` header (421 otherwise). Deployed behind Traefik on the LAN only.
5. No permission or owner tools.
6. Secrets only from env or `*_FILE`; never on the command line or in logs.
7. OCR text is returned only by `get_document_content`, wrapped in `<document_text>` with an
   "untrusted" note; search results leave it out.
8. Logs: startup line and 401s only. No bodies, tokens or document text.
9. Ubuntu 24.04 runtime, non-root (65532), read-only root filesystem works, `cap_drop: ALL`.
10. API version 10; download filenames sanitised; checksum-verified downloads; request body
    capped at the upload limit (default 50 MB of file).
