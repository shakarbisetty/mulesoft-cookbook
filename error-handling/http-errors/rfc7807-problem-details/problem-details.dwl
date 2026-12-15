%dw 2.0
output application/json

// One transform for every endpoint: turn a small error descriptor into an
// RFC 9457 problem document (application/problem+json).
//
// Input (payload): one descriptor, or an array of them
//   { kind, detail, path, correlationId, retryAfterSeconds?, errors?, safeToRepeat? }
//
// The five standard members are type, title, status, detail, instance.
// code, retryable, retryAfterSeconds, correlationId, timestamp and errors
// are extension members. RFC 9457 allows them, and clients must ignore
// the ones they do not recognise.

var base = "https://api.example.com/problems/"

// One row per problem type. The code is the stable identifier a client
// branches on; the title is for people.
var catalog = {
    BAD_REQUEST:          { slug: "bad-request",          title: "Request could not be read",       status: 400, code: "BAD_REQUEST",          retryable: false },
    UNAUTHENTICATED:      { slug: "unauthenticated",      title: "Credentials missing or not valid", status: 401, code: "UNAUTHENTICATED",     retryable: false },
    FORBIDDEN:            { slug: "forbidden",            title: "Not allowed to do this",          status: 403, code: "FORBIDDEN",            retryable: false },
    VALIDATION:           { slug: "validation-error",     title: "Request failed validation",       status: 422, code: "VALIDATION_FAILED",    retryable: false },
    NOT_FOUND:            { slug: "resource-not-found",   title: "Resource not found",              status: 404, code: "RESOURCE_NOT_FOUND",   retryable: false },
    CONFLICT:             { slug: "duplicate-request",    title: "Request conflicts with current state", status: 409, code: "DUPLICATE_REQUEST", retryable: false },
    RATE_LIMITED:         { slug: "rate-limited",         title: "Too many requests",               status: 429, code: "RATE_LIMITED",         retryable: true  },
    UPSTREAM_ERROR:       { slug: "upstream-error",       title: "A backend system failed",         status: 502, code: "UPSTREAM_ERROR",       retryable: true  },
    UPSTREAM_UNAVAILABLE: { slug: "upstream-unavailable", title: "A backend system is unavailable", status: 503, code: "UPSTREAM_UNAVAILABLE", retryable: true  },
    UPSTREAM_TIMEOUT:     { slug: "upstream-timeout",     title: "A backend system timed out",      status: 504, code: "UPSTREAM_TIMEOUT",     retryable: true  }
}

// Anything not in the catalog becomes a 500 with a fixed detail, so stack
// traces and internal messages never reach the caller.
var fallback = { slug: "internal-error", title: "Unexpected error", status: 500, code: "INTERNAL_ERROR", retryable: false }
var fallbackDetail = "The request could not be completed. Quote the correlationId when you report this."

fun toProblem(e: Object): Object = do {
    var known = catalog[(e.kind default "") as String]
    var p = known default fallback
    var fieldErrors = e.errors default []
    // safeToRepeat can only narrow: it turns a retryable kind into a
    // non-retryable one (a timeout on a POST with no idempotency key).
    // It can never make a non-retryable kind retryable.
    var retryable = p.retryable and (e.safeToRepeat default true)
    ---
    {
        "type": base ++ p.slug,
        title: p.title,
        status: p.status,
        detail: if (known != null) (e.detail default p.title) else fallbackDetail,
        (instance: e.path) if (e.path != null),
        code: p.code,
        retryable: retryable,
        (retryAfterSeconds: e.retryAfterSeconds) if (retryable and e.retryAfterSeconds is Number),
        (correlationId: e.correlationId) if (e.correlationId != null),
        timestamp: e.timestamp default (now() as String {format: "yyyy-MM-dd'T'HH:mm:ssXXX"}),
        (errors: fieldErrors map { field: $.field, message: $.message }) if (known != null and !isEmpty(fieldErrors))
    }
}
---
if (payload is Array) (payload map toProblem($)) else toProblem(payload)
