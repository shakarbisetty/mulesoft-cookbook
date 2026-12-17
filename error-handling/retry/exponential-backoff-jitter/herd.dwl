%dw 2.0
output application/json

// Ten clients fail at the same moment and retry. When do their retries land?
//
// payload: { clients, randoms }   randoms holds clients x 3 numbers from 0 up to 1
// Three ways of choosing the wait before retry k (k = 1, 2, 3):
//   (fixed is what the earlier version of this recipe actually did, because its
//   attempt counter reset on every retry; additive is what it meant to do)
//   fixed       1000 ms every time
//   additive    1000 * 2^(k-1) plus 0-500 ms
//   full        0 up to 1000 * 2^(k-1), capped at 8000 ms
// For each, the busiest 100 ms window per retry round.

var rounds = [1, 2, 3]
fun r(c: Number, k: Number): Number = payload.randoms[(c * 3) + (k - 1)]

fun waitFor(s: String, c: Number, k: Number): Number =
    s match {
        case "fixed"    -> 1000
        case "additive" -> (1000 * (2 pow (k - 1))) + floor(r(c, k) * 500)
        else            -> floor(r(c, k) * (min([8000, 1000 * (2 pow (k - 1))]) default 8000))
    }

// time of retry k for client c = sum of waits up to k (call time ignored)
fun at(s: String, c: Number, k: Number): Number =
    sum((1 to k) map waitFor(s, c, $))

fun busiest(times: Array<Number>): Number =
    max(valuesOf(times groupBy (floor($ / 100) as String)) map sizeOf($)) default 0

var cs = (0 to (payload.clients - 1)) as Array
---
["fixed", "additive", "full"] map (s) -> {
    strategy: s,
    busiest100msPerRound: rounds map (k) -> busiest(cs map at(s, $, k)),
    lastRetryAtMs: max(cs map at(s, $, 3)) default 0
}
