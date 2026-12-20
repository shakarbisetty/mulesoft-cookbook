## Partial Success with HTTP 207
> Answer a bulk request with counts at the top and one entry for every record that did not go through, each with its own status and what the caller should do about it.

### When to Use
- A bulk operation where some records can succeed while others fail
- The caller retries on its own (a retry loop, an AI agent) and has to know which records to send again, which to fix, and which to leave alone
- "The batch failed" would make the caller redo the records that worked

### Files
| File | What it is |
|------|------------|
| [`batch-result.dwl`](batch-result.dwl) | The records and the per-record failures in; the overall status and the response body out |
| [`sample-batches.json`](sample-batches.json) | Six batches to run it against |
| [`retry-rounds.dwl`](retry-rounds.dwl) | 500 records, 3 of them fail: what the caller sends next with three kinds of answer |
| [`retry-input.json`](retry-input.json) | The batch for that count |

### The rule

**Per record.** Each failure starts as the output of [`status-map.dwl`](../../http-errors/status-code-mapper/status-map.dwl), so a record gets the status it would have had as a single request, and one of four actions:

| Action | When | What the caller does |
|---|---|---|
| `fix-and-resend` | the record is wrong (422 and the other caller-side errors) | change the record; the same record fails again |
| `resend` | the backend was busy or unreachable, and repeating is safe | send the same record again, after `retryAfterSeconds` if given |
| `check-before-resend` | a timeout on a write with no idempotency key | the backend may have written it; look before sending again |
| `report` | nothing the caller can change | tell a person |

**For the whole request.**

| What happened | Status | `status` in the body |
|---|---|---|
| Every record went through | 200 | `complete` |
| Some did, some did not | 207 | `partial` |
| None did, all for the same reason | that reason's status (422, 503 with `Retry-After`, ...) | `failed` |
| None did, for different reasons | 207 | `failed` |

207 Multi-Status comes from WebDAV (RFC 4918), where the body is XML. Using it with a JSON body is a convention, not a standard. It is a 2xx, so a caller that only reads the status line sees success. That is why the body starts with a `status` word, and why a request where nothing went through does not get a 2xx when one failure status describes it.

### Running it

```bash
dw run -i payload=sample-batches.json -f batch-result.dwl
```

```text
8 customers, 4 did not go through             207   partial    4 of 8 ok   resend 2, fix 1, check 1
everything went through                       200   complete   3 of 3 ok
every record is invalid                       422   failed     0 of 2 ok   fix 2
circuit open for every record                 503   failed     0 of 3 ok   resend 3, Retry-After 29
nothing went through, for different reasons   207   failed     0 of 2 ok   fix 1, report 1
records with no id                            207   partial    1 of 2 ok   fix 1 (by index)
```

(Laid out as a table for reading. The script returns JSON.)

The body for the first batch:

```json
{
  "status": "partial",
  "summary": { "total": 8, "succeeded": 4, "failed": 4,
               "resend": 2, "fixAndResend": 1, "checkBeforeResend": 1, "report": 0 },
  "resend": { "records": [4, 7], "afterSeconds": 5 },
  "failures": [
    { "index": 2, "id": "C-1003", "status": 422, "code": "VALIDATION", "action": "fix-and-resend",
      "detail": "email is not a valid address" },
    { "index": 4, "id": "C-1005", "status": 504, "code": "UPSTREAM_TIMEOUT", "action": "resend",
      "detail": "A backend system did not complete this record." },
    { "index": 5, "id": "C-1006", "status": 504, "code": "UPSTREAM_TIMEOUT", "action": "check-before-resend",
      "detail": "A backend system did not complete this record." },
    { "index": 7, "id": "C-1008", "status": 503, "code": "UPSTREAM_UNAVAILABLE", "action": "resend",
      "retryAfterSeconds": 5, "detail": "A backend system did not complete this record." }
  ]
}
```

Things to notice:

- **`index` is always there, `id` only when the record had one.** The index is the record's position in the request, counting from 0. Ids can be missing or repeated; positions cannot.
- **Records 4 and 5 failed the same way and get different actions.** Record 4 carried an idempotency key, so repeating it is safe. Record 5 did not.
- **A backend's own message does not reach the caller.** The failure for record 7 came in with "pool exhausted on crm-db-02". The caller is told a backend did not complete the record. A record's own problem ("email is not a valid address") is passed on.
- **`resend.records` is the list to send again**, so a caller does not have to work it out from the entries.
- **Successes are counted, not listed.** Pass `listAll: true` to list them too, for example when each one returns a new id.

### What the per-record status is worth

```bash
dw run -i payload=retry-input.json -f retry-rounds.dwl
```

500 records. Two are invalid and one times out the first time. The caller allows itself 3 attempts. This is counting, not a load test.

| Answer the caller gets | Records sent | Written more than once | Never written | What the caller knows at the end |
|---|---|---|---|---|
| "The batch failed" | 1,500 | 498 | 2 | it failed 3 times; not which records, or why |
| Per-record results, every failure 422 (this recipe as first written) | 500 | 0 | 3 | 3 records need fixing; one of them has nothing wrong with it |
| Per-record status and action | 501 | 0 | 2 | 2 records need fixing, with the reason for each |

### Wiring it into a Mule flow

This part has **not been run**. The DataWeave was run; the flow below is a sketch to adapt.

```xml
<flow name="bulk-upsert-customers">
    <http:listener config-ref="HTTP_Listener" path="/api/customers/bulk" allowedMethods="POST">
        <http:response statusCode="#[vars.httpStatus default 200]">
            <http:headers>#[if (vars.retryAfter != null) { "Retry-After": vars.retryAfter as String } else {}]</http:headers>
        </http:response>
    </http:listener>

    <set-variable variableName="records" value="#[payload.records]"/>
    <set-variable variableName="failures" value="#[[]]"/>

    <!-- each item carries its own position, so nothing depends on what the payload is after the call -->
    <foreach collection="#[vars.records map ((r, i) -> { index: i, record: r })]">
        <set-variable variableName="item" value="#[payload]"/>
        <try>
            <set-payload value="#[vars.item.record]"/>
            <flow-ref name="upsert-one-customer"/>
            <error-handler>
                <on-error-continue type="ANY">
                    <set-variable variableName="failures" value="#[vars.failures ++ [{
                        errorType: error.errorType.namespace ++ ':' ++ error.errorType.identifier,
                        method: 'PUT',
                        detail: error.description,
                        path: '/records/' ++ (vars.item.index as String)
                    }]]"/>
                </on-error-continue>
            </error-handler>
        </try>
    </foreach>

    <!-- failures -> status-map.dwl -> batch-result.dwl -->
    <set-payload value="#[vars.failures]"/>
    <ee:transform>
        <ee:variables>
            <ee:set-variable variableName="mapped" resource="dwl/status-map.dwl"/>
        </ee:variables>
    </ee:transform>
    <set-payload value="#[{ records: vars.records, failures: vars.mapped }]"/>
    <ee:transform>
        <ee:message>
            <ee:set-payload resource="dwl/batch-result.dwl"/>
        </ee:message>
    </ee:transform>
    <set-variable variableName="httpStatus" value="#[payload.httpStatus]"/>
    <set-variable variableName="retryAfter" value="#[payload.retryAfterSeconds]"/>
    <set-payload value="#[payload.body]"/>
</flow>
```

The Mule documentation says a For Each scope stops at the first element that raises an error, so the `try` with `on-error-continue` around each record is what keeps the batch going. It also says changes to variables inside the scope are still there after it, which is how `failures` is collected.

The first version of this recipe built each result from `payload.id` after the call. After a successful `flow-ref` the payload is whatever the sub-flow returned, so that id depends on the sub-flow handing the record back. It also set a `httpStatus` variable that the listener never read, so the response would have been 200 every time. Both are read from the configuration, not from a run.

### Gotchas
- **Check the request before the loop.** A body that is not JSON, has no `records` array or has more records than you allow is a 400 or a 413 for the whole request, with no per-record list.
- **Sequential means slow when the backend is down.** 500 records that each wait 10 s for a timeout is over an hour. Put the [circuit breaker](../../retry/circuit-breaker-object-store/) inside `upsert-one-customer`: after it opens, the remaining records come back at once as `resend` with a `Retry-After`.
- **`resend` is only as safe as the write.** An upsert can be sent twice. A create cannot, unless each record carries its own [idempotency key](../../retry/idempotency-key/). Without one, a timed-out create is `check-before-resend`.
- **A caller inside Mule will not see a 207 as an error.** The HTTP Request operation raises errors for failure statuses, and 207 is a success. Run the body through [`error-in-200.dwl`](../../http-errors/status-code-mapper/error-in-200.dwl), which now treats `status: "partial"` as a failure signal.
- **Say in the API spec that 207 is possible**, with the body schema. A generated client that only knows 200 may drop the body.
- **Large batches need a size limit or a job.** Past a few thousand records, accept the batch, return 202 with a job id, and let the caller fetch the same result body later.

### Related
- [Status Code Mapper](../../http-errors/status-code-mapper/) — the per-record status, and the check for failures inside a 2xx
- [Exponential Backoff with Jitter](../../retry/exponential-backoff-jitter/) — how long to wait before the resend
- [Idempotency Key](../../retry/idempotency-key/) — what makes resending a create safe
- [Bulk Per-Record Validation](../../validation/bulk-per-record-validation/) — validate before processing
- [Parallel For-Each Collection](../../async-errors/parallel-foreach-collection/) — parallel variant
