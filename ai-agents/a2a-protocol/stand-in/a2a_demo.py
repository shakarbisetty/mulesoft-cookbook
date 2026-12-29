"""Two agents and a minimal A2A 1.0 exchange over JSON-RPC, on localhost.

Standard library only. NOT an A2A SDK and NOT Mule: a small server that answers
with the shapes the A2A 1.0 specification describes (agent card, Task, Message,
Artifact), and a scripted client that plays the calling agent. No model is called.

The remote agent books carrier pickups. Its rules are scripted:
  - a question about hours gets a Message back, with no task
  - a booking without a date becomes a task that waits for input
  - a booking with a date completes and returns an artifact
The error names are the specification's. The numeric codes are this stand-in's
and were not checked against the specification.
"""
import json, re, threading, time, urllib.request, uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = 8781
BASE = f"http://127.0.0.1:{PORT}"
TERMINAL = {"TASK_STATE_COMPLETED", "TASK_STATE_FAILED", "TASK_STATE_CANCELED", "TASK_STATE_REJECTED"}

CARD = {
    "name": "Carrier Booking Agent",
    "description": "Books carrier pickups for shipments and answers questions about pickup hours.",
    "version": "1.0.0",
    "supportedInterfaces": [{"url": f"{BASE}/a2a", "protocolBinding": "JSONRPC", "protocolVersion": "1.0"}],
    "capabilities": {"streaming": False, "pushNotifications": False},
    "defaultInputModes": ["text/plain"],
    "defaultOutputModes": ["text/plain", "application/json"],
    "skills": [{"id": "book-pickup", "name": "Book a pickup",
                "description": "Books a carrier pickup for one shipment. Needs a shipment id and a pickup date.",
                "tags": ["logistics", "booking"], "examples": ["Book a pickup for SHP-4471 on 2027-01-06"]}],
}

TASKS = {}; LOCK = threading.Lock()
now = lambda: time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime())

class A2AError(Exception):
    def __init__(self, code, name, msg): self.code, self.name, self.msg = code, name, msg

def agent_msg(text, task=None):
    m = {"messageId": str(uuid.uuid4()), "role": "ROLE_AGENT", "parts": [{"text": text}]}
    if task: m["taskId"] = task["id"]; m["contextId"] = task["contextId"]
    return m

def set_state(task, state, text=None):
    task["status"] = {"state": state, "timestamp": now(), **({"message": agent_msg(text, task)} if text else {})}

def finish(task, shipment, date):
    task["artifacts"] = [{"artifactId": str(uuid.uuid4()), "name": "booking",
                          "parts": [{"data": {"shipmentId": shipment, "pickupDate": date, "confirmation": "PU-" + shipment[-4:]},
                                     "mediaType": "application/json"}]}]
    set_state(task, "TASK_STATE_COMPLETED", f"Pickup booked for {shipment} on {date}.")

def check_message(m):
    if not isinstance(m, dict): raise A2AError(-32602, "InvalidParams", "message is required")
    if not m.get("messageId"): raise A2AError(-32602, "InvalidParams", "message.messageId is required")
    if m.get("role") != "ROLE_USER": raise A2AError(-32602, "InvalidParams", "message.role must be ROLE_USER")
    parts = m.get("parts")
    if not isinstance(parts, list) or not parts: raise A2AError(-32602, "InvalidParams", "message.parts is required")
    for p in parts:
        if "kind" in p: raise A2AError(-32602, "InvalidParams", "part has a 'kind' field; 1.0 parts carry text, raw, url or data")
        if sum(k in p for k in ("text", "raw", "url", "data")) != 1:
            raise A2AError(-32602, "InvalidParams", "each part needs exactly one of text, raw, url, data")
    return " ".join(p.get("text", "") for p in parts)

def send_message(params):
    m = params.get("message"); text = check_message(m)
    cfg = params.get("configuration") or {}
    ship = re.search(r"SHP-\d{4}", text); date = re.search(r"\d{4}-\d{2}-\d{2}", text)
    with LOCK:
        if m.get("taskId"):                                   # a follow-up on an existing task
            task = TASKS.get(m["taskId"])
            if not task: raise A2AError(-32001, "TaskNotFoundError", "no task with that id")
            if task["status"]["state"] in TERMINAL:
                raise A2AError(-32004, "UnsupportedOperationError", "the task is in a terminal state and cannot take new messages")
            task["history"].append(m)
            if date: finish(task, task["metadata"]["shipment"], date.group())
            else: set_state(task, "TASK_STATE_INPUT_REQUIRED", "I still need a pickup date, as YYYY-MM-DD.")
            return {"task": task}
        if not ship:                                          # no work to track: answer with a Message
            return {"message": agent_msg("Pickups run Monday to Friday, 08:00 to 17:00.")}
        task = {"id": str(uuid.uuid4()), "contextId": m.get("contextId") or str(uuid.uuid4()),
                "history": [m], "metadata": {"shipment": ship.group()}}
        TASKS[task["id"]] = task
        if not date:
            set_state(task, "TASK_STATE_INPUT_REQUIRED", f"Which date should I book the pickup for {ship.group()}? Use YYYY-MM-DD.")
            return {"task": task}
        if cfg.get("returnImmediately"):                      # hand the task back now, finish in the background
            set_state(task, "TASK_STATE_WORKING")
            def later():
                time.sleep(0.6)
                with LOCK:
                    if task["status"]["state"] == "TASK_STATE_WORKING": finish(task, ship.group(), date.group())
            threading.Thread(target=later, daemon=True).start()
            return {"task": json.loads(json.dumps(task))}
        finish(task, ship.group(), date.group())
        return {"task": task}

def get_task(params):
    with LOCK:
        t = TASKS.get(params.get("id"))
        if not t: raise A2AError(-32001, "TaskNotFoundError", "no task with that id")
        return json.loads(json.dumps(t))

def cancel_task(params):
    with LOCK:
        t = TASKS.get(params.get("id"))
        if not t: raise A2AError(-32001, "TaskNotFoundError", "no task with that id")
        if t["status"]["state"] in TERMINAL: raise A2AError(-32002, "TaskNotCancelableError", "the task is already in a terminal state")
        set_state(t, "TASK_STATE_CANCELED"); return json.loads(json.dumps(t))

METHODS = {"SendMessage": send_message, "GetTask": get_task, "CancelTask": cancel_task}

class Agent(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def _send(self, obj, status=200):
        b = json.dumps(obj).encode(); self.send_response(status); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def do_GET(self):
        if self.path == "/.well-known/agent-card.json": return self._send(CARD)
        self._send({"error": "not found"}, 404)
    def do_POST(self):
        req = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        try:
            ver = self.headers.get("A2A-Version") or "0.3"    # the specification reads an empty version as 0.3
            if ver != "1.0": raise A2AError(-32009, "VersionNotSupportedError", f"this agent speaks 1.0, the request says {ver}")
            fn = METHODS.get(req.get("method"))
            if not fn: raise A2AError(-32601, "MethodNotFound", f"no method named {req.get('method')}")
            self._send({"jsonrpc": "2.0", "id": req.get("id"), "result": fn(req.get("params") or {})})
        except A2AError as e:
            self._send({"jsonrpc": "2.0", "id": req.get("id"), "error": {"code": e.code, "message": f"{e.name}: {e.msg}"}})

# ---------------- the calling agent ----------------
def http(url, body=None, headers=None):
    req = urllib.request.Request(url, data=json.dumps(body).encode() if body is not None else None,
                                 headers={"Content-Type": "application/json", **(headers or {})})
    with urllib.request.urlopen(req, timeout=5) as r: return json.loads(r.read())

class Caller:
    def __init__(self, card_url):
        self.card = http(card_url)
        self.iface = next(i for i in self.card["supportedInterfaces"] if i["protocolBinding"] == "JSONRPC" and i["protocolVersion"] == "1.0")
        self.n = 0
    def rpc(self, method, params, headers=None):
        self.n += 1
        return http(self.iface["url"], {"jsonrpc": "2.0", "id": self.n, "method": method, "params": params},
                    {"A2A-Version": "1.0"} if headers is None else headers)
    def say(self, text, task=None, **cfg):
        m = {"messageId": str(uuid.uuid4()), "role": "ROLE_USER", "parts": [{"text": text}]}
        if task: m["taskId"] = task["id"]; m["contextId"] = task["contextId"]
        return self.rpc("SendMessage", {"message": m, **({"configuration": cfg} if cfg else {})})

def show(n, what, r):
    if "error" in r: out = "refused: " + r["error"]["message"]
    elif "message" in r["result"]: out = "Message, no task: " + r["result"]["message"]["parts"][0]["text"]
    else:
        t = r["result"].get("task", r["result"]); st = t["status"]
        out = st["state"] + (" | " + st["message"]["parts"][0]["text"] if st.get("message") else "")
        if t.get("artifacts"): out += " | artifact: " + json.dumps(t["artifacts"][0]["parts"][0]["data"])
    print(f"{n:>2}. {what}\n      -> {out}")
    return r

def main():
    srv = ThreadingHTTPServer(("127.0.0.1", PORT), Agent); threading.Thread(target=srv.serve_forever, daemon=True).start(); time.sleep(0.2)
    c = Caller(f"{BASE}/.well-known/agent-card.json")
    print(f" 1. read the card\n      -> {c.card['name']}: {len(c.card['skills'])} skill ({c.card['skills'][0]['id']}), "
          f"{c.iface['protocolBinding']} {c.iface['protocolVersion']} at {c.iface['url'].replace(BASE, '')}")
    show(2, "a question: 'What are your pickup hours?'", c.say("What are your pickup hours?"))
    r = show(3, "work without a date: 'Book a pickup for SHP-4471'", c.say("Book a pickup for SHP-4471"))
    task = r["result"]["task"]
    show(4, "the answer, on the same task: '2027-01-06'", c.say("2027-01-06", task))
    show(5, "one more message to that finished task", c.say("Make it the 7th instead", task))
    r = show(6, "returnImmediately: 'Book a pickup for SHP-5120 on 2027-01-08'", c.say("Book a pickup for SHP-5120 on 2027-01-08", returnImmediately=True))
    t2 = r["result"]["task"]; polls = 0
    while True:
        polls += 1; g = c.rpc("GetTask", {"id": t2["id"]})
        if g["result"]["status"]["state"] in TERMINAL: break
        time.sleep(0.2)
    show(7, f"GetTask until it is done ({polls} calls)", g)
    r = c.say("Book a pickup for SHP-6033 on 2027-01-09", returnImmediately=True)
    show(8, "CancelTask while a third booking is working", c.rpc("CancelTask", {"id": r["result"]["task"]["id"]}))
    show(9, "CancelTask on the booking that completed", c.rpc("CancelTask", {"id": t2["id"]}))
    old = {"role": "user", "parts": [{"kind": "text", "text": "Book a pickup for SHP-4471 on 2027-01-06"}], "messageId": "m-1"}
    show(10, "a 0.3 client: method message/send, no A2A-Version header", c.rpc("message/send", {"message": old}, headers={}))
    show(11, "the same with the header added", c.rpc("message/send", {"message": old}))
    show(12, "the new method name with the 0.3 message body", c.rpc("SendMessage", {"message": old}))
    old["role"] = "ROLE_USER"
    show(13, "role fixed, the part still has kind", c.rpc("SendMessage", {"message": old}))
    with LOCK:
        states = {}
        for t in TASKS.values(): states[t["status"]["state"]] = states.get(t["status"]["state"], 0) + 1
    print(f"\ntasks on the remote agent at the end: {len(TASKS)} -> {states}")

if __name__ == "__main__": main()
