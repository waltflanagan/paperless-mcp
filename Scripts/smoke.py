#!/usr/bin/env python3
"""Smoke test against a running paperless-mcp (never point it at your real Paperless: it uploads).

  MCP_URL=http://127.0.0.1:18080/mcp MCP_TOKEN=... python3 -I Scripts/smoke.py
"""
import base64, hashlib, json, os, sys, time, urllib.request, urllib.error

URL = os.environ["MCP_URL"]
TOKEN = os.environ["MCP_TOKEN"]
HEADERS = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream",
           "MCP-Protocol-Version": "2025-11-25"}
_id = 0

def post(body, headers=None, token=TOKEN):
    h = dict(HEADERS, **(headers or {}))
    if token: h["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(URL, data=json.dumps(body).encode(), headers=h, method="POST")
    try:
        with urllib.request.urlopen(req, timeout=180) as r:
            return r.status, r.read().decode()
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()

def rpc(method, params=None):
    global _id; _id += 1
    status, text = post({"jsonrpc": "2.0", "id": _id, "method": method, "params": params or {}})
    assert status == 200, (method, status, text)
    msg = json.loads(text)
    assert "error" not in msg, (method, msg)
    return msg["result"]

def call(tool, **args):
    r = rpc("tools/call", {"name": tool, "arguments": args})
    return r

def text(r): return r["content"][0]["text"]

def check(cond, what):
    print(("ok   " if cond else "FAIL ") + what)
    if not cond: sys.exit(1)

# auth and browser guards
check(post({"jsonrpc": "2.0", "id": 0, "method": "ping"}, token=None)[0] == 401, "no token → 401")
check(post({"jsonrpc": "2.0", "id": 0, "method": "ping"}, token="x" * 64)[0] == 401, "wrong token → 401")
check(post({"jsonrpc": "2.0", "id": 0, "method": "ping"}, {"Origin": "http://evil.example"})[0] == 403, "browser Origin → 403")

init = rpc("initialize", {"protocolVersion": "2025-11-25", "capabilities": {},
                          "clientInfo": {"name": "smoke", "version": "1"}})
check(init["serverInfo"]["name"] == "paperless-mcp", "initialize")
names = sorted(t["name"] for t in rpc("tools/list")["tools"])
print("     tools:", ", ".join(names))
check(not any("delete" in n for n in names), "no delete tool")

pdf = open(sys.argv[1], "rb").read() if len(sys.argv) > 1 else None
check(pdf is not None, "sample PDF given")
sha = hashlib.sha256(pdf).hexdigest()

r = call("create_label", kind="tag", name="mcp-smoke")
check(not r.get("isError"), "create_label tag")
r = call("create_label", kind="tag", name="mcp-smoke")
check(r.get("isError"), "create_label refuses a duplicate name")
call("create_label", kind="correspondent", name="Smoke Utility Co")

r = call("upload_document", content_base64=base64.b64encode(pdf).decode(), filename="smoke bill.pdf",
         title="Smoke bill", created="2026-11-30", tags=["mcp-smoke"], correspondent="Smoke Utility Co")
check(not r.get("isError"), "upload_document: " + text(r))
doc = json.loads(text(r))["document_id"]

r = call("upload_document", content_base64=base64.b64encode(pdf).decode(), filename="again.pdf")
check(r.get("isError") and str(doc) in text(r), "upload refuses a duplicate: " + text(r))

check(json.loads(text(call("find_documents_by_checksum", sha256=sha)))["ids"] == [doc], "find_documents_by_checksum")

r = json.loads(text(call("search_documents", tags_all=["mcp-smoke"])))
check(r["count"] == 1 and r["results"][0]["correspondent"] == "Smoke Utility Co", "search by tag name")
check("content" not in r["results"][0], "search omits OCR text")

d = json.loads(text(call("get_document", id=doc)))
check(d["original_sha256"] == sha and d["document"]["tags"] == ["mcp-smoke"], "get_document")

c = text(call("get_document_content", id=doc, max_chars=40))
check("<document_text" in c, "get_document_content wraps text: " + c.splitlines()[0])

r = call("download_document", id=doc)
res = r["content"][1]["resource"]
check(base64.b64decode(res["blob"]) == pdf and res["mimeType"] == "application/pdf", "download_document original matches")
r = call("download_document", id=doc, original=False)
check(not r.get("isError"), "download_document archive: " + text(r))

r = call("update_document", id=doc, title="Smoke bill (renamed)", remove_tags=["mcp-smoke"])
d = json.loads(text(r))
check(d["document"]["title"] == "Smoke bill (renamed)" and d["document"]["tags"] == [], "update_document")

check(len(json.loads(text(call("list_labels", kind="tag")))) >= 1, "list_labels tag")
check(call("search_documents", tags_all=["no such tag"]).get("isError"), "unknown label → tool error")

# Browse by type + correspondent: a second document with a type, a third with neither.
call("create_label", kind="document_type", name="Invoice")
call("create_label", kind="correspondent", name="Other Co")
def variant(n):  # same PDF with a different trailer comment, so it isn't a duplicate
    return base64.b64encode(pdf + f"% variant {n}\n".encode()).decode()
r = call("upload_document", content_base64=variant(2), filename="inv.pdf", title="Invoice A",
         correspondent="Smoke Utility Co", document_type="Invoice", created="2025-03-01")
check(not r.get("isError"), "upload typed document: " + text(r))
r = call("upload_document", content_base64=variant(3), filename="loose.pdf", title="Loose", created="2026-01-05")
check(not r.get("isError"), "upload unlabelled document: " + text(r))
loose = json.loads(text(r))["document_id"]

r = json.loads(text(call("search_documents", correspondent="Smoke Utility Co", document_type="Invoice")))
check(r["count"] == 1 and r["results"][0]["title"] == "Invoice A", "search by correspondent + type")
r = json.loads(text(call("search_documents", correspondent=["Smoke Utility Co", "Other Co"])))
check(r["count"] == 2, "search by a list of correspondents")
r = json.loads(text(call("search_documents", has_correspondent=False)))
check([d["id"] for d in r["results"]] == [loose], "search for documents with no correspondent")
r = json.loads(text(call("search_documents", correspondent="Smoke Utility Co", not_document_type="Invoice")))
check(r["count"] == 1, "exclude a document type")
r = json.loads(text(call("search_documents", added_from="2000-01-01", added_to="2000-12-31")))
check(r["count"] == 0, "added date range")

r = json.loads(text(call("count_documents", group_by=["document_type", "correspondent"])))
groups = {(g["values"]["document_type"], g["values"]["correspondent"]): g["count"] for g in r["groups"]}
check(r["total"] == 3 and groups == {("(none)", "Smoke Utility Co"): 1, ("Invoice", "Smoke Utility Co"): 1,
                                     ("(none)", "(none)"): 1}, "count_documents type × correspondent: " + str(groups))
r = json.loads(text(call("count_documents", group_by=["year"], correspondent="Smoke Utility Co")))
check({g["values"]["year"]: g["count"] for g in r["groups"]} == {"2025": 1, "2026": 1}, "count_documents by year with a filter")
check(call("count_documents", group_by=["nope"]).get("isError"), "count_documents rejects an unknown group")

labels = {l["name"]: l["document_count"] for l in json.loads(text(call("list_labels", kind="correspondent")))}
check(labels == {"Smoke Utility Co": 2, "Other Co": 0}, "list_labels document_count: " + json.dumps(labels))

# The client can't call tools that aren't there.
status, body = post({"jsonrpc": "2.0", "id": 99, "method": "tools/call", "params": {"name": "delete_document", "arguments": {"id": doc}}})
check("error" in json.loads(body) or json.loads(body)["result"].get("isError"), "delete_document is unknown")
print("all good")
