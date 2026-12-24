"""Sends tools/list and a set of tools/call requests to an MCP server over
Streamable HTTP, the way an IDE's MCP client does, and prints what came back.

    python try_calls.py http://127.0.0.1:8081/mcp ../mcp-server-basics/sample-arguments.json
"""
import json, sys, urllib.request

url, samples = sys.argv[1], json.load(open(sys.argv[2]))
n = 0

def rpc(method, params=None):
    global n
    n += 1
    body = {"jsonrpc": "2.0", "id": n, "method": method}
    if params is not None:
        body["params"] = params
    req = urllib.request.Request(url, data=json.dumps(body).encode(), method="POST", headers={
        "Content-Type": "application/json", "Accept": "application/json, text/event-stream",
        "MCP-Protocol-Version": "2025-06-18"})
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.loads(r.read())

init = rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                          "clientInfo": {"name": "try-calls", "version": "1.0"}})["result"]
print("server:", init["serverInfo"]["name"], "| protocol:", init["protocolVersion"])
tools = rpc("tools/list")["result"]["tools"]
json.dump({"tools": tools}, open("tools-list.json", "w"), indent=2)
print("tools:", [t["name"] for t in tools], "| saved to tools-list.json")
print()
samples = samples + [{"case": "a valid id that does not exist", "arguments": {"orderId": "ORD-0000"}, "expect": "refused"}]
for s in samples:
    res = rpc("tools/call", {"name": tools[0]["name"], "arguments": s["arguments"]})
    r = res.get("result") or {"isError": True, "content": [{"text": "protocol error: " + res["error"]["message"]}]}
    got = "refused" if r.get("isError") else "accepted"
    print(f"{s['case']:<32} {json.dumps(s['arguments']):<46} {got:<9} {'ok' if got == s['expect'] else 'UNEXPECTED'}")
    print("    ->", r["content"][0]["text"][:150])
