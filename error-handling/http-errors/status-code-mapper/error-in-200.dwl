%dw 2.0
output application/json

// Some backends answer 200 OK and put the failure in the body. The HTTP
// Request operation only raises an error for a failure status, so the flow
// carries on as if the call worked. Run this on the body of a 200 response
// before you trust it.
//
// Input (payload): the backend's response body.
// Output: { ok: true } or { ok: false, why, backendMessage? }
//
// The signals below are common ones. Every backend has its own, so treat
// this list as a starting point and add the ones your systems use.

fun text(v): String | Null = if (v is String) v else null

var b = payload
var isObj = b is Object

var signal =
    if (!isObj) null
    else if (b.success == false) "success is false"
    else if (b.ok == false) "ok is false"
    else if (b.status is String and (["error", "failed", "failure", "partial"] contains lower(b.status as String))) "status says " ++ (b.status as String)
    else if (b.error != null and b.error != false) "error member present"
    else if (b.errors is Array and !isEmpty(b.errors)) "errors list is not empty"
    else if (b.fault != null) "fault member present"
    else null
---
if (signal == null) { ok: true }
else {
    ok: false,
    why: signal,
    (backendMessage: (text(b.message) default text(b.error) default text(b.error.message) default text(b.fault.faultstring))) if (
        (text(b.message) default text(b.error) default text(b.error.message) default text(b.fault.faultstring)) != null)
}
