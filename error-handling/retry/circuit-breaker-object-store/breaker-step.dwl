%dw 2.0
output application/json

// One step of a circuit breaker: the state the store holds and one event in,
// the decision and the state to store out.
//
// Input (payload): one object, or an array of them
//   state      what the store holds for this backend, or null if nothing yet:
//              { status: "closed" | "open" | "half-open", failures,
//                lastFailureAt?, openedAt?, probeStartedAt? }
//   now        the clock, in seconds
//   event      "request"  a call is about to be made
//              "success"  a call came back fine
//              "failure"  a call failed
//   probe?     for success and failure: true when that call was the probe
//   errorType? for failure: the Mule error type
//   policy?    overrides for the defaults below
//
// Output:
//   decision   for a request: "call", "probe" or "reject"
//              for an outcome: what was done with it
//   reject?    for a rejected request: { errorType, status, retryAfterSeconds }
//   write      true when the state changed and has to be stored
//   state      the state after this step
//   why        one line for the log

var defaults = {
    threshold: 5,              // failures in a row that open the circuit
    cooldownSeconds: 30,       // how long it stays open before one probe
    probeTimeoutSeconds: 10,   // a probe that has not answered by then is given up on
    windowSeconds: 60,         // a failure older than this no longer counts
    // Failures that say "the backend is not there". A 400 or a 404 is an
    // answer, and so is a 429: none of them belong here. A 500 is left out
    // on purpose: one request that always breaks the backend would shut the
    // door for everybody.
    tripOn: [
        "HTTP:CONNECTIVITY", "HTTP:TIMEOUT", "HTTP:SERVICE_UNAVAILABLE",
        "HTTP:BAD_GATEWAY", "HTTP:GATEWAY_TIMEOUT",
        "APP:UPSTREAM_UNAVAILABLE", "APP:UPSTREAM_TIMEOUT"
    ]
}

var fresh = { status: "closed", failures: 0 }

fun rejectWith(seconds: Number): Object = {
    errorType: "APP:CIRCUIT_OPEN",
    status: 503,
    // never 0: "come back now" is the retry storm this is here to stop
    retryAfterSeconds: if (ceil(seconds) < 1) 1 else ceil(seconds)
}

fun onRequest(s: Object, now: Number, p: Object): Object =
    if (s.status == "closed")
        { decision: "call", write: false, state: s, why: "closed" }
    else if (s.status == "open" and now >= s.openedAt + p.cooldownSeconds)
        { decision: "probe", write: true,
          state: s - "status" - "probeStartedAt" ++ { status: "half-open", probeStartedAt: now },
          why: "cooldown over, this call is the probe" }
    else if (s.status == "open")
        { decision: "reject", reject: rejectWith(s.openedAt + p.cooldownSeconds - now), write: false, state: s,
          why: "open" }
    else if (now >= s.probeStartedAt + p.probeTimeoutSeconds)
        { decision: "probe", write: true,
          state: s - "probeStartedAt" ++ { probeStartedAt: now },
          why: "the earlier probe never answered, this call takes over" }
    else
        { decision: "reject", reject: rejectWith(s.probeStartedAt + p.probeTimeoutSeconds - now), write: false, state: s,
          why: "half-open, a probe is already out" }

fun onSuccess(s: Object, isProbe: Boolean): Object =
    if (isProbe)
        { decision: "close", write: true, state: fresh, why: "probe succeeded" }
    else if (s.status == "closed" and s.failures > 0)
        { decision: "reset count", write: true, state: fresh, why: "success while closed" }
    else if (s.status == "closed")
        { decision: "nothing", write: false, state: s, why: "success while closed, count already 0" }
    else
        { decision: "ignore", write: false, state: s, why: "late answer to a call that started before the circuit opened" }

fun onFailure(s: Object, now: Number, isProbe: Boolean, errorType: String, p: Object): Object =
    if (!(p.tripOn contains errorType))
        { decision: "ignore", write: false, state: s, why: errorType ++ " is not a breaker failure" }
    else if (isProbe)
        { decision: "open", write: true, state: { status: "open", failures: s.failures, openedAt: now },
          why: "probe failed, cooldown starts again" }
    else if (s.status != "closed")
        { decision: "ignore", write: false, state: s, why: "late failure, the circuit is already open" }
    else do {
        var stale = s.lastFailureAt != null and now - s.lastFailureAt > p.windowSeconds
        var n = (if (stale) 0 else s.failures) + 1
        ---
        if (n >= p.threshold)
            { decision: "open", write: true, state: { status: "open", failures: n, openedAt: now },
              why: n ++ " failures in a row" }
        else
            { decision: "count", write: true, state: { status: "closed", failures: n, lastFailureAt: now },
              why: "failure " ++ n ++ " of " ++ p.threshold }
    }

fun step(e: Object): Object = do {
    // Overrides go first: when an object has a key twice, a selector
    // returns the first one.
    var p = (e.policy default {}) ++ defaults
    var s = e.state default fresh
    var now = e.now as Number
    var out =
        if (e.event == "request") onRequest(s, now, p)
        else if (e.event == "success") onSuccess(s, e.probe default false)
        else onFailure(s, now, e.probe default false, (e.errorType default "") as String, p)
    ---
    { (name: e.name) if (e.name != null), event: e.event } ++ out
}
---
if (payload is Array) (payload map step($)) else step(payload)
