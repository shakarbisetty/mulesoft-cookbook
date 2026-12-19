## Circuit Breaker with Object Store
> Stop calling a backend that is down: count its failures, refuse calls for a cooldown, then let exactly one call through to see if it is back. Tell the caller when to return.

### When to Use
- A backend is down or hanging, and every call to it costs a thread and a timeout
- The callers retry on their own (a retry loop, an AI agent) and need to be told to stop and when to come back
- You want one probe after the cooldown, not all the waiting traffic at once

### Files
| File | What it is |
|------|------------|
| [`breaker-step.dwl`](breaker-step.dwl) | The stored state and one event in (a request, a success, a failure); the decision and the state to store out |
| [`sample-steps.json`](sample-steps.json) | Eighteen steps to run it against |
| [`outage-sim.dwl`](outage-sim.dwl) | A 3-minute outage on a timeline: calls that still reach the backend with no breaker, with this recipe as first written, and with one probe |
| [`outage-input.json`](outage-input.json) | The timeline: 2 requests a second for 5 minutes, three kinds of outage |

### The rule

| State | A request arrives | A call comes back |
|---|---|---|
| `closed` | call the backend | failure: count it, open at 5 in a row. Success: count back to 0 |
| `open`, cooldown not over | refuse: `APP:CIRCUIT_OPEN`, 503, `Retry-After` = seconds left | ignored (it started before the circuit opened) |
| `open`, cooldown over | this call is **the probe**; state becomes `half-open` | |
| `half-open`, probe is out | refuse: 503, `Retry-After` = seconds until the probe is given up on | probe succeeds: `closed`. Probe fails: `open`, cooldown starts again |
| `half-open`, probe never answered | this call takes over as the probe | |

What counts as a failure is a list in the policy: `HTTP:CONNECTIVITY`, `HTTP:TIMEOUT`, `HTTP:SERVICE_UNAVAILABLE`, `HTTP:BAD_GATEWAY`, `HTTP:GATEWAY_TIMEOUT`, and the two `APP:` names [error mapping](../../global/error-type-mapping/) gives the connectivity and timeout types. A 400 or a 404 is an answer, so it doesn't count. A 429 doesn't count either: the backend is up and has said when to come back. A 500 is left out on purpose, because one request that always breaks the backend would shut the door for everybody. If you rename errors with error mapping, note that `APP:UPSTREAM_BUSY` covers both 429 and 503, so count on the `HTTP:` type, or split that name.

### Running it

```bash
dw run -i payload=sample-steps.json -f breaker-step.dwl
```

```text
nothing stored yet                          call
first timeout                               count          failure 1 of 5
fourth timeout                              count          failure 4 of 5
fifth timeout                               open           5 failures in a row
fifth failure is a 503                      open           5 failures in a row
a 404 from the backend                      ignore         not a breaker failure
a 429 from the backend                      ignore         not a breaker failure
fifth timeout, 2 minutes after the fourth   count          failure 1 of 5 (the old ones no longer count)
success after 3 failures                    reset count
request, open for 1 s                       reject         503, Retry-After 29
request, open for 29.5 s                    reject         503, Retry-After 1
request, open for 30 s                      probe          state becomes half-open
second request while the probe is out       reject         503, Retry-After 8
probe never answered, 10 s later            probe          this call takes over
probe succeeds                              close
probe times out                             open           cooldown starts again
late timeout from before the trip           ignore
late success from before the trip           ignore
```

(Laid out as a table for reading. The script returns JSON, with `write: true` on the steps that change the stored state.)

`Retry-After` is never 0. "Come back now" is the retry storm this recipe is here to stop.

### What one probe is worth

```bash
dw run -i payload=outage-input.json -f outage-sim.dwl
```

Two requests a second for five minutes. The backend is down from 0:20 to 3:20. Threshold 5, cooldown 60 s in both breaker setups. This is arithmetic on a timeline, not a load test.

**The backend hangs, and every call times out after 10 s**

| Setup | Calls that reached the dead backend | Refused at once | First success after it came back |
|---|---|---|---|
| No breaker | 360 | 0 | at once |
| Expiring entry (this recipe as first written) | 72 | 417 | 64.5 s later |
| One probe | 26 | 398 | 32 s later |

**The backend refuses connections at once:** 360, 15 and 7 calls.

**The backend answers 503 at once:** 360, 360 and 7 calls. The first version only counted `HTTP:CONNECTIVITY` and `HTTP:TIMEOUT`, so a backend that answered 503 never opened it.

Three things the numbers show:

- **An expiring entry is not a half-open state.** When the OPEN entry expires, the circuit is closed for everybody and the count is back at 0. With a hanging backend, every request that arrives in the next 12 s goes through before the fifth timeout is recorded: 24 calls each time, where one would do.
- **Late failures keep the old circuit open longer.** Calls that were already waiting when it opened store OPEN again as they time out, which starts the entry's lifetime again. In the run above, that kept callers out for 64.5 s after the backend was back.
- **No breaker that counts failures stops the first pile-up.** In all three setups 20 calls were waiting on the backend at once before the first timeout came back. That needs a short timeout and a limit on concurrent calls ([Bulkhead Isolation](../../recovery/bulkhead-isolation/)).

The simulation models the expiring entry as: both entries live 60 s from their last write, and expire exactly on time. The Object Store v2 documentation says overwriting a key resets a static TTL. On a local store the expiration thread runs on an interval, so expiry can be late by up to that interval.

### Tell the caller when to come back

A refused call raises `APP:CIRCUIT_OPEN`. [`status-map.dwl`](../../http-errors/status-code-mapper/status-map.dwl) now has a row for it: 503, retry `yes`, and safe to repeat for any method, because the backend was never called. Passed on to [`backoff-plan.dwl`](../exponential-backoff-jitter/backoff-plan.dwl) with its default 15 s budget:

| Refusal | Plan |
|---|---|
| `Retry-After: 29` (just opened) | don't retry now: waiting 29 s would pass the budget |
| `Retry-After: 8` (probe is out) | retry once, after 8 s |

So a caller that follows the plan stops looping and reports "unavailable, back in about 29 s".

### Wiring it into a Mule flow

This part has **not been run**. The DataWeave was run; the flow below is a sketch to adapt. Operation names, `failIfPresent` and the `OS:` errors are from the Object Store Connector 1.3 reference.

```xml
<!-- no entryTtl: the cooldown is a time inside the stored state, not an expiry -->
<os:object-store name="Breaker_Store" persistent="true"/>
<!-- the probe claim does expire, so a probe that never reports back cannot block the next one -->
<os:object-store name="Breaker_Probe_Store" persistent="true"
                 entryTtl="10" entryTtlUnit="SECONDS"
                 expirationInterval="5" expirationIntervalUnit="SECONDS"/>

<flow name="get-orders">
    <http:listener config-ref="HTTP_Listener" path="/api/orders">
        <http:response statusCode="#[vars.httpStatus default 200]"/>
        <http:error-response statusCode="#[vars.httpStatus default 500]">
            <http:body>#[payload]</http:body>
            <http:headers>#[if (vars.retryAfter != null) { "Retry-After": vars.retryAfter as String } else {}]</http:headers>
        </http:error-response>
    </http:listener>

    <!-- 1. one Object Store read per request -->
    <os:retrieve key="breaker:order-service" objectStore="Breaker_Store" target="breakerState">
        <os:default-value>#[{ status: "closed", failures: 0 }]</os:default-value>
    </os:retrieve>

    <!-- 2. decide: breaker-step.dwl with event "request" -->
    <ee:transform>
        <ee:variables>
            <ee:set-variable variableName="step" resource="dwl/breaker-step.dwl"/>
        </ee:variables>
    </ee:transform>

    <choice>
        <when expression="#[vars.step.decision == 'reject']">
            <set-variable variableName="retryAfter" value="#[vars.step.reject.retryAfterSeconds]"/>
            <raise-error type="APP:CIRCUIT_OPEN" description="order-service is not being called right now"/>
        </when>
        <when expression="#[vars.step.decision == 'probe']">
            <!-- 3. claim the probe. A second request that decided the same thing fails here -->
            <os:store key="breaker:order-service" objectStore="Breaker_Probe_Store" failIfPresent="true">
                <os:value>#[now()]</os:value>
            </os:store>
            <os:store key="breaker:order-service" objectStore="Breaker_Store">
                <os:value>#[vars.step.state]</os:value>
            </os:store>
        </when>
    </choice>

    <!-- 4. the call, then tell the breaker how it went -->
    <try>
        <http:request config-ref="Order_Service" path="/orders" method="GET" responseTimeout="10000"/>
        <flow-ref name="breaker-record"/>
        <error-handler>
            <on-error-propagate type="HTTP:CONNECTIVITY, HTTP:TIMEOUT, HTTP:SERVICE_UNAVAILABLE, HTTP:BAD_GATEWAY, HTTP:GATEWAY_TIMEOUT">
                <flow-ref name="breaker-record"/>
            </on-error-propagate>
        </error-handler>
    </try>
</flow>
```

Left out: the small transform that builds the script's input before step 2 (`state: vars.breakerState`, `now`, `event`), and `breaker-record`, which runs the same script with `event: "success"` or `"failure"` and stores `state` only when `write` is true. Map `OS:KEY_ALREADY_EXISTS` from step 3 to the same `APP:CIRCUIT_OPEN`. The flow's error handler sets `httpStatus` and the body from [Status Code Mapper](../../http-errors/status-code-mapper/) and [Problem Details](../../http-errors/rfc7807-problem-details/).

The first version of this recipe set a `httpStatus` variable to 503 but its listener had no response configuration. The Mule error-handling documentation says a listener without one answers with the payload on success and `error.description` on error. Read against that, the open branch returned 200 with an error body, and the failure branch returned 500 with the description in place of the JSON. Neither was a 503.

### Gotchas
- **One state per backend.** The key is `breaker:` plus a backend name. One key for the whole app means one slow backend shuts every route.
- **Object Store calls are not free.** On CloudHub, Object Store v2 allows 10 requests a second per app on the base subscription and 100 with the premium add-on, and a read that finds nothing still counts. The first version made three Object Store calls for every successful request. This one makes one read, and writes only when the state changes. That is still one call per request. If your traffic is above the limit, keep the state in a store with `persistent="false"`, where each worker opens its own circuit, or read the shared state at most once a second.
- **Two workers, one probe.** The claim in step 3 relies on the store refusing a second `failIfPresent` write. The connector reference says operations are synchronized per key, and across nodes in cluster mode. The Object Store v2 page says distributed locking is not available on CloudHub with Object Store v2. Expect an occasional second probe there.
- **The count is read, then written.** Two failures that land together can be counted as one. The circuit opens a little late, never early.
- **Retry in one layer.** If an `until-successful` sits inside the breaker, each of its attempts is a call. Count the final failure, not each attempt, or five failed requests become twenty.
- **Log every change of state**, with the backend name. A circuit that opens every afternoon is a finding about the backend.
- **Decide what an open circuit returns.** This recipe returns an error. For a read, [Cached Fallback](../../recovery/cached-fallback/) can answer with older data and say so.
- **Not the same as the gateway policy.** Flex Gateway's Circuit Breaker policy limits connections and pending requests to an upstream and answers 503 at the limit. It doesn't count failures and has no half-open state. The Anypoint MQ subscriber has its own circuit breaker with one test message after the trip timeout ([Anypoint MQ Circuit Breaker](../../../messaging/anypoint-mq-circuit-breaker/)).

### Related
- [Exponential Backoff with Jitter](../exponential-backoff-jitter/) — spreads retries out; this recipe is what stops them
- [Status Code Mapper](../../http-errors/status-code-mapper/) — the row for `APP:CIRCUIT_OPEN`
- [Idempotency Key](../idempotency-key/) — what makes a repeated POST safe once the circuit closes
- [Cached Fallback](../../recovery/cached-fallback/) — serve older data while the circuit is open
- [Bulkhead Isolation](../../recovery/bulkhead-isolation/) — limit how many calls can wait on one backend
