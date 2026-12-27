"""A stand-in for a slow MCP tool, standard library only.

It is NOT an MCP SDK and NOT Mule. It answers POST /mcp the way the
2026-07-28 Streamable HTTP transport describes a response: either one JSON
object, or an SSE stream that carries notifications/progress and then the
final response. It exists to try timeouts, progress and cancellation.

Tools:
  export-orders        does `steps` units of work, one per `step_seconds`
      arguments.reply = "json"       one JSON response at the end
                        "sse"        SSE stream; progress only if the request
                                     carries _meta.progressToken
                        "sse-quiet"  SSE stream with keep-alive comments only
  start-export         starts the same work in the background, returns a job id
  get-export-status    returns the state of a job id

GET /stats returns what the server did per call (for the test script only).
"""
import json, threading, time, uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

STATS = {}          # call id -> {"units": n, "outcome": "..."}
JOBS = {}           # job id -> {"done": n, "total": n, "status": "..."}
LOCK = threading.Lock()

def result(rid, text, structured=None):
    r = {"resultType": "complete", "content": [{"type": "text", "text": text}]}
    if structured is not None:
        r["structuredContent"] = structured
    return {"jsonrpc": "2.0", "id": rid, "result": r}

class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a): pass

    def do_GET(self):
        if self.path != "/stats":
            self.send_error(405); return
        with LOCK: body = json.dumps({"calls": STATS, "jobs": JOBS}).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)

    def send_json(self, obj):
        body = json.dumps(obj).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body))); self.end_headers()
        self.wfile.write(body); self.wfile.flush()

    def sse(self, text):
        self.wfile.write(text.encode()); self.wfile.flush()

    def do_POST(self):
        req = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        rid, p = req.get("id"), req.get("params", {})
        name, args = p.get("name"), p.get("arguments", {})
        token = p.get("_meta", {}).get("progressToken")
        steps, pause = int(args.get("steps", 5)), float(args.get("step_seconds", 1))

        if name == "start-export":
            job = "job-" + uuid.uuid4().hex[:8]
            with LOCK: JOBS[job] = {"done": 0, "total": steps, "status": "running"}
            def work():
                for i in range(steps):
                    time.sleep(pause)
                    with LOCK: JOBS[job]["done"] = i + 1
                with LOCK: JOBS[job]["status"] = "finished"
            threading.Thread(target=work, daemon=True).start()
            self.send_json(result(rid, f"Export started as {job}. Ask get-export-status in {pause:g} s.",
                                  {"jobId": job, "status": "running", "pollAfterSeconds": pause})); return

        if name == "get-export-status":
            with LOCK: j = dict(JOBS.get(args.get("jobId"), {}))
            if not j:
                self.send_json({"jsonrpc": "2.0", "id": rid, "result": {"resultType": "complete", "isError": True,
                    "content": [{"type": "text", "text": "No export with that jobId."}]}}); return
            text = "Export finished: 5,000 orders." if j["status"] == "finished" else f"Export running: {j['done']} of {j['total']} steps."
            self.send_json(result(rid, text, {"jobId": args["jobId"], **j})); return

        if name != "export-orders":
            self.send_json({"jsonrpc": "2.0", "id": rid, "error": {"code": -32602, "message": "Unknown tool"}}); return

        call = args.get("call_id", str(rid)); reply = args.get("reply", "json")
        with LOCK: STATS[call] = {"units": 0, "outcome": "running"}
        def unit(i):
            time.sleep(pause)
            with LOCK: STATS[call]["units"] = i + 1
        final = result(rid, "Export finished: 5,000 orders.")
        try:
            if reply == "json":
                for i in range(steps): unit(i)
                self.send_json(final)
            else:
                self.send_response(200); self.send_header("Content-Type", "text/event-stream")
                self.send_header("Cache-Control", "no-cache"); self.send_header("X-Accel-Buffering", "no")
                self.send_header("Connection", "close"); self.end_headers(); self.wfile.flush()
                for i in range(steps):
                    unit(i)
                    if reply == "sse-quiet":
                        self.sse(":\n\n")
                    elif token is not None:
                        self.sse("event: message\ndata: " + json.dumps({"jsonrpc": "2.0", "method": "notifications/progress",
                            "params": {"progressToken": token, "progress": i + 1, "total": steps,
                                       "message": f"Exported {(i + 1) * 1000} of {steps * 1000} orders"}}) + "\n\n")
                self.sse("event: message\ndata: " + json.dumps(final) + "\n\n")
                self.close_connection = True
            with LOCK: STATS[call]["outcome"] = "wrote its answer"
        except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError):
            with LOCK: STATS[call]["outcome"] = "found the caller gone and stopped"
            self.close_connection = True

if __name__ == "__main__":
    print("slow tool stand-in on http://127.0.0.1:8765/mcp")
    ThreadingHTTPServer(("127.0.0.1", 8765), Handler).serve_forever()
