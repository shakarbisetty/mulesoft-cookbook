%dw 2.0
output application/json

// A backend goes down and comes back. Callers keep arriving at a steady
// rate. How many calls still reach the backend, with three setups?
//
//   "no breaker"        every call goes through
//   "expiring entry"    this recipe as it was first written: a failure count
//                       and an OPEN flag in an Object Store whose entries
//                       expire. When the flag expires the circuit is closed
//                       again for everybody, with the count back at 0. It
//                       counted HTTP:CONNECTIVITY and HTTP:TIMEOUT only.
//   "one probe"         the rules in breaker-step.dwl: after the cooldown one
//                       call goes through, everyone else is still refused
//                       until that call has answered
//
// payload: { everySeconds, untilSeconds, threshold, cooldownSeconds,
//            probeTimeoutSeconds, scenarios: [{ name, downFrom, downUntil,
//            failTakes, okTakes, errorType }] }
// Times are seconds. A call that starts while the backend is down fails
// after failTakes. This is arithmetic on a timeline, not a load test.

var P = payload
var oldCounts = ["HTTP:CONNECTIVITY", "HTTP:TIMEOUT"]

// DataWeave is lazy: without this each state is a chain of unevaluated steps
// back to the first request, and reading the last one overflows the stack.
fun settle(v) = read(write(v, "application/json"), "application/json")

fun arrivals(): Array = (0 to floor(P.untilSeconds / P.everySeconds) - 1) map ($ * P.everySeconds)

// ---- what an answer does to the state --------------------------------------
fun answerOld(s: Object, c: Object, sc: Object): Object =
    if (c.ok) { failures: 0, countAt: c.end, openAt: null }
    else if (!(oldCounts contains sc.errorType)) s
    else do {
        // the count entry has its own expiry, measured from its last write
        var n = (if (s.countAt != null and c.end - s.countAt >= P.cooldownSeconds) 0 else s.failures) + 1
        ---
        // every failure at or past the threshold stores OPEN again,
        // which starts the entry's lifetime again
        { failures: n, countAt: c.end, openAt: if (n >= P.threshold) c.end else s.openAt }
    }

fun answerNew(s: Object, c: Object): Object =
    if (c.probe and c.ok) { status: "closed", failures: 0 }
    else if (c.probe) { status: "open", failures: s.failures, openedAt: c.end }
    else if (s.status != "closed") s
    else if (c.ok) { status: "closed", failures: 0 }
    else if (s.failures + 1 >= P.threshold) { status: "open", failures: s.failures + 1, openedAt: c.end }
    else { status: "closed", failures: s.failures + 1 }

// ---- what a request does ----------------------------------------------------
fun askOld(s: Object, t: Number): Object =
    if (s.openAt != null and t < s.openAt + P.cooldownSeconds) { go: false, probe: false, state: s }
    else if (s.openAt != null) { go: true, probe: false, state: { failures: 0, countAt: null, openAt: null } }
    else { go: true, probe: false, state: s }

fun askNew(s: Object, t: Number): Object =
    if (s.status == "closed") { go: true, probe: false, state: s }
    else if (s.status == "open" and t >= s.openedAt + P.cooldownSeconds)
        { go: true, probe: true, state: { status: "half-open", failures: s.failures, probeStartedAt: t } }
    else if (s.status == "half-open" and t >= s.probeStartedAt + P.probeTimeoutSeconds)
        { go: true, probe: true, state: { status: "half-open", failures: s.failures, probeStartedAt: t } }
    else { go: false, probe: false, state: s }

fun run(mode: String, sc: Object): Object = do {
    var start = if (mode == "one probe") { status: "closed", failures: 0 } else { failures: 0, countAt: null, openAt: null }
    var out = arrivals() reduce ((t, acc = { s: start, flying: [], calls: [], refused: [] }) -> do {
        // answers that came back before this request arrived, oldest first
        var landed = (acc.flying filter ($.end <= t)) orderBy $.end
        var s1 = landed reduce ((c, s = acc.s) ->
            if (mode == "no breaker") s
            else if (mode == "one probe") answerNew(s, c)
            else answerOld(s, c, sc))
        var ask =
            if (mode == "no breaker") { go: true, probe: false, state: s1 }
            else if (mode == "one probe") askNew(s1, t)
            else askOld(s1, t)
        var down = t >= sc.downFrom and t < sc.downUntil
        var call = { start: t, end: t + (if (down) sc.failTakes else sc.okTakes), ok: !down, probe: ask.probe }
        var still = acc.flying filter ($.end > t)
        ---
        settle({
            s: ask.state,
            flying: if (ask.go) still + call else still,
            calls: if (ask.go) acc.calls + (call ++ { inFlight: sizeOf(still) + 1 }) else acc.calls,
            refused: if (ask.go) acc.refused else acc.refused + t
        })
    })
    var duringOutage = out.calls filter (!$.ok)
    var firstGood = (out.calls filter ($.ok and $.start >= sc.downUntil))[0].start
    ---
    {
        setup: mode,
        requests: sizeOf(arrivals()),
        reachedBackendWhileDown: sizeOf(duringOutage),
        refusedFast: sizeOf(out.refused),
        mostCallsWaitingAtOnce: max(duringOutage map $.inFlight) default 0,
        secondsSpentWaitingOnDeadBackend: sizeOf(duringOutage) * sc.failTakes,
        firstSuccessAfterRecovery: if (firstGood == null) null else firstGood - sc.downUntil,
        refusedAfterRecovery: sizeOf(out.refused filter ($ >= sc.downUntil))
    }
}
---
P.scenarios map ((sc) -> {
    scenario: sc.name,
    results: ["no breaker", "expiring entry", "one probe"] map run($, sc)
})
