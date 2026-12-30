"""A small agent registry with the rules a team would want to govern it by.

Standard library only. NOT Agent Fabric, NOT Anypoint Exchange and NOT an A2A SDK.
Three agents serve A2A 1.0 agent cards on localhost. The registry is a Python
class in the same process. Its rules are mine: A2A does not define a registry API.

Rules
  - an entry needs an owner, and a card with the fields A2A 1.0 requires
  - a new entry is pending until someone other than the submitter approves it
  - only approved entries are returned by search
  - the same version cannot be registered twice with different content
  - removing a skill or an interface is a breaking change and needs a new major version
  - the registry can compare what it holds with what the agent serves today
"""
import copy, hashlib, json, threading, time, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

REQUIRED = ["name", "description", "version", "supportedInterfaces", "capabilities", "defaultInputModes", "defaultOutputModes", "skills"]

def card(name, desc, port, version, skills):
    return {"name": name, "description": desc, "version": version,
            "supportedInterfaces": [{"url": f"http://127.0.0.1:{port}/a2a", "protocolBinding": "JSONRPC", "protocolVersion": "1.0"}],
            "capabilities": {"streaming": False, "pushNotifications": False},
            "defaultInputModes": ["text/plain"], "defaultOutputModes": ["text/plain", "application/json"],
            "skills": skills}
def skill(sid, name, desc, tags, example): return {"id": sid, "name": name, "description": desc, "tags": tags, "examples": [example]}

BOOK = skill("book-pickup", "Book a pickup", "Books a carrier pickup for one shipment. Needs a shipment id and a pickup date.", ["logistics", "booking"], "Book a pickup for SHP-4471 on 2027-01-06")
HOURS = skill("pickup-hours", "Pickup hours", "Answers when a carrier collects at a given site.", ["logistics"], "When does the carrier collect at the Dallas site?")
CANCEL = skill("cancel-pickup", "Cancel a pickup", "Cancels a booked pickup by confirmation number.", ["logistics", "booking"], "Cancel pickup PU-4471")
DOCS = skill("customs-docs", "Prepare customs documents", "Builds the commercial invoice and packing list for one export shipment.", ["customs", "documents"], "Prepare customs documents for SHP-4471")
RATES = skill("rate-shop", "Compare carrier rates", "Returns carrier rates for a lane and weight.", ["logistics", "rates"], "Rates for 200 kg Dallas to Monterrey")

LIVE = {  # what each agent serves today, by port
    8791: card("Carrier Booking Agent", "Books carrier pickups for shipments.", 8791, "1.0.0", [BOOK, HOURS]),
    8792: card("Customs Documents Agent", "Prepares export documents for shipments.", 8792, "1.0.0", [DOCS]),
    8793: card("Rate Shopping Agent", "Compares carrier rates.", 8793, "0.3.0", [RATES]),
}

class Agent(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        if self.path != "/.well-known/agent-card.json": self.send_response(404); self.end_headers(); return
        b = json.dumps(LIVE[self.server.server_port]).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)

def fetch_card(port):
    with urllib.request.urlopen(f"http://127.0.0.1:{port}/.well-known/agent-card.json", timeout=5) as r: return json.loads(r.read())
digest = lambda c: hashlib.sha256(json.dumps(c, sort_keys=True).encode()).hexdigest()[:12]
major = lambda v: int(v.split(".")[0])

class Refused(Exception): pass

class Registry:
    def __init__(self): self.entries = {}; self.log = []
    def _note(self, what, key, by, detail=""): self.log.append((what, key, by, detail))
    def _check_card(self, c):
        missing = [f for f in REQUIRED if not c.get(f)]
        if missing: raise Refused("card is missing: " + ", ".join(missing))
        for old in ("url", "preferredTransport", "protocolVersion"):
            if old in c: raise Refused(f"card has the 0.3 field '{old}'")
        for s in c["skills"]:
            miss = [f for f in ("id", "name", "description") if not s.get(f)] + ([] if s.get("tags") else ["tags"])
            if miss: raise Refused(f"skill '{s.get('id') or s.get('name')}' is missing: " + ", ".join(miss))
    def register(self, key, c, owner, contact, by):
        try:
            if not owner or not contact: raise Refused("an entry needs an owning team and a contact")
            self._check_card(c)
            e = self.entries.setdefault(key, {"owner": owner, "contact": contact, "versions": {}, "listed": None})
            if e["owner"] != owner: raise Refused(f"'{key}' belongs to {e['owner']}")
            v = c["version"]
            if v in e["versions"]:
                if e["versions"][v]["digest"] == digest(c): raise Refused(f"version {v} is already registered, unchanged")
                raise Refused(f"version {v} is already registered with different content; change the version")
            if e["listed"]:
                cur = e["versions"][e["listed"]]["card"]
                gone = [s["id"] for s in cur["skills"] if s["id"] not in {x["id"] for x in c["skills"]}]
                gone_if = [i["url"] for i in cur["supportedInterfaces"] if i["url"] not in {x["url"] for x in c["supportedInterfaces"]}]
                if (gone or gone_if) and major(v) == major(e["listed"]):
                    raise Refused(f"removes {'skill ' + ', '.join(gone) if gone else 'interface ' + ', '.join(gone_if)}: a breaking change needs version {major(e['listed']) + 1}.0.0 or higher")
            e["versions"][v] = {"card": copy.deepcopy(c), "digest": digest(c), "status": "pending", "submitted_by": by, "approved_by": None}
            self._note("registered", f"{key} {v}", by, "pending review"); return f"accepted as pending: {key} {v}"
        except Refused as r:
            self._note("refused", key, by, str(r)); raise
    def approve(self, key, v, by):
        e = self.entries[key]; ver = e["versions"][v]
        if ver["submitted_by"] == by: self._note("refused", f"{key} {v}", by, "self-approval"); raise Refused("the submitter cannot approve their own entry")
        ver["status"] = "approved"; ver["approved_by"] = by
        if e["listed"] and e["listed"] != v: e["versions"][e["listed"]]["status"] = "superseded"
        e["listed"] = v; self._note("approved", f"{key} {v}", by); return f"approved and listed: {key} {v}"
    def search(self, tag=None, text=None, skill_id=None):
        out = []
        for key, e in self.entries.items():
            if not e["listed"]: continue
            c = e["versions"][e["listed"]]["card"]
            for s in c["skills"]:
                if ((tag and tag in s["tags"]) or (skill_id and s["id"] == skill_id)
                        or (text and text.lower() in (s["name"] + " " + s["description"]).lower())):
                    out.append(f"{c['name']} {c['version']} / {s['id']} (owner: {e['owner']})")
        return out
    def drift(self, ports):
        held = {}
        for key, e in self.entries.items():
            if e["listed"]:
                c = e["versions"][e["listed"]]["card"]; held[c["supportedInterfaces"][0]["url"]] = (key, c)
        report = []
        for p in ports:
            live = fetch_card(p); url = live["supportedInterfaces"][0]["url"]
            if url not in held: report.append(f"port {p}: '{live['name']}' serves a card and is not in the registry"); continue
            key, c = held[url]
            if digest(c) == digest(live): report.append(f"port {p}: {key} matches what is registered"); continue
            extra = sorted({s["id"] for s in live["skills"]} - {s["id"] for s in c["skills"]})
            gone = sorted({s["id"] for s in c["skills"]} - {s["id"] for s in live["skills"]})
            why = "; ".join(x for x in [f"serves version {live['version']}, registry lists {c['version']}" if live["version"] != c["version"] else "same version number",
                                        f"skills not registered: {', '.join(extra)}" if extra else "", f"registered skills gone: {', '.join(gone)}" if gone else ""] if x)
            report.append(f"port {p}: {key} has DRIFTED ({why})")
        return report

def step(n, what, fn):
    try: out = fn()
    except Refused as r: out = "refused: " + str(r)
    if isinstance(out, list) and what.startswith("compare"): out = f"{len(out)} hosts checked" + "".join("\n        " + x for x in out)
    elif isinstance(out, list): out = (f"{len(out)} found" + "".join("\n        " + x for x in out)) if out else "0 found"
    print(f"{n:>2}. {what}\n      -> {out}")

def main():
    for p in LIVE: threading.Thread(target=ThreadingHTTPServer(("127.0.0.1", p), Agent).serve_forever, daemon=True).start()
    time.sleep(0.2); R = Registry(); c1 = fetch_card(8791)
    step(1, "logistics registers the Carrier Booking Agent 1.0.0, read from its own URL", lambda: R.register("carrier-booking", c1, "logistics", "logistics-agents@example.com", "asha"))
    step(2, "an orchestrator searches for the tag 'booking'", lambda: R.search(tag="booking"))
    step(3, "asha approves her own entry", lambda: R.approve("carrier-booking", "1.0.0", "asha"))
    step(4, "ravi, a reviewer, approves it", lambda: R.approve("carrier-booking", "1.0.0", "ravi"))
    step(5, "the same search again", lambda: R.search(tag="booking"))
    c2 = fetch_card(8792)
    step(6, "the Customs Documents Agent is registered with no owner", lambda: R.register("customs-docs", c2, "", "", "lena"))
    bad = copy.deepcopy(c2); bad["skills"][0].pop("tags")
    step(7, "with an owner, but the skill has no tags", lambda: R.register("customs-docs", bad, "trade-compliance", "trade-agents@example.com", "lena"))
    step(8, "with an owner and a complete card, then approved by ravi", lambda: R.register("customs-docs", c2, "trade-compliance", "trade-agents@example.com", "lena") + " | " + R.approve("customs-docs", "1.0.0", "ravi"))
    edited = copy.deepcopy(c1); edited["description"] = "Books and cancels carrier pickups."
    step(9, "carrier-booking 1.0.0 again, with a changed description", lambda: R.register("carrier-booking", edited, "logistics", "logistics-agents@example.com", "asha"))
    v11 = copy.deepcopy(c1); v11["version"] = "1.1.0"; v11["skills"].append(CANCEL)
    step(10, "carrier-booking 1.1.0, which adds a skill", lambda: R.register("carrier-booking", v11, "logistics", "logistics-agents@example.com", "asha"))
    step(11, "search for the new skill before 1.1.0 is approved", lambda: R.search(skill_id="cancel-pickup"))
    step(12, "ravi approves 1.1.0, and the search again", lambda: R.approve("carrier-booking", "1.1.0", "ravi") + " | " + str(len(R.search(skill_id="cancel-pickup"))) + " found")
    v12 = copy.deepcopy(v11); v12["version"] = "1.2.0"; v12["skills"] = [s for s in v12["skills"] if s["id"] != "pickup-hours"]
    step(13, "carrier-booking 1.2.0, which drops the pickup-hours skill", lambda: R.register("carrier-booking", v12, "logistics", "logistics-agents@example.com", "asha"))
    v2 = copy.deepcopy(v12); v2["version"] = "2.0.0"
    step(14, "the same card as 2.0.0, approved by ravi", lambda: R.register("carrier-booking", v2, "logistics", "logistics-agents@example.com", "asha") + " | " + R.approve("carrier-booking", "2.0.0", "ravi"))
    step(15, "another team tries to register a new version of carrier-booking", lambda: R.register("carrier-booking", {**v2, "version": "2.1.0"}, "finance", "fin@example.com", "omar"))
    step(16, "search by free text: 'customs'", lambda: R.search(text="customs"))
    step(17, "search for the tag 'rates'", lambda: R.search(tag="rates"))
    step(18, "compare the registry with what three hosts serve today", lambda: R.drift([8791, 8792, 8793]))
    e = R.entries["carrier-booking"]
    print(f"\ncarrier-booking versions: " + ", ".join(f"{v} {d['status']}" for v, d in e["versions"].items()))
    counts = {}
    for what, *_ in R.log: counts[what] = counts.get(what, 0) + 1
    print(f"registry log: {len(R.log)} entries -> {counts}")

if __name__ == "__main__": main()
