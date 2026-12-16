## Error Type Mapping
> Rename connector errors to a short list of your own error types, so handlers, status codes and AI agents depend on names you control. Check that renaming never changes the retry advice.

### When to Use
- Several connectors raise errors that should be handled the same way
- Your error handler or [status mapper](../../http-errors/status-code-mapper/) should not know which connector failed
- An AI agent branches on the error name or code you return, and you want that list to stay small and stable

### Files
| File | What it is |
|------|------------|
| [`backend-error-map.json`](backend-error-map.json) | The mapping table: 15 `HTTP:` source types, 6 `APP:` target types |
| [`first-draft-map.json`](first-draft-map.json) | A first attempt that merges too much. The check below fails it twice |
| [`check-mapping.dwl`](check-mapping.dwl) | Compares what the caller is told before and after renaming |

### The rules from the MuleSoft docs
- A custom error type has a namespace and an identifier, like `APP:UPSTREAM_TIMEOUT`. You define it "when mapping or when raising" an error.
- Pick a namespace that fits your app. Do not reuse a connector's namespace: an app using the HTTP and Database connectors "cannot use the HTTP and DB namespaces" for its own types.
- `error-mapping` goes inside the operation whose errors you want renamed, so it applies to that operation only.
- `raise-error` takes a core type (with the implicit `MULE` namespace) or a custom one. It cannot raise another connector's type.
- `APP` is not reserved. It is the name the docs use in their examples. Use whatever namespace you like, as long as it is not a connector's.

### Configuration / Code

The mapping goes on the HTTP Request operation. This part has **not been run in Mule**; the table it is built from was checked with the DataWeave CLI (below).

```xml
<http:request config-ref="Orders_Config" method="GET" path="/orders/{id}">
    <error-mapping sourceType="HTTP:BAD_REQUEST"           targetType="APP:BACKEND_REJECTED"/>
    <error-mapping sourceType="HTTP:UNAUTHORIZED"          targetType="APP:BACKEND_REJECTED"/>
    <error-mapping sourceType="HTTP:FORBIDDEN"             targetType="APP:BACKEND_REJECTED"/>
    <error-mapping sourceType="HTTP:METHOD_NOT_ALLOWED"    targetType="APP:BACKEND_REJECTED"/>
    <error-mapping sourceType="HTTP:NOT_ACCEPTABLE"        targetType="APP:BACKEND_REJECTED"/>
    <error-mapping sourceType="HTTP:UNSUPPORTED_MEDIA_TYPE" targetType="APP:BACKEND_REJECTED"/>
    <error-mapping sourceType="HTTP:NOT_FOUND"             targetType="APP:NOT_FOUND"/>
    <error-mapping sourceType="HTTP:PARSING"               targetType="APP:UPSTREAM_BAD_RESPONSE"/>
    <error-mapping sourceType="HTTP:INTERNAL_SERVER_ERROR" targetType="APP:UPSTREAM_ERROR"/>
    <error-mapping sourceType="HTTP:BAD_GATEWAY"           targetType="APP:UPSTREAM_ERROR"/>
    <error-mapping sourceType="HTTP:TOO_MANY_REQUESTS"     targetType="APP:UPSTREAM_BUSY"/>
    <error-mapping sourceType="HTTP:SERVICE_UNAVAILABLE"   targetType="APP:UPSTREAM_BUSY"/>
    <error-mapping sourceType="HTTP:CONNECTIVITY"          targetType="APP:UPSTREAM_UNAVAILABLE"/>
    <error-mapping sourceType="HTTP:RETRY_EXHAUSTED"       targetType="APP:UPSTREAM_UNAVAILABLE"/>
    <error-mapping sourceType="HTTP:TIMEOUT"               targetType="APP:UPSTREAM_TIMEOUT"/>
    <error-mapping sourceType="HTTP:GATEWAY_TIMEOUT"       targetType="APP:UPSTREAM_TIMEOUT"/>
</http:request>
```

`HTTP:NOT_FOUND` is the sixteenth line and is not in the table, because the right target depends on the call. Here it is mapped to `APP:NOT_FOUND` because this call looks a record up by id, so a backend 404 means the record is missing. On a call where a 404 means something else, map it to `APP:BACKEND_REJECTED` instead. That choice is the reason the mapping lives on the operation and not in one global place.

The handler then needs one case for each `APP:` type, or one `ANY` case that builds the descriptor and calls [`status-map.dwl`](../../http-errors/status-code-mapper/status-map.dwl). That script has a row for each target type in the table.

### Check that renaming changes nothing for the caller

Merging error types is the risky part. `HTTP:PARSING` means the backend answered with something unreadable (do not retry), and `HTTP:BAD_GATEWAY` means the backend's own upstream failed (retry if safe). Put both under one name and one of them gets the wrong advice.

`check-mapping.dwl` catches this. Run `status-map.dwl` on every source type and on every target type, then compare. Run these in this directory:

```bash
# 1. the source and target types as descriptors (any JSON tool will do; this uses python3)
python3 -c "
import json
t = json.load(open('backend-error-map.json'))
json.dump([{'errorType': r['source'], 'method': 'GET'} for r in t], open('/tmp/src.json', 'w'))
json.dump([{'errorType': r['target'], 'method': 'GET'} for r in t], open('/tmp/tgt.json', 'w'))"

# 2. what the caller is told for each
dw run -i payload=/tmp/src.json -f ../../http-errors/status-code-mapper/status-map.dwl > /tmp/before.json
dw run -i payload=/tmp/tgt.json -f ../../http-errors/status-code-mapper/status-map.dwl > /tmp/after.json

# 3. compare
dw run -i payload=backend-error-map.json -i before=/tmp/before.json -i after=/tmp/after.json -f check-mapping.dwl
```

For `backend-error-map.json`: `rows: 15, passed: 15, failed: 0`.

For `first-draft-map.json` (swap the file name in the three steps): `rows: 9, passed: 7, failed: 2`. It put `HTTP:PARSING` under `APP:UPSTREAM_ERROR` (502, no retry became 502, retry if idempotent) and `HTTP:TOO_MANY_REQUESTS` under `APP:UPSTREAM_UNAVAILABLE` (retry yes became retry if idempotent).

### Gotchas
- `error-mapping` applies only to the operation it sits in, not to the flow or the app.
- Anything you do not map keeps its original type, so the handler still needs an `ANY` case.
- The docs example maps a core type (`CONNECTIVITY`). Mapping connector types such as `HTTP:TIMEOUT` uses the same form, but run it before relying on it.
- Keep the target list short. Every new `APP:` type is a new name a caller or an agent may have to learn.
- The earlier version of this README said the original error stays available in `error.cause` after mapping. The docs pages I read do not say so, so that line is removed. Test it in your runtime if you need it.

### Related
- [Status Code Mapper](../../http-errors/status-code-mapper/) — error type to status and retry advice
- [RFC 9457 Problem Details](../../http-errors/rfc7807-problem-details/) — the response body
- [Shared Error Library](../shared-error-library/) — centralize error handlers
- [Custom Business Validation](../../validation/custom-business-validation/) — raise-error for validation
