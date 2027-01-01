"""What a calling agent does when the other agent fails, is slow, or says nothing.

Standard library only. NOT Agent Fabric, NOT an agent broker, NOT an A2A SDK and
NOT Mule: small servers on localhost that answer SendMessage, GetTask and
CancelTask with the shapes the A2A 1.0 specification describes. No model is
called. Every agent is scripted, and the clock is real but short: the caller
waits 0.3 s, a slow agent takes 0.6 s.

The case: a late shipment. `booking` books a carrier pickup (a real-world effect
in this demo: an entry in PICKUPS). `notice` drafts the note to the customer.
`booking-b` is a second carrier's agent, the "fallback" of the v1.0 recipe.

The decisions in decide(), the outcome record and the compensation step are this
recipe's rules. A2A defines the task states and the errors, not what to do next.
"""
import json, threading, time, urllib.request, uuid, socket
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORTS = {"booking": 8801, "booking-b": 8802, "notice": 8803}
TIMEOUT = 0.3
TERMINAL = {"TASK_STATE_COMPLETED", "TASK_STATE_FAILED", "TASK_STATE_CANCELED", "TASK_STATE_REJECTED"}
PICKUPS, NOTICES = [], []            # what is true in the world
TASKS, BY_MESSAGE = {}, {}
LOCK = threading.Lock()
# how each agent behaves in the current scene
CFG = {}


def reset(**cfg):
    time.sleep(0.8)                  # let any slow work from the last scene finish
    CFG.clear(); CFG.update({"delay": 0.0, "dedupe": False, "booking": "ok", "notice": "ok", "undo": "ok"}); CFG.update(cfg)
    PICKUPS.clear(); NOTICES.clear(); TASKS.clear(); BY_MESSAGE.clear()


class A2AError(Exception):
    def __init__(self, name, msg): self.name, self.msg = name, msg


def status(task, state, text="", **meta):
    task["status"] = {"state": state, "message": {"role": "ROLE_AGENT", "parts": [{"text": text}]}}
    if meta: task["metadata"] = meta


def do_booking(me, task, text):
    """The work. The effect happens first, the answer second: that is what a timeout hides."""
    time.sleep(CFG["delay"])
    with LOCK:
        if task.get("cancel"): return status(task, "TASK_STATE_CANCELED", "canceled before the pickup was booked")
        if CFG["booking"] == "failed-retryable": return status(task, "TASK_STATE_FAILED", "carrier system busy", retryable=True)
        if CFG["booking"] == "failed": return status(task, "TASK_STATE_FAILED", "no carrier serves this postcode", retryable=False)
        if CFG["booking"] == "rejected": return status(task, "TASK_STATE_REJECTED", "booking is outside this agent's hours")
        ref = f"PU-{len(PICKUPS) + 1}-{me}"
        PICKUPS.append(ref)
        task["artifacts"] = [{"artifactId": str(uuid.uuid4()), "parts": [{"data": {"pickup": ref}}]}]
        status(task, "TASK_STATE_COMPLETED", f"pickup {ref} booked")


def handle(me, method, params):
    if method == "GetTask":
        t = TASKS.get(params["id"])
        if not t: raise A2AError("TaskNotFoundError", "no task with that id")
        return t
    if method == "CancelTask":
        t = TASKS.get(params["id"])
        if not t: raise A2AError("TaskNotFoundError", "no task with that id")
        with LOCK:
            if t["status"]["state"] in TERMINAL: raise A2AError("TaskNotCancelableError", f"the task is {t['status']['state']}")
            t["cancel"] = True; status(t, "TASK_STATE_CANCELED", "canceled by the caller")
        return t
    m = params["message"]; text = m["parts"][0]["text"]
    if CFG["dedupe"] and m["messageId"] in BY_MESSAGE:            # the same message again: the same task
        t = BY_MESSAGE[m["messageId"]]
        while t["status"]["state"] not in TERMINAL: time.sleep(0.02)
        return t
    t = {"id": str(uuid.uuid4()), "contextId": str(uuid.uuid4())}; status(t, "TASK_STATE_WORKING")
    TASKS[t["id"]] = t; BY_MESSAGE[m["messageId"]] = t
    if me == "notice":
        if CFG["notice"] == "failed": status(t, "TASK_STATE_FAILED", "template service down", retryable=False)
        elif CFG["notice"] == "failed-once" and not CFG.get("_n"): CFG["_n"] = 1; status(t, "TASK_STATE_FAILED", "template service busy", retryable=True)
        else: NOTICES.append(text); status(t, "TASK_STATE_COMPLETED", "notice drafted")
        return t
    if text.startswith("cancel pickup"):                           # the compensating skill
        ref = text.split()[-1]
        if CFG["undo"] == "failed": status(t, "TASK_STATE_FAILED", "carrier will not cancel within 2 hours of pickup", retryable=False)
        else:
            with LOCK:
                if ref in PICKUPS: PICKUPS.remove(ref)
            status(t, "TASK_STATE_COMPLETED", f"pickup {ref} cancelled")
        return t
    if (params.get("configuration") or {}).get("returnImmediately"):
        threading.Thread(target=do_booking, args=(me, t, text), daemon=True).start()
        return json.loads(json.dumps(t))
    do_booking(me, t, text)
    return t


def make_handler(me):
    class H(BaseHTTPRequestHandler):
        def log_message(self, *a): pass
        def do_POST(self):
            req = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            try: out = {"jsonrpc": "2.0", "id": 1, "result": {"task": handle(me, req["method"], req["params"])}}
            except A2AError as e: out = {"jsonrpc": "2.0", "id": 1, "error": {"code": -32000, "message": e.msg, "data": {"name": e.name}}}
            b = json.dumps(out, default=str).encode()
            try:
                self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
            except OSError: pass                                   # the caller hung up
    return H


def rpc(agent, method, params, timeout=TIMEOUT):
    """Returns ('task', task) | ('error', name) | ('no_answer', None)."""
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode()
    req = urllib.request.Request(f"http://127.0.0.1:{PORTS[agent]}/a2a", body, {"Content-Type": "application/json", "A2A-Version": "1.0"})
    try: out = json.loads(urllib.request.urlopen(req, timeout=timeout).read())
    except (socket.timeout, TimeoutError, urllib.error.URLError): return "no_answer", None
    if "error" in out: return "error", out["error"]["data"]["name"]
    return "task", out["result"]["task"]


def send(agent, text, message_id=None, immediate=False, timeout=TIMEOUT):
    p = {"message": {"messageId": message_id or str(uuid.uuid4()), "role": "ROLE_USER", "parts": [{"text": text}]}}
    if immediate: p["configuration"] = {"returnImmediately": True}
    return rpc(agent, "SendMessage", p, timeout)


def decide(kind, task, attempts, max_retries=2, someone_can_answer=False):
    """What the caller does next. This recipe's rule, not A2A's."""
    if kind == "no_answer": return "ask: GetTask if there is a task id, else resend the same messageId"
    if kind == "error": return "person"
    s = task["status"]["state"]
    if s == "TASK_STATE_COMPLETED": return "go on"
    if s == "TASK_STATE_WORKING": return "wait, then cancel at the deadline"
    if s == "TASK_STATE_FAILED":
        if (task.get("metadata") or {}).get("retryable") and attempts <= max_retries: return "retry"
        return "compensate earlier steps, then person"
    if s == "TASK_STATE_REJECTED": return "person: the same request will be rejected again"
    if s == "TASK_STATE_CANCELED": return "compensate earlier steps, record canceled"
    if s in ("TASK_STATE_INPUT_REQUIRED", "TASK_STATE_AUTH_REQUIRED"): return "answer it" if someone_can_answer else "person"
    return "person"


def run_case(case, compensate=True):
    """booking, then notice. Returns the outcome record."""
    rec = {"caseId": case, "steps": [], "compensation": [], "outcome": None}
    kind, t = send("booking", "book a pickup for SHP-4471", timeout=2)
    rec["steps"].append({"agent": "booking", "taskId": t["id"], "state": t["status"]["state"]})
    if t["status"]["state"] != "TASK_STATE_COMPLETED":
        rec["outcome"] = "NEEDS_PERSON"; return rec
    ref = t["artifacts"][0]["parts"][0]["data"]["pickup"]
    for attempt in (1, 2, 3):
        kind, n = send("notice", f"tell the customer about {ref}", timeout=2)
        rec["steps"].append({"agent": "notice", "taskId": n["id"], "state": n["status"]["state"], "attempt": attempt})
        if decide(kind, n, attempt) != "retry": break
    if n["status"]["state"] == "TASK_STATE_COMPLETED":
        rec["outcome"] = "COMPLETED"; return rec
    if not compensate:
        rec["outcome"] = "STOPPED"; return rec
    kind, u = send("booking", f"cancel pickup {ref}", timeout=2)
    rec["compensation"].append({"agent": "booking", "undoes": ref, "taskId": u["id"], "state": u["status"]["state"]})
    done = u["status"]["state"] == "TASK_STATE_COMPLETED"
    rec["outcome"] = "COMPENSATED" if done else "NEEDS_PERSON"
    if not done: rec["stillTrue"] = [f"pickup {ref} is booked", "the customer has not been told"]
    return rec


if __name__ == "__main__":
    for name in PORTS:
        s = ThreadingHTTPServer(("127.0.0.1", PORTS[name]), make_handler(name)); s.request_queue_size = 64
        threading.Thread(target=s.serve_forever, daemon=True).start()
    n = 0
    def step(what, got):
        global n; n += 1; print(f"{n:>2}. {what}\n      {got}")
    world = lambda: f"pickups booked {len(PICKUPS)}, notices drafted {len(NOTICES)}"

    reset(); kind, t = send("booking", "book a pickup for SHP-4471")
    step("Booking answers in time", f"{t['status']['state']}; {world()}")

    reset(delay=0.6); kind, t = send("booking", "book a pickup for SHP-4471"); time.sleep(0.5)
    step("Booking takes 0.6 s, the caller waits 0.3 s", f"the caller got: {kind}; it holds a task id: {t is not None}; {world()}")

    reset(delay=0.6); tries = 0
    for _ in range(4):                                             # the first call and three retries
        tries += 1; kind, t = send("booking", "book a pickup for SHP-4471")
        if kind == "task": break
    if kind != "task": send("booking-b", "book a pickup for SHP-4471", timeout=2)
    time.sleep(0.7)
    step("What v1.0 of this recipe did: retry three times, then a fallback agent", f"calls to the first agent {tries}, then the fallback; {world()}")

    reset(delay=0.6, dedupe=True); mid = str(uuid.uuid4())
    k1, _ = send("booking", "book a pickup for SHP-4471", mid); k2, t = send("booking", "book a pickup for SHP-4471", mid, timeout=2)
    step("Resend with the same messageId to an agent that recognises it", f"first call {k1}, second call {t['status']['state']}; {world()}")

    reset(delay=0.6, dedupe=False); mid = str(uuid.uuid4())
    k1, _ = send("booking", "book a pickup for SHP-4471", mid); k2, t = send("booking", "book a pickup for SHP-4471", mid, timeout=2); time.sleep(0.4)
    step("The same, to an agent that does not", f"first call {k1}, second call {t['status']['state']}; {world()}")

    reset(delay=0.6); kind, t = send("booking", "book a pickup for SHP-4471", immediate=True); first = t["status"]["state"]; polls = 0
    while t["status"]["state"] not in TERMINAL and polls < 20:
        time.sleep(0.2); polls += 1; kind, t = rpc("booking", "GetTask", {"id": t["id"]})
    step("Ask for the task back at once, then poll GetTask", f"first answer {first} with a task id; {t['status']['state']} on poll {polls}; resends 0; {world()}")

    reset(delay=30); kind, t = send("booking", "book a pickup for SHP-4471", immediate=True); time.sleep(0.5)
    kind, c = rpc("booking", "CancelTask", {"id": t["id"]})
    step("The agent is stuck. At the deadline the caller cancels", f"{c['status']['state']}; {world()}")

    reset(); kind, t = send("booking", "book a pickup for SHP-4471"); kind, c = rpc("booking", "CancelTask", {"id": t["id"]})
    step("CancelTask on a task that already completed", f"{c}; {world()}")

    reset(); outcomes = []
    for label, cfg in [("failed, retryable", {"booking": "failed-retryable"}), ("failed, not retryable", {"booking": "failed"}), ("rejected", {"booking": "rejected"})]:
        CFG.update(booking="ok"); CFG.update(cfg); kind, t = send("booking", "book a pickup for SHP-4471")
        outcomes.append(f"{label} -> {decide(kind, t, 1)}")
    outcomes.append(f"failed, retryable, third attempt -> {decide(kind, {'status': {'state': 'TASK_STATE_FAILED'}, 'metadata': {'retryable': True}}, 3)}")
    outcomes.append(f"input required, nobody there -> {decide('task', {'status': {'state': 'TASK_STATE_INPUT_REQUIRED'}}, 1)}")
    outcomes.append(f"no answer -> {decide('no_answer', None, 1)}")
    step("What the caller does for each way a step can end", "\n      ".join(outcomes))

    reset(notice="failed"); r = run_case("CASE-31", compensate=False)
    step("Booking completes, notice fails, and the caller just stops", f"outcome {r['outcome']}; {world()}")
    reset(notice="failed-once"); r = run_case("CASE-32")
    step("Notice fails once and says it can be retried", f"outcome {r['outcome']} on attempt {r['steps'][-1]['attempt']}; {world()}")
    reset(notice="failed"); r = run_case("CASE-33")
    step("Notice fails for good: the caller asks booking to cancel the pickup", f"outcome {r['outcome']}; {world()}")
    reset(notice="failed", undo="failed"); r = run_case("CASE-34")
    step("The cancellation fails too", f"outcome {r['outcome']}; {world()}")
    for s_ in r["steps"] + r["compensation"]: s_["taskId"] = s_["taskId"][:8]
    print("\nThe outcome record for the last case:\n" + json.dumps(r, indent=2))
