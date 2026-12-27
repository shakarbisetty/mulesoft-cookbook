"""Calls slow_tool_server.py in eight ways and prints what the caller saw
and what the server did. Start the server first. Standard library only."""
import http.client, json, socket, time, urllib.request

HOST, PORT = "127.0.0.1", 8765
STEPS, STEP = 5, 1.0          # the tool needs 5 seconds
IDLE = 2.0                    # the caller gives up after 2 seconds of silence

def post(body, idle=IDLE):
    c = http.client.HTTPConnection(HOST, PORT, timeout=idle)
    c.request("POST", "/mcp", json.dumps(body), {"Content-Type": "application/json",
              "Accept": "application/json, text/event-stream", "MCP-Protocol-Version": "2026-07-28",
              "Mcp-Method": body["method"], "Mcp-Name": body["params"]["name"]})
    return c, c.getresponse()

def call(name, args, token=None, rid=1):
    params = {"name": name, "arguments": args, "_meta": {"io.modelcontextprotocol/protocolVersion": "2026-07-28"}}
    if token is not None: params["_meta"]["progressToken"] = token
    return {"jsonrpc": "2.0", "id": rid, "method": "tools/call", "params": params}

def stats(call_id):
    time.sleep(STEPS * STEP + 0.6)       # let the server finish whatever it is doing
    s = json.load(urllib.request.urlopen(f"http://{HOST}:{PORT}/stats"))["calls"].get(call_id, {})
    return f"server did {s.get('units')} of {STEPS} units, {s.get('outcome')}"

def run_stream(call_id, reply, token, total_deadline=None, close_after=None):
    """Returns (what the caller saw, seconds)."""
    t0 = time.time(); progress = 0; comments = 0
    try:
        c, r = post(call("export-orders", {"steps": STEPS, "step_seconds": STEP, "reply": reply, "call_id": call_id}, token))
        if r.getheader("Content-Type", "").startswith("application/json"):
            json.loads(r.read()); return "result", time.time() - t0
        while True:
            line = r.fp.readline()
            now = time.time() - t0
            if not line: return f"stream ended, {progress} progress event(s), no result", now
            line = line.decode().rstrip("\n")
            if line.startswith(":"): comments += 1
            if line.startswith("data: "):
                m = json.loads(line[6:])
                if m.get("method") == "notifications/progress": progress += 1
                elif "result" in m:
                    extra = f", {comments} keep-alive comments" if comments else ""
                    return f"result after {progress} progress event(s){extra}", now
            if line != "": continue          # act only at the end of an event
            if total_deadline and now >= total_deadline:
                c.close(); return f"gave up at its total deadline, after {progress} progress event(s)", now
            if close_after and now >= close_after:
                c.close(); return f"closed the stream itself, after {progress} progress event(s)", now
    except (socket.timeout, TimeoutError):
        return f"timed out waiting, after {progress} progress event(s)", time.time() - t0

rows = []
def case(label, call_id, **kw):
    saw, secs = run_stream(call_id, **kw)
    rows.append((label, f"{saw} ({secs:.1f} s)", stats(call_id)))

case("1 one JSON answer at the end", "c1", reply="json", token=None)
case("2 stream, caller asked for progress", "c2", reply="sse", token="tok-2")
case("3 stream, caller did not ask for progress", "c3", reply="sse", token=None)
case("4 stream, keep-alive comments only", "c4", reply="sse-quiet", token=None)
case("5 stream with progress, caller has a 2 s total deadline", "c5", reply="sse", token="tok-5", total_deadline=2.0)
case("6 stream with progress, caller closes after the first event", "c6", reply="sse", token="tok-6", close_after=0.5)

# 7 and 8: a start tool and a status tool
def tool(name, args):
    t0 = time.time(); c, r = post(call(name, args)); m = json.loads(r.read()); c.close()
    return m["result"], time.time() - t0

res, secs = tool("start-export", {"steps": STEPS, "step_seconds": STEP})
job = res["structuredContent"]["jobId"]; longest = secs; polls = 0; t0 = time.time()
while True:
    time.sleep(res["structuredContent"].get("pollAfterSeconds", STEP)); polls += 1
    st, s = tool("get-export-status", {"jobId": job}); longest = max(longest, s)
    if st["structuredContent"]["status"] == "finished": break
rows.append(("7 start tool, then a status tool", f"result after {polls} status calls ({time.time() - t0:.1f} s), longest single call {longest * 1000:.0f} ms", "every call answered at once"))

res, _ = tool("start-export", {"steps": STEPS, "step_seconds": STEP})
job = res["structuredContent"]["jobId"]
time.sleep(STEPS * STEP + 1)      # the caller goes away and comes back later with only the job id
st, s = tool("get-export-status", {"jobId": job})
rows.append(("8 start tool, caller away for 6 s, then one status call", f"{st['content'][0]['text']} ({s * 1000:.0f} ms)", "the job id outlived the connection"))

print(f"tool needs {STEPS * STEP:g} s, caller gives up after {IDLE:g} s of silence\n")
for label, saw, did in rows:
    print(label); print("   caller:", saw); print("   server:", did)
