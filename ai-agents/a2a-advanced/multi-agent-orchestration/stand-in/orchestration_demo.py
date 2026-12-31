"""One orchestrator, three specialist agents, and the same three with no orchestrator.

Standard library only. NOT Agent Fabric, NOT an agent broker, NOT an A2A SDK and
NOT Mule: four small servers on localhost that answer SendMessage with the shapes
the A2A 1.0 specification describes. No model is called. Every agent is scripted.

The case: a shipment is late. Three specialists can help.
  tracking  finds where the shipment is            tools: track_shipment
  booking   books a new carrier pickup             tools: book_pickup
  notice    drafts the note to the customer        tools: draft_notice

The hand-off rules are this recipe's, carried in message.metadata. A2A does not
define them:
  caseId  the business case, the same value on every hop
  hop     how many agents deep this call is
  path    the agents the call has already passed through
The error names and codes are this stand-in's.
"""
import json, re, threading, urllib.request, uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORTS = {"desk": 8791, "tracking": 8792, "booking": 8793, "notice": 8794}
URL = lambda name: f"http://127.0.0.1:{PORTS[name]}/a2a"
TOOLS = {"tracking": ["track_shipment"], "booking": ["book_pickup"], "notice": ["draft_notice"], "desk": []}
SKILL = {"tracking": "locate", "booking": "book-pickup", "notice": "draft-notice"}

# switches the scenes turn on and off
CFG = {"max_hop": None, "check_path": False, "peers_call_peers": False, "booking_fails": False}
LOG = []                 # every SendMessage any agent received: (agent, caseId, contextId, taskId, hop, state)
CALLS = {"n": 0}
TASKS = {}               # taskId -> task, per process (all agents share it; ids are unique)
LOCK = threading.Lock()
STOP_AT = 40             # safety cut for the scenes that would not end


class Refuse(Exception):
    def __init__(self, name, msg): self.name, self.msg = name, msg


def call(target, text, meta, task_id=None):
    """One A2A SendMessage from one agent to another."""
    with LOCK:
        if CALLS["n"] >= STOP_AT: raise Refuse("CutByDemo", f"cut after {STOP_AT} calls")
        CALLS["n"] += 1
    msg = {"messageId": str(uuid.uuid4()), "role": "ROLE_USER", "parts": [{"text": text}], "metadata": meta}
    if task_id: msg["taskId"] = task_id
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "SendMessage", "params": {"message": msg}}).encode()
    req = urllib.request.Request(URL(target), body, {"Content-Type": "application/json", "A2A-Version": "1.0"})
    out = json.loads(urllib.request.urlopen(req, timeout=20).read())
    if "error" in out: raise Refuse(out["error"]["data"]["name"], out["error"]["message"])
    return out["result"]["task"]


def new_task(state, text, artifact=None):
    t = {"id": str(uuid.uuid4()), "contextId": str(uuid.uuid4()),
         "status": {"state": state, "message": {"role": "ROLE_AGENT", "parts": [{"text": text}]}}}
    if artifact: t["artifacts"] = [{"artifactId": str(uuid.uuid4()), "parts": [{"data": artifact}]}]
    TASKS[t["id"]] = t
    return t


def specialist(me, text, meta, task_id):
    """What a specialist does with a message. Its own tools only."""
    hop, path = meta.get("hop", 0), meta.get("path", [])
    if CFG["max_hop"] is not None and hop > CFG["max_hop"]:
        raise Refuse("DepthLimit", f"hop {hop} is over the limit of {CFG['max_hop']}")
    if CFG["check_path"] and me in path:
        raise Refuse("LoopDetected", f"{me} is already in the path {' > '.join(path)}")
    nxt = {**meta, "hop": hop + 1, "path": path + [me]}
    want = re.search(r"use (\w+)", text)
    if want and want.group(1) not in TOOLS[me]:
        return new_task("TASK_STATE_REJECTED", f"{me} has no tool called {want.group(1)}")
    if me == "tracking":
        if CFG["peers_call_peers"]:                       # no orchestrator: asks a colleague directly
            call("booking", "is a pickup booked for SHP-4471?", nxt)
        return new_task("TASK_STATE_COMPLETED", "SHP-4471 is at the Leeds depot, missed its pickup.",
                        {"shipmentId": "SHP-4471", "at": "Leeds depot", "tool": "track_shipment"})
    if me == "booking":
        if CFG["booking_fails"]:
            return new_task("TASK_STATE_FAILED", "carrier system did not answer")
        if CFG["peers_call_peers"]:
            call("tracking", "where is SHP-4471 right now?", nxt)
            return new_task("TASK_STATE_COMPLETED", "pickup booked")
        if task_id:                                       # the follow-up that carries the date
            t = TASKS[task_id]; date = re.search(r"\d{4}-\d{2}-\d{2}", text).group()
            t["status"] = {"state": "TASK_STATE_COMPLETED", "message": {"role": "ROLE_AGENT", "parts": [{"text": f"Pickup booked for {date}."}]}}
            t["artifacts"] = [{"artifactId": str(uuid.uuid4()), "parts": [{"data": {"pickupDate": date, "confirmation": "PU-4471", "tool": "book_pickup"}}]}]
            return t
        if not re.search(r"\d{4}-\d{2}-\d{2}", text):
            return new_task("TASK_STATE_INPUT_REQUIRED", "Which date should I book the pickup for?")
        return new_task("TASK_STATE_COMPLETED", "pickup booked", {"confirmation": "PU-4471", "tool": "book_pickup"})
    if me == "notice":
        if CFG["peers_call_peers"]:
            call("tracking", "where is SHP-4471 right now?", nxt)
        return new_task("TASK_STATE_COMPLETED", "Notice drafted.", {"draft": "Your shipment SHP-4471 will be collected on the new date.", "tool": "draft_notice"})


def make_handler(me):
    class H(BaseHTTPRequestHandler):
        def log_message(self, *a): pass
        def do_POST(self):
            req = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            m = req["params"]["message"]; meta = m.get("metadata") or {}
            try:
                text = " ".join(p.get("text", "") for p in m["parts"])
                task = specialist(me, text, meta, m.get("taskId"))
                with LOCK: LOG.append((me, meta.get("caseId"), task["contextId"], task["id"], meta.get("hop", 0), task["status"]["state"]))
                out = {"jsonrpc": "2.0", "id": req["id"], "result": {"task": task}}
            except Refuse as r:
                with LOCK: LOG.append((me, meta.get("caseId"), None, None, meta.get("hop", 0), "refused: " + r.name))
                out = {"jsonrpc": "2.0", "id": req["id"], "error": {"code": -32000, "message": r.msg, "data": {"name": r.name}}}
            b = json.dumps(out).encode()
            self.send_response(200); self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    return H


class Desk:
    """The orchestrator. It holds no tools. It holds the plan, the ledger and the limits."""
    def __init__(self, case_id, allowed=("tracking", "booking", "notice"), budget=6, send_case=True):
        self.case, self.allowed, self.budget, self.send_case = case_id, allowed, budget, send_case
        self.context = str(uuid.uuid4())                  # the desk's own contextId, the one its client sees
        self.ledger = []                                  # (step, agent, downstream taskId, state)

    def hand_off(self, agent, text, task_id=None):
        if agent not in self.allowed: raise Refuse("NotInPlan", f"{agent} is not an agent this desk may call")
        if len(self.ledger) >= self.budget: raise Refuse("BudgetSpent", f"the case has used its {self.budget} hand-offs")
        meta = {"hop": 1, "path": ["desk"]}
        if self.send_case: meta["caseId"] = self.case
        task = call(agent, text, meta, task_id)
        self.ledger.append((len(self.ledger) + 1, agent, task["id"], task["status"]["state"]))
        return task

    def run(self, date=None):
        """tracking, then booking, then notice. Stops at the first step that does not complete."""
        t = self.hand_off("tracking", "where is SHP-4471?")
        if t["status"]["state"] != "TASK_STATE_COMPLETED": return "stopped at tracking"
        t = self.hand_off("booking", "book a new pickup for SHP-4471" + (f" on {date}" if date else ""))
        if t["status"]["state"] == "TASK_STATE_INPUT_REQUIRED":
            return ("needs input", t)
        if t["status"]["state"] != "TASK_STATE_COMPLETED": return "stopped at booking: " + t["status"]["state"]
        t = self.hand_off("notice", "draft the customer notice for SHP-4471")
        return "done" if t["status"]["state"] == "TASK_STATE_COMPLETED" else "stopped at notice"


def reset(**cfg):
    CFG.update({"max_hop": None, "check_path": False, "peers_call_peers": False, "booking_fails": False}); CFG.update(cfg)
    LOG.clear(); CALLS["n"] = 0


def group_chat():
    """No orchestrator: a client sends the problem to one agent and the agents ask each other."""
    try:
        call("notice", "SHP-4471 is late, sort it out", {"caseId": "CASE-9", "hop": 1, "path": ["client"]})
        return "ended by itself"
    except Refuse as r:
        return r.name
    except Exception as e:                                # the refusal comes back through several agents
        return "error passed back up the chain"


def last_refusal():
    r = [l[5] for l in LOG if str(l[5]).startswith("refused")]
    return r[0] if r else "none"


if __name__ == "__main__":
    for name in ("tracking", "booking", "notice"):
        s = ThreadingHTTPServer(("127.0.0.1", PORTS[name]), make_handler(name)); s.request_queue_size = 64
        threading.Thread(target=s.serve_forever, daemon=True).start()
    n = 0
    def step(what, got):
        global n; n += 1; print(f"{n:>2}. {what}\n      {got}")

    reset(); d = Desk("CASE-1")
    step("The desk runs the plan with a date: tracking, booking, notice", f"{d.run('2027-01-06')}; hand-offs {len(d.ledger)}; calls between agents {CALLS['n']}")
    step("Each specialist made its own contextId and taskId", f"{len({l[2] for l in LOG})} context ids for one case, none equal to the desk's own: {d.context not in {l[2] for l in LOG}}")
    step("Find the case in the specialists' logs by the desk's contextId", f"{sum(1 for l in LOG if l[2] == d.context)} of {len(LOG)} entries")
    step("Find it by the case ID carried in metadata", f"{sum(1 for l in LOG if l[1] == 'CASE-1')} of {len(LOG)} entries")

    reset(); d = Desk("CASE-2", send_case=False); d.run("2027-01-06")
    step("The same run with no case ID on the hand-offs", f"{sum(1 for l in LOG if l[1] == 'CASE-2')} of {len(LOG)} entries can be tied to the case")

    reset(); d = Desk("CASE-3"); r = d.run()
    step("The plan with no date: booking asks a question", f"{r[0]}; the desk holds booking's task id, the client holds only the desk's")
    t = d.hand_off("booking", "2027-01-06", task_id=r[1]["id"]); t2 = d.hand_off("notice", "draft the customer notice for SHP-4471")
    step("The desk passes the date to booking on the same task, then goes on", f"booking {t['status']['state']}, notice {t2['status']['state']}; hand-offs {len(d.ledger)}")

    reset(booking_fails=True); d = Desk("CASE-4")
    step("Booking fails", f"{d.run()}; notice was called {sum(1 for l in LOG if l[0] == 'notice')} times")

    reset(); d = Desk("CASE-5"); t = d.hand_off("tracking", "use book_pickup for SHP-4471")
    step("The desk asks tracking to use booking's tool", f"{t['status']['state']}: {t['status']['message']['parts'][0]['text']}")
    step("Tools the desk holds itself", f"{len(TOOLS['desk'])}; tracking {TOOLS['tracking']}, booking {TOOLS['booking']}, notice {TOOLS['notice']}")

    reset(); d = Desk("CASE-6", allowed=("tracking", "booking"))
    try: d.hand_off("notice", "draft a notice"); got = "sent"
    except Refuse as r: got = f"refused before any call: {r.name}"
    step("A desk whose plan lists two agents tries to call the third", f"{got}; calls {CALLS['n']}")

    reset(); d = Desk("CASE-7", budget=4); res = []
    for i in range(6):
        try: d.hand_off("tracking", "where is SHP-4471?"); res.append("ok")
        except Refuse as r: res.append(r.name)
    step("A desk with a budget of 4 hand-offs is asked for 6", f"{res.count('ok')} sent, then {res[-1]}")

    reset(peers_call_peers=True)
    how = group_chat()
    step("No orchestrator: each agent may ask the others", f"did not end; cut at {CALLS['n']} calls between agents ({how})")
    reset(peers_call_peers=True, max_hop=5); group_chat()
    step("The same, with a depth limit of 5 hops", f"{last_refusal()} on call {CALLS['n']}")
    reset(peers_call_peers=True, check_path=True); group_chat()
    step("The same, each agent refusing a call that has already passed through it", f"{last_refusal()} on call {CALLS['n']}")
