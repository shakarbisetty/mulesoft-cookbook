"""versioning_demo.py: three kinds of version on one scripted agent, and a consumer that checks before it switches.

A stand-in on localhost. Standard library only. It is not Agent Fabric, not an
agent broker and not an A2A SDK, and it calls no model. The agent is a quote
agent for a made-up parts supplier. Error names follow A2A 1.0; the numeric
JSON-RPC codes are left out because I did not check them.

usage: python3 versioning_demo.py
"""
import copy, hashlib, json, threading, urllib.request, urllib.error
from datetime import date
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

TODAY = [date(2027, 1, 1)]                      # the demo's clock
SUNSET = date(2027, 3, 31)
CALLS = []                                      # (interface, caller)


def quote_v1(qty):  return {"unitPrice": 12.5, "total": round(12.5 * qty, 2), "currency": "EUR"}
def quote_v1_changed(qty): return {"unitPrice": 12.5, "total": round(12.5 * qty * 1.2, 2), "currency": "EUR"}   # tax now inside total
def quote_v2(qty):  return {"unitPrice": 12.5, "net": round(12.5 * qty, 2), "tax": round(12.5 * qty * 0.2, 2),
                            "total": round(12.5 * qty * 1.2, 2), "currency": "EUR"}


class Agent:
    def __init__(self):
        self.behaviour = {"v1": quote_v1, "v2": quote_v2}
        self.cards = {
            "v1": {"name": "quote-agent", "version": "1.4.0", "description": "Quotes a price for a part and a quantity.",
                   "supportedInterfaces": [{"url": "/v1", "protocolBinding": "JSONRPC", "protocolVersion": "1.0"}],
                   "skills": [{"id": "quote", "name": "Quote", "description": "Price for a part number and quantity. Total excludes tax."}]},
            "v2": {"name": "quote-agent", "version": "2.0.0", "description": "Quotes a price for a part and a quantity.",
                   "supportedInterfaces": [{"url": "/v2", "protocolBinding": "JSONRPC", "protocolVersion": "1.0"},
                                           {"url": "/v2-legacy", "protocolBinding": "JSONRPC", "protocolVersion": "0.3"}],
                   "skills": [{"id": "quote", "name": "Quote", "description": "Price for a part number and quantity. Returns net, tax and total."}]},
        }
        self.protocols = {"/v1": {"1.0"}, "/v2": {"1.0"}, "/v2-legacy": {"0.3"}}
        self.deprecated = set()

    def etag(self, key): return '"' + hashlib.sha256(json.dumps(self.cards[key], sort_keys=True).encode()).hexdigest()[:12] + '"'


AGENT = Agent()


class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass

    def send(self, status, body=None, headers=None):
        raw = json.dumps(body).encode() if body is not None else b""
        self.send_response(status)
        for k, v in (headers or {}).items(): self.send_header(k, v)
        self.send_header("Content-Length", str(len(raw))); self.end_headers(); self.wfile.write(raw)

    def do_GET(self):                            # /v1/.well-known/agent-card.json
        key = self.path.split("/")[1]
        if key not in AGENT.cards: return self.send(404, {})
        tag = AGENT.etag(key)
        if self.headers.get("If-None-Match") == tag: return self.send(304, None, {"ETag": tag})
        self.send(200, AGENT.cards[key], {"ETag": tag, "Cache-Control": "max-age=300"})

    def do_POST(self):
        req = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        asked = self.headers.get("A2A-Version", "") or "0.3"         # an empty value means 0.3
        CALLS.append((self.path, self.headers.get("X-Caller", "unknown")))
        extra = {}
        if self.path == "/v1" and "v1" in AGENT.deprecated:
            if TODAY[0] > SUNSET:
                return self.send(410, {"error": {"name": "Gone", "message": f"quote-agent 1.x ended on {SUNSET}. Use the card at /v2/.well-known/agent-card.json"}})
            extra = {"Deprecation": "@1798761600", "Sunset": "Wed, 31 Mar 2027 23:59:59 GMT", "Link": '</v2/.well-known/agent-card.json>; rel="successor-version"'}
        if asked not in AGENT.protocols.get(self.path, set()):
            return self.send(200, {"jsonrpc": "2.0", "id": req.get("id"), "error": {
                "name": "VersionNotSupportedError",
                "message": f"A2A {asked} is not supported on this interface. Supported: {sorted(AGENT.protocols.get(self.path, []))}"}}, extra)
        key = "v1" if self.path == "/v1" else "v2"
        self.send(200, {"jsonrpc": "2.0", "id": req.get("id"), "result": AGENT.behaviour[key](req["params"]["qty"])}, {"A2A-Version": asked, **extra})


httpd = ThreadingHTTPServer(("127.0.0.1", 0), H); PORT = httpd.server_address[1]
threading.Thread(target=httpd.serve_forever, daemon=True).start()
BASE = f"http://127.0.0.1:{PORT}"


def call(path, qty, version="1.0", caller="orders-agent"):
    headers = {"Content-Type": "application/json", "X-Caller": caller}
    if version is not None: headers["A2A-Version"] = version
    req = urllib.request.Request(BASE + path, json.dumps({"jsonrpc": "2.0", "id": 1, "method": "SendMessage", "params": {"part": "P-100", "qty": qty}}).encode(), headers)
    try:
        r = urllib.request.urlopen(req); return r.status, json.loads(r.read()), dict(r.headers)
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read()), dict(e.headers)


def card(key, etag=None):
    req = urllib.request.Request(f"{BASE}/{key}/.well-known/agent-card.json", headers={"If-None-Match": etag} if etag else {})
    try:
        r = urllib.request.urlopen(req); return r.status, json.loads(r.read()), r.headers["ETag"]
    except urllib.error.HTTPError as e:
        return e.code, None, e.headers["ETag"]


def outcome(resp):
    st, body, _ = resp
    if st != 200: return f"HTTP {st} {body['error']['name']}"
    return "ok" if "result" in body else body["error"]["name"]


# the consumer's pinned examples: what it relies on, written down
PINNED = [(1, {"total": 12.5}), (4, {"total": 50.0}), (10, {"total": 125.0}), (4, {"currency": "EUR"}), (4, {"unitPrice": 12.5})]


def run_pinned(path, adapt=lambda r: r):
    passed = 0
    for qty, want in PINNED:
        got = adapt(call(path, qty)[1].get("result", {}))
        passed += all(got.get(k) == v for k, v in want.items())
    return passed


n = [0]
def scene(title, *lines):
    n[0] += 1; print(f"{n[0]:>2}. {title}")
    for l in lines: print(f"    {l}")


print("Three versions, one agent. Protocol: the A2A-Version header. Agent: 'version' in the card. Behaviour: what the skill returns.\n")

# --- the protocol version
scene("A caller sends no A2A-Version header to a 1.0 interface", f"the agent reads an empty value as 0.3: {outcome(call('/v1', 4, version=None))}")
scene("The same caller sends A2A-Version: 1.0", outcome(call("/v1", 4)))
scene("A caller asks for 1.1, which this interface does not speak", f"{outcome(call('/v1', 4, version='1.1'))}",
      "the caller reports it and stops. It does not fall back to 1.0 on its own")
ifaces = card("v2")[1]["supportedInterfaces"]
legacy = next(i for i in ifaces if i["protocolVersion"] == "0.3")
scene("One card, two protocol versions", f"interfaces in the 2.0.0 card, in order: {[(i['url'], i['protocolVersion']) for i in ifaces]}",
      f"a 0.3 caller with no header on {legacy['url']}: {outcome(call(legacy['url'], 4, version=None))}",
      f"the same caller on {ifaces[0]['url']}: {outcome(call(ifaces[0]['url'], 4, version=None))}")

# --- the agent version: the card
st, c1, tag = card("v1")
scene("The consumer keeps the card's ETag and asks again", f"first fetch: {st}, agent version {c1['version']}", f"second fetch with If-None-Match: {card('v1', tag)[0]}, nothing downloaded")

# --- behaviour changes and the card does not
before = run_pinned("/v1")
AGENT.behaviour["v1"] = quote_v1_changed                       # someone deploys: total now includes tax
st2, _, tag2 = card("v1", tag)
after = run_pinned("/v1")
scene("Overnight the agent's total starts to include tax. Nobody touches the card",
      f"card fetch with the old ETag: {st2}. Agent version still {c1['version']}",
      f"the consumer's pinned examples: {before} of {len(PINNED)} passed before, {after} of {len(PINNED)} after",
      f"a quote for 4: total was {quote_v1(4)['total']}, is now {call('/v1', 4)[1]['result']['total']}. Same field name, same type, no error")
AGENT.behaviour["v1"] = quote_v1                               # rolled back

# --- two versions side by side
CALLS.clear()
for caller, path, times in [("orders-agent", "/v1", 6), ("returns-agent", "/v1", 3), ("billing-agent", "/v2", 5)]:
    for _ in range(times): call(path, 4, caller=caller)
by = {}
for p, c in CALLS: by.setdefault(p, {}).setdefault(c, 0); by[p][c] += 1
scene("1.4.0 and 2.0.0 run side by side, each at its own URL with its own card", f"calls by interface and caller: {by}",
      f"a quote for 4 on /v1: {call('/v1', 4)[1]['result']}", f"a quote for 4 on /v2: {call('/v2', 4)[1]['result']}")

# --- deprecate with a date
AGENT.deprecated.add("v1")
_, _, h = call("/v1", 4)
scene("1.x is deprecated with a date", f"every /v1 answer now carries Deprecation: {h.get('Deprecation')}, Sunset: {h.get('Sunset')}",
      f"and a pointer: {h.get('Link')}", f"the answer itself is unchanged: {outcome(call('/v1', 4))}")
still = sorted(by["/v1"])
scene("Who still calls 1.x? The provider can name them, because callers identify themselves", f"callers seen on /v1: {still}")

# --- test before switching
raw = run_pinned("/v2")
scene("The consumer runs its pinned examples against 2.0.0 before it moves", f"unchanged: {raw} of {len(PINNED)} pass. The three that fail all read 'total'")
adapted = run_pinned("/v2", adapt=lambda r: {**r, "total": r.get("net")})
scene("The consumer changes one line, to read 'net' where it read 'total', and runs them again", f"{adapted} of {len(PINNED)} pass. Now it switches")

# --- after the date
TODAY[0] = date(2027, 4, 1)
st, body, _ = call("/v1", 4, caller="returns-agent")
scene("The day after the sunset date, a caller that never moved", f"HTTP {st}: {body['error']['message']}", f"/v2 on the same day: {outcome(call('/v2', 4))}")

httpd.shutdown()
