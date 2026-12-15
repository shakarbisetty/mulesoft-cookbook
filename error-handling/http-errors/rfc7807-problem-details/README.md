## RFC 9457 Problem Details (formerly RFC 7807)
> Return one machine-readable error shape, `application/problem+json`, from every endpoint, with a stable error code and a retryable flag that a client or an AI agent can act on.

RFC 9457 (July 2023) obsoletes RFC 7807. The five standard members are unchanged, so a document that was valid under 7807 is still valid. The folder keeps its old name so existing links do not break.

### When to Use
- Your API consumers expect Problem Details
- Callers, including agents calling your API as a tool, need to decide between "fix the input", "retry later" and "stop and tell a person"
- You want one error transform for all endpoints instead of one per flow

### Files
| File | What it is |
|------|------------|
| [`problem-details.dwl`](problem-details.dwl) | The transform: error descriptor in, problem document out |
| [`sample-errors.json`](sample-errors.json) | Six descriptors to run it against |

### The transform

`problem-details.dwl` takes a small descriptor, or an array of them:

```json
{
  "kind": "RATE_LIMITED",
  "detail": "Limit of 60 requests per minute reached.",
  "path": "/api/refunds",
  "correlationId": "c0a8-0003",
  "retryAfterSeconds": 30
}
```

and returns:

```json
{
  "type": "https://api.example.com/problems/rate-limited",
  "title": "Too many requests",
  "status": 429,
  "detail": "Limit of 60 requests per minute reached.",
  "instance": "/api/refunds",
  "code": "RATE_LIMITED",
  "retryable": true,
  "retryAfterSeconds": 30,
  "correlationId": "c0a8-0003",
  "timestamp": "2026-12-13T09:15:02Z"
}
```

Run it with the DataWeave CLI from this folder:

```bash
dw run -i payload=sample-errors.json -f problem-details.dwl
```

### How It Works
1. A catalog inside the script has one row per problem type: `type` slug, `title`, `status`, `code`, `retryable`. Adding a problem type is adding a row.
2. `type`, `title`, `status`, `detail` and `instance` are the standard members. `type` is the primary identifier of the problem; `title` and `detail` are for people.
3. `code`, `retryable`, `retryAfterSeconds`, `correlationId`, `timestamp` and `errors` are extension members. The RFC allows extensions and says clients must ignore the ones they do not recognise.
4. `retryable` comes from the catalog. A descriptor can pass `safeToRepeat: false` to turn a retryable kind into a non-retryable one (a timeout on a POST with no idempotency key). It can never do the opposite. `retryAfterSeconds` is only written when the result is retryable and the value is a number. A descriptor that asks for a retry delay on a validation error does not get one.
5. A `kind` that is not in the catalog becomes a 500 `INTERNAL_ERROR` with a fixed `detail`. Whatever was in the descriptor's `detail` and `errors` is dropped, so exception text does not reach the caller.

### Wiring it into a Mule flow

This part has **not been run**. The DataWeave above was run on the DataWeave CLI; the flow below is a sketch to adapt.

```xml
<error-handler name="problem-details-handler">
    <on-error-propagate type="ANY">
        <!-- 1. describe the error; extend the match as your app needs -->
        <set-payload value='#[output application/json --- {
            kind: error.errorType.identifier match {
                case "VALIDATION" -> "VALIDATION"
                case "NOT_FOUND" -> "NOT_FOUND"
                case "TOO_MANY_REQUESTS" -> "RATE_LIMITED"
                case "TIMEOUT" -> "UPSTREAM_TIMEOUT"
                case "CONNECTIVITY" -> "UPSTREAM_UNAVAILABLE"
                else -> "UNKNOWN"
            },
            detail: error.description,
            path: attributes.requestPath,
            correlationId: correlationId
        }]'/>
        <!-- 2. one transform for every endpoint -->
        <ee:transform>
            <ee:message>
                <ee:set-payload resource="dwl/problem-details.dwl"/>
            </ee:message>
        </ee:transform>
        <set-variable variableName="httpStatus" value="#[payload.status]"/>
    </on-error-propagate>
</error-handler>
```

The HTTP listener then has to send the status and the media type in its error response:

```xml
<http:error-response statusCode="#[vars.httpStatus default 500]">
    <http:body>#[payload]</http:body>
    <http:headers>#[{"Content-Type": "application/problem+json"}]</http:headers>
</http:error-response>
```

### Gotchas
- The HTTP status of the response must be the same as `status` in the body. The RFC requires it; the member in the body is only advisory.
- `detail` should help the caller correct the problem. It is not the place for stack traces, and clients should not have to parse it. Anything a program needs goes in an extension member.
- `type` should be an absolute URI. It does not have to resolve, but it is better when it points at documentation. When `type` is absent its value is assumed to be `about:blank`.
- `error.description` from a connector can contain internal host names. Review what you pass as `detail` for each kind.
- `retryable: true` is a promise about your API. Only set it for operations that are safe to repeat, or pair it with an idempotency key.
- Some HTTP clients do not recognise `application/problem+json`. It is still JSON, so they can parse it as such.

### Related
- [Status Code Mapper](../status-code-mapper/) — which Mule error gets which status and `kind`; its output feeds this transform
- [JSON Schema Validation](../../validation/json-schema-validation/) — turning a validation report into the `errors` list
- [APIkit Validation Errors](../apikit-validation-errors/) — auto-validation error details
- [RFC 9457](https://www.rfc-editor.org/rfc/rfc9457.html)
