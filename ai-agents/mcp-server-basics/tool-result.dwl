%dw 2.0
output application/json
// Turns what the existing Process API answered into what the tool hands back.
//
// In:  payload = one answer from the API:
//        { orderId, status, headers, body }
//      orderId is the argument the tool was called with, status is the HTTP
//      status code of the API call.
// Out: { isError, text }
//      text is the only part the model reads. On success it is a short JSON
//      document with the fields the tool promises and nothing else. On failure
//      it is one sentence that says what happened and what to do next.

// The fields this tool promises. Everything else the API returns stays behind.
var KEEP = ["orderId", "status", "estimatedDelivery", "lastUpdated"]

fun retryAfter(h) = (h["Retry-After"] default h["retry-after"]) as String default ""

fun success(b) = {
    isError: false,
    text: write(
        (b filterObject ((v, k) -> KEEP contains (k as String)))
            ++ { itemCount: sizeOf(b.lines default []) },
        "application/json", { indent: false })
}

fun failure(msg) = { isError: true, text: msg }

var a = payload
var body = a.body default {}
---
a.status match {
    case 200 ->
        // A 200 is only a success if the body is an order.
        if (body.orderId? and body.status?) success(body)
        else failure("The order system answered without an order for $(a.orderId). Do not retry. Tell the customer the status could not be read.")
    case 404 ->
        failure("No order $(a.orderId) was found. Check the order id with the customer. Do not retry with the same id.")
    case s if (s == 401 or s == 403) ->
        failure("This tool is not allowed to read order $(a.orderId). Do not retry.")
    case 429 ->
        failure("The order system is limiting requests." ++
            (if (retryAfter(a.headers) != "") " Retry after $(retryAfter(a.headers)) seconds." else " Retry once after a short wait."))
    case s if (s == 502 or s == 503 or s == 504) ->
        failure("The order system is not available." ++
            (if (retryAfter(a.headers) != "") " Retry after $(retryAfter(a.headers)) seconds." else " Retry once after a short wait."))
    else ->
        failure("The order system failed (status $(a.status)). Do not retry. Tell the customer the status could not be read.")
}
