%dw 2.0
output application/json
// Checks the messages a server sent on one request's response stream
// against the progress and Streamable HTTP rules of MCP revision 2026-07-28.
//
// In:  payload = {
//        request: { id, progressToken },     // progressToken may be null
//        events:  [ JSON-RPC messages, in the order they were sent ]
//      }
// Out: { ok, progressEvents, findings: [ ... ] }

var req = payload.request default {}
var events = payload.events default []

fun isProgress(m) = m.method == "notifications/progress"
fun isResponse(m) = (m.result != null or m.error != null) and m.method == null
fun isServerRequest(m) = m.method != null and m.id != null

var indexed = events map ((m, i) -> { i: i, m: m })
var responses = indexed filter ((e) -> isResponse(e.m))
var firstResponseAt = if (isEmpty(responses)) -1 else responses[0].i
var progress = indexed filter ((e) -> isProgress(e.m))
var values = progress map ((e) -> e.m.params.progress)

// progress must go up with every notification
var notIncreasing = (values filter ((v, i) -> i > 0 and v <= values[i - 1]))

var findings =
    (if (isEmpty(responses)) ["the stream ended without a response"] else [])
    ++ (if (sizeOf(responses) > 1) ["$(sizeOf(responses)) responses on one stream; a request gets one"] else [])
    ++ (if ((not isEmpty(responses)) and responses[0].m.id != req.id)
            ["the response id $(responses[0].m.id default 'null') is not the request id $(req.id default 'null')"] else [])
    ++ (if (firstResponseAt >= 0 and firstResponseAt < sizeOf(events) - 1 and sizeOf(responses) == 1)
            ["$(sizeOf(events) - 1 - firstResponseAt) message(s) after the response; the response ends the stream"] else [])
    ++ (if (req.progressToken == null and (not isEmpty(progress)))
            ["progress was sent, but the request carried no progressToken"] else [])
    ++ (if (req.progressToken != null and (not isEmpty(progress filter ((e) -> e.m.params.progressToken != req.progressToken))))
            ["a progress notification carries a token that is not this request's"] else [])
    ++ (if (not isEmpty(notIncreasing)) ["progress does not increase every time: $(values joinBy ', ')"] else [])
    ++ (if (not isEmpty(indexed filter ((e) -> isServerRequest(e.m))))
            ["the server sent a request of its own on the response stream"] else [])
    ++ (if (not isEmpty(indexed filter ((e) -> e.m.result.isPartial != null)))
            ["isPartial is not a tool result field in this revision"] else [])
    ++ (if (not isEmpty(responses filter ((e) -> e.m.result != null and e.m.result.resultType == null)))
            ["a result has no resultType; this revision requires it"] else [])
---
{
    ok: isEmpty(findings),
    progressEvents: sizeOf(progress),
    findings: findings
}
