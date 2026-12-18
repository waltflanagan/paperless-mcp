# paperless-mcp

An [MCP](https://modelcontextprotocol.io) server for [Paperless-ngx](https://docs.paperless-ngx.com),
in Swift, for Linux containers. Streamable HTTP at `/mcp`, protected by a bearer token, and on the internet also by
[Cloudflare Access](#behind-cloudflare-access-and-an-mcp-portal-claude-connectors). It **cannot delete anything**: there is no delete tool, and its Paperless client is
generated from an API spec with no DELETE operations.

Inspired by [nloui/paperless-mcp](https://github.com/nloui/paperless-mcp); see
[SECURITY-AUDIT.md](SECURITY-AUDIT.md) for what was wrong with it and how this one differs.
Tested against Paperless-ngx 3.5.1 (API version 10).

## Tools

| Tool | Does |
|---|---|
| `search_documents` | Browse or search: filters by correspondent / document type / storage path (one or a list, exclusions, or "has none"), tags, created and added ranges, ASN, plus optional full-text (`query`), word, title or more-like search. Metadata only, one page. |
| `count_documents` | Same filters, counted and grouped by one or two of document type, correspondent, storage path, tag and year: e.g. a type × correspondent table. |
| `get_document` | Metadata, labels by name, custom fields, SHA-256 and size of original and archive. |
| `get_document_content` | OCR text (`content`) in chunks, marked as untrusted. |
| `download_document` | Original or archived PDF as a base64 embedded resource, verified against Paperless's SHA-256. |
| `find_documents_by_checksum` | Document ids for a SHA-256: "is this file already in Paperless?" |
| `list_labels` | Tags, correspondents, document types, storage paths (with `document_count`), custom fields. |
| `upload_document` | Upload with title, date, labels, ASN, custom fields; waits for consumption, returns the id. Refuses duplicates unless `allow_duplicate`. |
| `update_document` | Title, date, ASN, correspondent, type, tags (set/add/remove), custom fields. |
| `create_label` | New tag, correspondent or document type. |

`MCP_READ_ONLY=1` removes the last three. Labels are passed by name or id. With redaction on
(below), `download_document` is left out.

## Configuration

| Variable | Default | |
|---|---|---|
| `PAPERLESS_URL` | required | e.g. `http://paperless:8000` |
| `PAPERLESS_TOKEN` / `PAPERLESS_TOKEN_FILE` | required | API token of the Paperless user it acts as |
| `MCP_TOKEN` / `MCP_TOKEN_FILE` | | Bearer token clients send; at least 32 characters. Required unless Access is set |
| `CF_ACCESS_TEAM_DOMAIN` | | e.g. `myteam.cloudflareaccess.com`: trust Cloudflare Access JWTs from this team |
| `CF_ACCESS_AUD` | | The Access application's AUD tag; required with the team domain |
| `CF_ACCESS_ALLOWED_EMAILS` | any | Comma-separated emails the Access JWT must carry (leave unset for a service token) |
| `MCP_ALLOWED_HOSTS` | any | Comma-separated `Host` values (`host`, `host:port`, `host:*`); others get 421 |
| `MCP_READ_ONLY` | off | `1` drops the write tools |
| `MCP_BIND`, `MCP_PORT` | `0.0.0.0`, `8080` | |
| `MCP_MAX_DOWNLOAD_MB`, `MCP_MAX_UPLOAD_MB` | `25`, `50` | |
| `MCP_UPLOAD_WAIT_SECONDS` | `120` | After this, `upload_document` returns the task id instead |
| `REDACT_LITELLM_URL` | | LiteLLM base URL, e.g. `http://litellm:4000`: mask PII in every result (below) |
| `REDACT_LITELLM_KEY` / `REDACT_LITELLM_KEY_FILE` | | LiteLLM key; required with the URL |
| `REDACT_GUARDRAIL` | `presidio-pii` | LiteLLM `guardrail_name` to apply |

## Redaction (PII masking)

With `REDACT_LITELLM_URL` set, every tool result's text (search results, metadata, OCR text,
errors) goes through LiteLLM's `POST /guardrails/apply_guardrail` before it is returned, so a
Presidio guardrail swaps account, card, ID and phone numbers and emails for placeholders such as
`<US_BANK_NUMBER_1>`. Which entities are masked is the guardrail's config in LiteLLM. It fails
closed: if LiteLLM errors or is unreachable, the tool returns an error and none of the text.
`download_document` is left out, since file bytes can't be masked. Presidio is pattern and NER
based, so treat it as a filter that will miss some identifiers, not a guarantee.

A key that can only call the guardrail:

```sh
curl -s https://litellm.example.com/key/generate -H "Authorization: Bearer $LITELLM_MASTER_KEY" \
  -H 'Content-Type: application/json' \
  -d '{"key_alias":"paperless-mcp-redact","models":["no-default-models"],"allowed_routes":["/guardrails/apply_guardrail"]}'
```

Test against a live LiteLLM: `REDACT_IT_URL=http://127.0.0.1:4000 REDACT_IT_KEY=sk-… swift test --filter RedactorLive`.

Requests with an `Origin` header (browsers) are always refused. `GET /healthz` is the only
unauthenticated path; `paperless-mcp healthcheck` calls it (the image's `HEALTHCHECK`).

## Deploy alongside Paperless

1. **Make a Paperless user without delete rights**, so Paperless refuses deletes even if this
   server were changed. In Paperless → Users & Groups, add user `mcp` with these permissions only:
   Document view/add/change; Tag view/add; Correspondent view/add; Document type view/add;
   Storage path view; Custom field view; Paperless task view. (Or through the API as an admin:
   `user_permissions: ["view_document","add_document","change_document","view_tag","add_tag",
   "view_correspondent","add_correspondent","view_documenttype","add_documenttype",
   "view_storagepath","view_customfield","view_paperlesstask"]`.) Give it view/change on the
   documents it should see (owner/permissions in Paperless), then create its API token.
2. **Secrets in sops** (homelab `.env.yaml`): `PAPERLESS_MCP_PAPERLESS_TOKEN` (step 1's token) and
   `PAPERLESS_MCP_TOKEN` (`openssl rand -hex 32`). Feed them to the stack's environment.
3. **Add the service** from [compose.example.yml](compose.example.yml) to the Paperless stack.
   It joins the stack's default network (reaches `http://paperless:8000` directly) and `ingress`
   for Traefik at `paperless-mcp.mikesageek.com` on the LAN. To reach it from the internet, put it
   behind Cloudflare Access and an MCP portal instead (next section).
4. **Image**: the `image` workflow pushes `ghcr.io/waltflanagan/paperless-mcp:main` on every push
   to `main` (private package: `docker login ghcr.io` on the host with a token that has
   `read:packages`). Or build on the host: `docker build -t paperless-mcp .`.

## Behind Cloudflare Access and an MCP portal (Claude connectors)

Custom connectors in Claude (web, desktop, mobile) connect from Anthropic's cloud, so the server
must be reachable from the internet. The intended setup is a Cloudflare **MCP server portal**:
Claude signs in to the portal (OAuth), and the portal calls this server through a Cloudflare Tunnel.

- Give the server's hostname its own Access application whose only policy is Service Auth with
  the portal's service token, so nobody reaches it without going through the portal.
- In the portal, add the server with custom headers: `CF-Access-Client-Id`,
  `CF-Access-Client-Secret` (the service token) and `Authorization: Bearer <MCP_TOKEN>`.
- Set `CF_ACCESS_TEAM_DOMAIN` and `CF_ACCESS_AUD` (the server's Access app). Access forwards a
  signed `Cf-Access-Jwt-Assertion`, and the server checks it: RS256 against
  `https://<team>/cdn-cgi/access/certs`, issuer, audience and expiry, plus email when
  `CF_ACCESS_ALLOWED_EMAILS` is set. Service-token JWTs carry no email, so leave that unset there.
- **Every configured check must pass**: with both Access and `MCP_TOKEN` set, a request needs a
  valid Access JWT *and* the bearer token.
- In cloudflared's ingress rule, add `originRequest.access` (`required: true`, `teamName`,
  `audTag`) so the tunnel drops requests without a valid JWT too.

The key set is fetched at start and again (at most once a minute) when a token names an unknown key.
Access with Managed OAuth directly on the server's hostname also works (one connector per server):
then set `CF_ACCESS_ALLOWED_EMAILS` and leave `MCP_TOKEN` unset.

## Connect a client

Claude Code:

```sh
claude mcp add --transport http paperless https://paperless-mcp.mikesageek.com/mcp \
  --header "Authorization: Bearer $PAPERLESS_MCP_TOKEN"
```

Any Streamable HTTP client works the same way: URL `…/mcp`, header `Authorization: Bearer …`.

## Develop

```sh
swift build && swift test            # or: docker run --rm -v "$PWD:/src" -w /src swift:6.4 swift test
```

`Scripts/smoke.py` exercises every tool against a running server and a **throwaway** Paperless
(it uploads, labels and edits): `MCP_URL=http://127.0.0.1:18080/mcp MCP_TOKEN=… python3 -I Scripts/smoke.py sample.pdf`.

`Sources/PaperlessAPI` is ported from `waltflanagan/homelab` `tools/paperless` (PaperlessAPI). Its
`openapi.json` is that spec minus config, workflows, saved views, history, bulk download and every
DELETE; `swift-openapi-generator` builds the client from it at compile time. Dependencies:
the official [MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk) (pinned
`1.0.0-rc.1`), SwiftNIO, swift-crypto (RSA for Access JWTs), and Apple's OpenAPI runtime/generator/URLSession transport. The server
makes no outbound connection except to `PAPERLESS_URL` and, with Access set, the team's certs URL.
