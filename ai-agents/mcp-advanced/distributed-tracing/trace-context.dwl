%dw 2.0
output application/json
// Works out the trace context for one MCP tool call, and what to pass on.
//
// In:  payload = {
//        meta:      the request's _meta object (traceparent, tracestate, baggage live here in MCP)
//        headers:   the HTTP headers of the request, names in lower case
//        arguments: the tool arguments
//        caseArgument: which argument names the business case, for example "invoiceId"
//        newTraceId, newSpanId: fresh ids for this call (32 and 16 lower-case hex characters)
//      }
// Out: { source, traceId, parentSpanId, spanId, caseId,
//        outgoing: { traceparent, tracestate, baggage },   // headers for the backend call
//        log: { trace_id, span_id, parent_span_id, case_id },
//        findings: [ ... ] }
//
// Order: _meta first, then the HTTP header, then a new trace. A value that is
// not a valid W3C traceparent is ignored, never passed on.

var meta = payload.meta default {}
var hdr = payload.headers default {}
var args = payload.arguments default {}

fun allZero(s: String) = s matches /^0+$/

// Only version 00 is handled. Lower-case hex only, and no all-zero ids.
fun parseTp(v) =
    if (v == null or not (v is String)) null
    else do {
        var m = (v as String) match /^00-([0-9a-f]{32})-([0-9a-f]{16})-([0-9a-f]{2})$/
        ---
        if (isEmpty(m) or allZero(m[1]) or allZero(m[2])) null
        else { trace: m[1], parent: m[2], flags: m[3] }
    }

var fromMeta = parseTp(meta.traceparent)
var fromHdr = parseTp(hdr.traceparent)
var picked = if (fromMeta != null) fromMeta else fromHdr
var source = if (fromMeta != null) "_meta" else if (fromHdr != null) "header" else "new"

var traceId = if (picked != null) picked.trace else payload.newTraceId
var flags = if (picked != null) picked.flags else "01"
var spanId = payload.newSpanId

// tracestate only travels with the traceparent it came with
var tracestate =
    if (source == "_meta") meta.tracestate
    else if (source == "header") hdr.tracestate
    else null

var baggageIn = if (meta.baggage != null) meta.baggage else hdr.baggage
var members = if (baggageIn == null) []
    else ((baggageIn as String) splitBy ",") map ((kv) -> trim(kv)) filter ((kv) -> kv contains "=")
var caseMember = (members filter ((kv) -> kv startsWith "case.id="))[0]
var caseFromBaggage = if (caseMember == null) null else (caseMember splitBy "=")[1]
var caseFromArgs = if (payload.caseArgument == null) null else args[payload.caseArgument]
var caseId = if (caseFromBaggage != null) caseFromBaggage else caseFromArgs
var baggageOut =
    if (caseId == null) baggageIn
    else if (caseFromBaggage != null) baggageIn
    else ((members ++ ["case.id=$(caseId)"]) joinBy ",")

var findings =
    (if (meta.traceparent != null and fromMeta == null) ["_meta.traceparent is not a valid traceparent and was ignored"] else [])
    ++ (if (hdr.traceparent != null and fromHdr == null) ["the traceparent header is not a valid traceparent and was ignored"] else [])
    ++ (if (fromMeta != null and fromHdr != null and fromMeta.trace != fromHdr.trace)
            ["_meta and the header carry different traces; _meta was used"] else [])
    ++ (if (source == "new") ["no usable trace context came in; a new trace starts here"] else [])
    ++ (if (source == "new" and (meta.tracestate != null or hdr.tracestate != null))
            ["tracestate was dropped with the traceparent it came with"] else [])
    ++ (if (caseId == null) ["no case id in baggage or arguments; this call can only be found by its trace id"] else [])
---
{
    source: source,
    traceId: traceId,
    parentSpanId: if (picked != null) picked.parent else null,
    spanId: spanId,
    caseId: caseId,
    outgoing: {
        traceparent: "00-$(traceId)-$(spanId)-$(flags)",
        (tracestate: tracestate) if (tracestate != null),
        (baggage: baggageOut) if (baggageOut != null)
    },
    log: {
        trace_id: traceId,
        span_id: spanId,
        parent_span_id: if (picked != null) picked.parent else null,
        case_id: caseId
    },
    findings: findings
}
