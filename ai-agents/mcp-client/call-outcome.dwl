%dw 2.0
import try from dw::Runtime
output application/json
// Decides what a flow does after one call-tool.
//
// In:  payload = one outcome:
//        { kind: "result", result: { contents: [ { type, text } ], isError } }
//        { kind: "error",  errorType: "MCP:REQUEST_TIMEOUT" }
//      plus toolReadOnly: does the tool only read?
// Out: { next: "use" | "retry" | "stop", why, retryAfterSeconds, data }
//
// A tool can fail in two ways. The call itself fails: the connector raises a
// Mule error. Or the call works and the tool says no: the result comes back
// with isError true and a sentence.

var RETRY = ["MCP:CONNECTIVITY", "MCP:SERVER_ERROR", "MCP:INTERNAL_ERROR"]
var FIX_THE_CALL = ["MCP:INVALID_PARAMS", "MCP:INVALID_REQUEST", "MCP:METHOD_NOT_FOUND",
                    "MCP:SCHEMA_VALIDATION_FAILED", "MCP:PARSE_ERROR", "MCP:JSON_RPC_ERROR"]

fun firstText(r) = ((r.contents default []) filter ($."type" == "text"))[0].text default ""
fun asData(t) = (try(() -> read(t, "application/json")).result) default t
fun seconds(t) = (t scan /[Rr]etry after (\d+) seconds/)[0][1]

fun fromResult(r) =
    if (isEmpty(r.contents default []))
        { next: "stop", why: "the tool returned no content" }
    else if (r.isError default false)
        do {
            var t = firstText(r)
            ---
            if (seconds(t) != null) { next: "retry", why: t, retryAfterSeconds: seconds(t) as Number }
            else if (t contains "Retry once") { next: "retry", why: t }
            else { next: "stop", why: t }
        }
    else
        { next: "use", data: asData(firstText(r)) }

fun fromError(e, readOnly) =
    if (RETRY contains e)
        { next: "retry", why: "$(e): the call did not reach the tool or the server failed" }
    else if (e == "MCP:REQUEST_TIMEOUT")
        (if (readOnly) { next: "retry", why: "$(e): no answer, and the tool only reads" }
         else { next: "stop", why: "$(e): no answer, and the tool changes something. It may have run" })
    else if (e == "MCP:UNAUTHORIZED")
        { next: "stop", why: "$(e): fix the credentials" }
    else if (FIX_THE_CALL contains e)
        { next: "stop", why: "$(e): fix the call. Sending it again gives the same answer" }
    else
        { next: "stop", why: "$(e): not a case this flow knows" }
---
if (payload.kind == "result") fromResult(payload.result)
else fromError(payload.errorType, payload.toolReadOnly default false)
