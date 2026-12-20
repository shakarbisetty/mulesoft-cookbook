## HTTP Status Code Mapper
> Map Mule error types to a small, honest set of HTTP status codes, and say for each one whether the caller should fix the request, try again, or stop.

### When to Use
- Your API must return status codes a client can act on without reading the body
- An AI agent calls your API as a tool and decides from the response whether to retry
- Your API calls backends, and you need to decide what a backend's error means for your own caller

### Files
| File | What it is |
|------|------------|
| [`status-map.dwl`](status-map.dwl) | Error type in, status + retry guidance out |
| [`sample-errors.json`](sample-errors.json) | Fourteen error descriptors to run it against |
| [`error-in-200.dwl`](error-in-200.dwl) | Checks a 200 response body for a failure hidden inside it |
| [`sample-200-bodies.json`](sample-200-bodies.json) | Nine bodies used to test it (the script takes one body at a time) |

### The two sides

The mapping has two tables, because the same status code means different things depending on who sent it.

**Errors about the request your API received.** These are the caller's to fix.

| Mule error type | Status | Retry |
|---|---|---|
| `APIKIT:BAD_REQUEST` | 400 | fix first |
| `APP:VALIDATION` | 422 | fix first |
| `MULE:SECURITY` | 401 | fix first |
| `APP:FORBIDDEN` | 403 | no |
| `APIKIT:NOT_FOUND`, `APP:NOT_FOUND` | 404 | fix first |
| `APIKIT:METHOD_NOT_ALLOWED` | 405 | fix first |
| `APIKIT:NOT_ACCEPTABLE` | 406 | fix first |
| `APIKIT:UNSUPPORTED_MEDIA_TYPE` | 415 | fix first |
| `APP:CONFLICT` | 409 | fix first |
| `APP:RATE_LIMITED` | 429 | yes |

**Errors from a backend your API called** (the `HTTP:` types raised by the HTTP Request operation). A backend's 4xx is about the request *your API* sent. Passing it through tells the caller to fix something it cannot see.

| Mule error type | Status to your caller | Retry |
|---|---|---|
| `HTTP:BAD_REQUEST`, `HTTP:UNAUTHORIZED`, `HTTP:FORBIDDEN`, `HTTP:NOT_FOUND`, `HTTP:METHOD_NOT_ALLOWED`, `HTTP:NOT_ACCEPTABLE`, `HTTP:UNSUPPORTED_MEDIA_TYPE` | 500 | no |
| `HTTP:PARSING` | 502 | no |
| `HTTP:INTERNAL_SERVER_ERROR`, `HTTP:BAD_GATEWAY` | 502 | if idempotent |
| `HTTP:TOO_MANY_REQUESTS`, `HTTP:SERVICE_UNAVAILABLE` | 503 | yes |
| `HTTP:CONNECTIVITY`, `HTTP:RETRY_EXHAUSTED` | 503 | if idempotent |
| `HTTP:TIMEOUT`, `HTTP:GATEWAY_TIMEOUT` | 504 | if idempotent |

If you rename the `HTTP:` types with [error mapping](../../global/error-type-mapping/), `status-map.dwl` also knows the six `APP:` types they are renamed to. Each has the same status, retry advice and kind as the types it replaces.

`APP:CIRCUIT_OPEN`, raised by the [circuit breaker](../../retry/circuit-breaker-object-store/) when it refuses a call, is 503 with retry `yes`. The backend was not called, so it is safe to repeat for any method.

Anything not in these tables is 500, no retry.

Three choices in there are worth knowing about:

- **Backend 404.** Often it does mean "the record the caller asked for is not there". Set `backend404IsMissingResource: true` on the descriptor for those calls and it maps to 404.
- **Backend 429.** The backend is limiting your API, not your caller. The caller gets 503 with the backend's retry delay, and 429 is kept for your own rate limit.
- **"If idempotent".** A timeout does not say whether the backend did the work. The script marks the error safe to repeat only when the method is GET, HEAD, OPTIONS, PUT or DELETE, or the descriptor carries an `idempotencyKey`.

### Running it

```bash
dw run -i payload=sample-errors.json -f status-map.dwl
```

Each descriptor comes back with `status`, `side`, `retry`, `kind` and `safeToRepeat` added:

```json
{
  "errorType": "HTTP:TIMEOUT",
  "status": 504,
  "side": "backend",
  "retry": "if-idempotent",
  "kind": "UPSTREAM_TIMEOUT",
  "safeToRepeat": false,
  "detail": "The payments system did not answer in time. The refund may or may not have been created.",
  "path": "/api/refunds"
}
```

`kind` and `safeToRepeat` are what [`problem-details.dwl`](../rfc7807-problem-details/problem-details.dwl) reads, so the output of this script can be passed straight to that one to get the response body.

### Never 200 with an error inside

The HTTP Request operation raises an error for a failure status. A backend that answers 200 with `{"success": false}` raises nothing, and the flow carries on. `error-in-200.dwl` checks one response body for the common signals (`success: false`, `status: "error"` or `"partial"`, an `error` member, a non-empty `errors` list, a `fault`) and returns `{ ok: false, why }` when it finds one. Raise your own error from that, so it goes through the same mapping as everything else.

The signals are a starting list. Every backend has its own.

### Wiring it into a Mule flow

This part has **not been run**. The DataWeave was run on the DataWeave CLI; the flow below is a sketch to adapt.

```xml
<error-handler name="http-status-error-handler">
    <on-error-propagate type="ANY">
        <!-- 1. describe the error -->
        <set-payload value='#[output application/json --- {
            errorType: error.errorType.namespace ++ ":" ++ error.errorType.identifier,
            method: attributes.method,
            idempotencyKey: attributes.headers."idempotency-key",
            retryAfterSeconds: error.errorMessage.attributes.headers."retry-after" as Number default null,
            detail: error.description,
            path: attributes.requestPath,
            correlationId: correlationId
        }]'/>
        <!-- 2. status and retry guidance -->
        <ee:transform>
            <ee:message><ee:set-payload resource="dwl/status-map.dwl"/></ee:message>
        </ee:transform>
        <set-variable variableName="retryAfter" value="#[payload.retryAfterSeconds]"/>
        <!-- 3. the response body -->
        <ee:transform>
            <ee:message><ee:set-payload resource="dwl/problem-details.dwl"/></ee:message>
        </ee:transform>
        <set-variable variableName="httpStatus" value="#[payload.status]"/>
    </on-error-propagate>
</error-handler>
```

The listener's error response sends `vars.httpStatus`, the `application/problem+json` content type and, when `vars.retryAfter` is set, a `Retry-After` header.

### Gotchas
- `Retry-After` can be a number of seconds or an HTTP date. The sketch above only handles seconds.
- `error.description` from a connector can contain backend host names and messages. For `INTERNAL` errors `problem-details.dwl` replaces it with a fixed text; for the other kinds, review what you pass as `detail`.
- The validation status here is 422 for well-formed requests that fail a rule, and 400 for requests that cannot be read. Earlier versions of this recipe used 400 for both.
- `MULE:SECURITY` covers failures in a security filter on your own listener. Check which error types your authentication policy raises before relying on that row.
- One handler for `ANY` only works if every error reaches it. A flow-level handler that swallows an error with `on-error-continue` will return 200.

### Related
- [RFC 9457 Problem Details](../rfc7807-problem-details/) — the response body for these statuses
- [Upstream Error Passthrough](../upstream-error-passthrough/) — when you do want the backend's body
- [HTTP 429 Rate Limit Backoff](../../connector-errors/http-429-backoff/) — retrying a rate-limited backend yourself
- [Default Error Handler](../../global/default-error-handler/) — global handler reference
