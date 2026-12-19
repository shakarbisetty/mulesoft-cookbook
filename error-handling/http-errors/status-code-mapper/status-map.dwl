%dw 2.0
output application/json

// Map a Mule error type to the HTTP status your API should return, and say
// whether a caller (a person, a client, an AI agent) should try again.
//
// Input (payload): one object, or an array of them
//   { errorType, method?, idempotencyKey?, backend404IsMissingResource?,
//     retryAfterSeconds?, detail?, path?, correlationId?, timestamp? }
//
// Output: the same descriptor with status, side, retry, kind and
// safeToRepeat added. kind and safeToRepeat are what
// ../rfc7807-problem-details/problem-details.dwl reads, so the output of
// this script can be passed straight to that one.
//
// retry is one of:
//   "fix-first"      the request is wrong; the same request will fail again
//   "no"             nothing the caller can change; report it
//   "yes"            a later attempt may succeed
//   "if-idempotent"  the backend may already have done the work; only
//                    repeat if repeating is safe

// --- errors about the request this API received -----------------------------
var callerSide = {
    "APIKIT:BAD_REQUEST":            { status: 400, retry: "fix-first", kind: "BAD_REQUEST" },
    "APP:VALIDATION":                { status: 422, retry: "fix-first", kind: "VALIDATION" },
    "MULE:SECURITY":                 { status: 401, retry: "fix-first", kind: "UNAUTHENTICATED" },
    "APP:FORBIDDEN":                 { status: 403, retry: "no",        kind: "FORBIDDEN" },
    "APIKIT:NOT_FOUND":              { status: 404, retry: "fix-first", kind: "NOT_FOUND" },
    "APP:NOT_FOUND":                 { status: 404, retry: "fix-first", kind: "NOT_FOUND" },
    "APIKIT:METHOD_NOT_ALLOWED":     { status: 405, retry: "fix-first", kind: "BAD_REQUEST" },
    "APIKIT:NOT_ACCEPTABLE":         { status: 406, retry: "fix-first", kind: "BAD_REQUEST" },
    "APIKIT:UNSUPPORTED_MEDIA_TYPE": { status: 415, retry: "fix-first", kind: "BAD_REQUEST" },
    "APP:CONFLICT":                  { status: 409, retry: "fix-first", kind: "CONFLICT" },
    "APP:RATE_LIMITED":              { status: 429, retry: "yes",       kind: "RATE_LIMITED" }
}

// --- errors from a backend this API called (HTTP Request operation) ---------
// A backend's 4xx is about the request THIS API sent, not the one it received.
// Passing it through would tell the caller to fix something it cannot see.
var backendSide = {
    "HTTP:BAD_REQUEST":            { status: 500, retry: "no",            kind: "INTERNAL" },
    "HTTP:UNAUTHORIZED":           { status: 500, retry: "no",            kind: "INTERNAL" },
    "HTTP:FORBIDDEN":              { status: 500, retry: "no",            kind: "INTERNAL" },
    "HTTP:NOT_FOUND":              { status: 500, retry: "no",            kind: "INTERNAL" },
    "HTTP:METHOD_NOT_ALLOWED":     { status: 500, retry: "no",            kind: "INTERNAL" },
    "HTTP:NOT_ACCEPTABLE":         { status: 500, retry: "no",            kind: "INTERNAL" },
    "HTTP:UNSUPPORTED_MEDIA_TYPE": { status: 500, retry: "no",            kind: "INTERNAL" },
    "HTTP:PARSING":                { status: 502, retry: "no",            kind: "UPSTREAM_ERROR" },
    "HTTP:INTERNAL_SERVER_ERROR":  { status: 502, retry: "if-idempotent", kind: "UPSTREAM_ERROR" },
    "HTTP:BAD_GATEWAY":            { status: 502, retry: "if-idempotent", kind: "UPSTREAM_ERROR" },
    "HTTP:TOO_MANY_REQUESTS":      { status: 503, retry: "yes",           kind: "UPSTREAM_UNAVAILABLE" },
    "HTTP:SERVICE_UNAVAILABLE":    { status: 503, retry: "yes",           kind: "UPSTREAM_UNAVAILABLE" },
    "HTTP:CONNECTIVITY":           { status: 503, retry: "if-idempotent", kind: "UPSTREAM_UNAVAILABLE" },
    "HTTP:RETRY_EXHAUSTED":        { status: 503, retry: "if-idempotent", kind: "UPSTREAM_UNAVAILABLE" },
    "HTTP:TIMEOUT":                { status: 504, retry: "if-idempotent", kind: "UPSTREAM_TIMEOUT" },
    "HTTP:GATEWAY_TIMEOUT":        { status: 504, retry: "if-idempotent", kind: "UPSTREAM_TIMEOUT" }
}

// --- backend errors after error-mapping has renamed them ---------------------
// ../../global/error-type-mapping renames the HTTP: types to these APP: types
// on the HTTP Request operation. Each row has the same status, retry and kind
// as the HTTP: types it replaces, so renaming changes nothing for the caller.
var mappedBackend = {
    "APP:BACKEND_REJECTED":       { status: 500, retry: "no",            kind: "INTERNAL" },
    "APP:UPSTREAM_BAD_RESPONSE":  { status: 502, retry: "no",            kind: "UPSTREAM_ERROR" },
    "APP:UPSTREAM_ERROR":         { status: 502, retry: "if-idempotent", kind: "UPSTREAM_ERROR" },
    "APP:UPSTREAM_BUSY":          { status: 503, retry: "yes",           kind: "UPSTREAM_UNAVAILABLE" },
    "APP:UPSTREAM_UNAVAILABLE":   { status: 503, retry: "if-idempotent", kind: "UPSTREAM_UNAVAILABLE" },
    "APP:UPSTREAM_TIMEOUT":       { status: 504, retry: "if-idempotent", kind: "UPSTREAM_TIMEOUT" },
    // Raised by ../../retry/circuit-breaker-object-store when the circuit is
    // open. The backend was not called, so repeating is safe for any method.
    "APP:CIRCUIT_OPEN":           { status: 503, retry: "yes",           kind: "UPSTREAM_UNAVAILABLE" }
}

var fallback = { status: 500, retry: "no", kind: "INTERNAL" }

// RFC 9110 section 9.2.2: PUT, DELETE and the safe methods are idempotent.
var idempotentMethods = ["GET", "HEAD", "OPTIONS", "PUT", "DELETE"]

fun isSafeToRepeat(e: Object): Boolean =
    (idempotentMethods contains upper(e.method default "")) or !isEmpty(e.idempotencyKey default "")

fun mapOne(e: Object): Object = do {
    var t = (e.errorType default "") as String
    var fromCaller = callerSide[t]
    var fromBackend = backendSide[t]
    var fromMapped = mappedBackend[t]
    var base = fromCaller default (fromMapped default (fromBackend default fallback))
    // The one backend 4xx that often IS about the caller: the record it asked for is not there.
    var row = if (t == "HTTP:NOT_FOUND" and (e.backend404IsMissingResource default false))
                  { status: 404, retry: "fix-first", kind: "NOT_FOUND" }
              else base
    var safe = isSafeToRepeat(e)
    ---
    {
        errorType: t,
        status: row.status,
        side: if (row.kind == "NOT_FOUND" and fromBackend != null) "caller"
              else if (fromCaller != null) "caller"
              else if (fromBackend != null or fromMapped != null) "backend"
              else "unknown",
        retry: row.retry,
        kind: row.kind,
        safeToRepeat: row.retry == "yes" or (row.retry == "if-idempotent" and safe),
        (retryAfterSeconds: e.retryAfterSeconds) if (row.retry == "yes" and e.retryAfterSeconds is Number),
        (detail: e.detail) if (e.detail != null),
        (path: e.path) if (e.path != null),
        (correlationId: e.correlationId) if (e.correlationId != null),
        (timestamp: e.timestamp) if (e.timestamp != null)
    }
}
---
if (payload is Array) (payload map mapOne($)) else mapOne(payload)
