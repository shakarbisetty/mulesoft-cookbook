"""One failing invoice, four layers, four ways of passing the trace along.
Standard library only. NOT an MCP SDK, NOT Mule, NOT OpenTelemetry: three small
HTTP servers on localhost (tool server, API, backend) and a scripted agent,
each writing one JSON log line per span.

Modes
  none     nothing is passed. Every layer starts its own trace
  old      the tool server does what v1.0 of this recipe did: reads the HTTP
           header (falling back to a correlation id) and forwards it unchanged
  old+hdr  the same tool server, with an agent that also sends the HTTP header
  v2       the tool server reads _meta.traceparent (then the header), checks it,
           makes its own span id, and passes trace and baggage on

The API and the backend follow W3C Trace Context in every mode except `none`.
"""
import json, re, secrets, sys, threading, time, urllib.request, uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

TP = re.compile(r"^00-([0-9a-f]{32})-([0-9a-f]{16})-([0-9a-f]{2})$")
LOG = []; LOCK = threading.Lock(); MODE = {"m": "v2"}
PORTS = {"tool": 8771, "api": 8772, "backend": 8773}

def parse(tp):
    m = TP.match(tp or "")
    if not m or set(m.group(1)) == {"0"} or set(m.group(2)) == {"0"}: return None
    return {"trace": m.group(1), "parent": m.group(2), "flags": m.group(3)}

def new_span(): return secrets.token_hex(8)
def new_trace(): return secrets.token_hex(16)
def case_of(baggage):
    for kv in (baggage or "").split(","):
        k, _, v = kv.strip().partition("=")
        if k == "case.id": return v
    return None

def log(layer, name, trace, span, parent, t0, status, **extra):
    with LOCK:
        LOG.append({"mode": MODE["m"], "layer": layer, "span_name": name, "trace_id": trace, "span_id": span,
                    "parent_span_id": parent, "start_ms": round(t0 * 1000, 1), "ms": round((time.time() - t0) * 1000, 1),
                    "status": status, **extra})

def call(url, body=None, headers=None):
    req = urllib.request.Request(url, data=json.dumps(body).encode() if body is not None else None,
                                 headers={"Content-Type": "application/json", **(headers or {})})
    try:
        with urllib.request.urlopen(req, timeout=10) as r: return r.status, json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e: return e.code, {}

def participant(headers):
    """What a W3C participant does with an incoming request."""
    if MODE["m"] == "none": return new_trace(), None, None
    ctx = parse(headers.get("traceparent"))
    if ctx: return ctx["trace"], ctx["parent"], headers.get("baggage")
    return new_trace(), None, None            # missing or invalid: start a new trace

class Backend(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        t0 = time.time(); trace, parent, bag = participant(self.headers); span = new_span()
        vendor = self.path.rsplit("/", 1)[-1]
        time.sleep(0.02)
        code = 500 if vendor == "V-7731" else 200       # the vendor behind the failing invoice
        log("backend", "GET /vendors/{id}", trace, span, parent, t0, code, vendor=vendor, case_id=case_of(bag))
        self.send_response(code); self.send_header("Content-Length", "2"); self.end_headers(); self.wfile.write(b"{}")

class Api(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        t0 = time.time(); trace, parent, bag = participant(self.headers); span = new_span()
        invoice = self.path.rsplit("/", 1)[-1]; vendor = "V-7731" if invoice == "INV-2031" else "V-" + invoice[-4:]
        time.sleep(0.03)
        out = {} if MODE["m"] == "none" else {"traceparent": f"00-{trace}-{span}-01", **({"baggage": bag} if bag else {})}
        code = 0
        for _ in range(2):                                # one retry on a 5xx
            code, _b = call(f"http://127.0.0.1:{PORTS['backend']}/vendors/{vendor}", headers=out)
            if code < 500: break
        status = 200 if code == 200 else 502
        log("api", "GET /invoices/{id}", trace, span, parent, t0, status, path=self.path, case_id=case_of(bag))
        self.send_response(status); self.send_header("Content-Length", "2"); self.end_headers(); self.wfile.write(b"{}")

class Tool(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        t0 = time.time(); req = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        p = req["params"]; meta = p.get("_meta", {}); invoice = p["arguments"]["invoiceId"]
        m = MODE["m"]; span = new_span(); parent = None; bag = None; out = {}
        if m == "none":
            trace = new_trace()
        elif m in ("old", "old+hdr"):
            # v1.0: attributes.headers.traceparent default correlationId, forwarded as it is
            trace = self.headers.get("traceparent") or str(uuid.uuid4())
            out = {"traceparent": trace}
        else:
            ctx = parse(meta.get("traceparent")) or parse(self.headers.get("traceparent"))
            trace, parent = (ctx["trace"], ctx["parent"]) if ctx else (new_trace(), None)
            bag = meta.get("baggage") or self.headers.get("baggage")
            out = {"traceparent": f"00-{trace}-{span}-01", **({"baggage": bag} if bag else {})}
        time.sleep(0.01)
        code, _b = call(f"http://127.0.0.1:{PORTS['api']}/invoices/{invoice}", headers=out)
        log("tool", "tools/call get-invoice-status", trace, span, parent, t0, code, tool="get-invoice-status",
            arguments={"invoiceId": invoice}, case_id=case_of(bag))
        body = json.dumps({"jsonrpc": "2.0", "id": req["id"], "result": {"resultType": "complete", "isError": code != 200,
                           "content": [{"type": "text", "text": "ok" if code == 200 else "The invoice system did not answer."}]}}).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)

def agent_run(invoice, send_header):
    t0 = time.time(); trace = new_trace(); span = new_span(); tp = f"00-{trace}-{span}-01"
    meta = {"io.modelcontextprotocol/protocolVersion": "2026-07-28", "traceparent": tp, "baggage": f"case.id={invoice}"}
    body = {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": {"name": "get-invoice-status", "arguments": {"invoiceId": invoice}, "_meta": meta}}
    hdr = {"traceparent": tp} if send_header else {}
    code, res = call(f"http://127.0.0.1:{PORTS['tool']}/mcp", body, hdr)
    failed = bool(res.get("result", {}).get("isError"))
    log("agent", "agent run", trace, span, None, t0, "failed" if failed else "ok", case_id=invoice)

def main():
    for name, h in (("tool", Tool), ("api", Api), ("backend", Backend)):
        ThreadingHTTPServer.request_queue_size = 128
        s = ThreadingHTTPServer(("127.0.0.1", PORTS[name]), h); threading.Thread(target=s.serve_forever, daemon=True).start()
    time.sleep(0.3)
    invoices = [f"INV-{2020 + i}" for i in range(20)]
    FAIL = "INV-2031"                                         # its vendor, V-7731, fails at the backend
    print("20 agent runs at once per mode. One invoice fails at the backend, and the API retries it once.")
    print("The failing run has 5 spans: agent, tool, API, and two backend calls.\n")
    print("%-9s %-24s %-22s %-24s" % ("mode", "found by the trace id", "parent links that hold", "found by the invoice no."))
    keep = None
    for mode in ("none", "old", "old+hdr", "v2"):
        MODE["m"] = mode
        ts = [threading.Thread(target=agent_run, args=(inv, mode == "old+hdr")) for inv in invoices]
        [t.start() for t in ts]; [t.join() for t in ts]
        lines = [l for l in LOG if l["mode"] == mode]
        a = next(l for l in lines if l["layer"] == "agent" and l["case_id"] == FAIL)
        # the five spans that really belong to the failing run (known here because the script made them)
        truth = [a] + [l for l in lines if l["layer"] == "tool" and l["arguments"]["invoiceId"] == FAIL] \
                    + [l for l in lines if l["layer"] == "api" and l["path"].endswith(FAIL)] \
                    + [l for l in lines if l["layer"] == "backend" and l["vendor"] == "V-7731"]
        by_trace = [l for l in truth if a["trace_id"] in str(l["trace_id"])]
        ids = {l["span_id"]: l for l in truth}
        want = {"tool": "agent", "api": "tool", "backend": "api"}
        links = sum(1 for l in truth if l["layer"] != "agent" and l["parent_span_id"] in ids
                    and ids[l["parent_span_id"]]["layer"] == want[l["layer"]])
        by_case = [l for l in truth if FAIL in json.dumps(l)]
        print("%-9s %-24s %-22s %-24s" % (mode, f"{len(by_trace)} of {len(truth)} spans", f"{links} of {len(truth) - 1}", f"{len(by_case)} of {len(truth)} spans"))
        if mode == "v2": keep = sorted(truth, key=lambda l: l["start_ms"])
    print("\nv2, the failing run, as a waterfall (ms from the start of the agent span):")
    base = keep[0]["start_ms"]
    for l in keep:
        print("  %-8s %-30s start %6.1f  took %6.1f  status %-6s parent %s" % (l["layer"], l["span_name"], l["start_ms"] - base, l["ms"], l["status"], (l["parent_span_id"] or "-")[:8]))
    print("\none log line from the backend in v2:")
    print(" ", json.dumps({k: keep[-1][k] for k in ("layer", "span_name", "trace_id", "span_id", "parent_span_id", "status", "case_id")}))
    json.dump(keep, open("waterfall.json", "w"), indent=1)

if __name__ == "__main__": main()
