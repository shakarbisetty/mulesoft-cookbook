%dw 2.0
output application/json

// Decide whether to try a failed call again, and how long to wait first.
//
// Input (payload): one descriptor, or an array of them. Start from the output
// of ../../http-errors/status-code-mapper/status-map.dwl (it supplies
// retry, safeToRepeat and retryAfterSeconds) and add:
//   attempt     the attempt that just failed, starting at 1
//   elapsedMs   time already spent on this request, including earlier waits
//   random      a number from 0 up to 1. In a flow use random(); here it is
//               an input so the results can be checked.
//   policy?     overrides for the defaults below
//
// Output: the descriptor with retryNow, waitMs and why added.

var defaults = {
    baseMs: 1000,       // first backoff ceiling
    capMs: 8000,        // no single wait longer than this
    maxAttempts: 4,     // including the first call
    budgetMs: 15000     // total time this request may spend, waits included
}

fun lesser(a: Number, b: Number): Number = if (a < b) a else b

fun ceilingFor(attempt: Number, p: Object): Number =
    lesser(p.capMs as Number, (p.baseMs as Number) * (2 pow (attempt - 1)))

fun plan(e: Object): Object = do {
    // Overrides go first: when an object has a key twice, a selector
    // returns the first one.
    var p = (e.policy default {}) ++ defaults
    var attempt = (e.attempt default 1) as Number
    var elapsed = (e.elapsedMs default 0) as Number
    // Full jitter: anywhere from 0 to the ceiling, so clients that failed
    // together do not come back together.
    var jittered = floor((e.random default 1) * ceilingFor(attempt, p))
    // Retry-After is the server telling us the earliest useful time.
    // It is a floor, so it is used as given, without jitter below it.
    var wait = if (e.retryAfterSeconds is Number) e.retryAfterSeconds * 1000 else jittered
    var decision =
        if (!(e.safeToRepeat default false))
            { retryNow: false, why: "not safe to repeat (retry: " ++ (e.retry default "unknown") ++ ")" }
        else if (attempt >= p.maxAttempts)
            { retryNow: false, why: "all " ++ p.maxAttempts ++ " attempts used" }
        else if (elapsed + wait > p.budgetMs)
            { retryNow: false, why: "waiting " ++ wait ++ " ms would pass the " ++ p.budgetMs ++ " ms budget (" ++ elapsed ++ " ms used)" }
        else
            { retryNow: true, why: if (e.retryAfterSeconds is Number) "server asked for " ++ e.retryAfterSeconds ++ " s"
                                   else "backoff, attempt " ++ attempt ++ " of " ++ p.maxAttempts }
    ---
    (e - "policy" - "random") ++ decision ++ { waitMs: if (decision.retryNow) wait else 0 }
}
---
if (payload is Array) (payload map plan($)) else plan(payload)
