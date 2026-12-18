%dw 2.0
output application/json

// One refund, sent four times by a caller that timed out and kept trying.
// How many refunds does the backend create?
//
// payload: { calls: [{ t, note }], backendTakes }   times in seconds
// Three setups: no key at all, a key remembered for 5 minutes, a key
// remembered for 24 hours. Every call is the same request, so this script
// only tracks the key and the clock (idempotency-decision.dwl has the
// fingerprint check).

fun run(calls: Array, takes: Number, ttl: Number | Null) =
    calls reduce ((c, acc = { rec: null, writes: 0, log: [] }) -> do {
        var r = acc.rec
        var live = ttl != null and r != null and (c.t - r.startedAt) <= ttl
        var outcome =
            if (!live) "write"
            else if (c.t < r.startedAt + takes) "409 still running"
            else "replay stored result"
        ---
        {
            rec: if (outcome == "write") { startedAt: c.t } else r,
            writes: acc.writes + (if (outcome == "write") 1 else 0),
            log: acc.log + { t: c.t, call: c.note, outcome: outcome }
        }
    })

var setups = [
    { name: "no key", ttl: null },
    { name: "key, 5-minute lifetime", ttl: 300 },
    { name: "key, 24-hour lifetime", ttl: 86400 }
]
---
setups map ((s) -> do {
    var out = run(payload.calls, payload.backendTakes, s.ttl)
    ---
    { setup: s.name, refundsCreated: out.writes, calls: out.log }
})
