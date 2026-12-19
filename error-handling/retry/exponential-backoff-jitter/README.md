## Exponential Backoff with Jitter
> Wait longer after each failure, pick the wait at random so clients that failed together don't retry together, and stop on a fixed number of attempts or a time budget. Retry only what is safe to repeat, and honour `Retry-After`.

### When to Use
- A backend fails for a moment (timeout, 503, 429) and a later call may work
- Many callers, including AI agents running in a loop, hit the same backend at once
- You need a clear point where retrying stops and the caller is told

### Files
| File | What it is |
|------|------------|
| [`backoff-plan.dwl`](backoff-plan.dwl) | One failure in, a decision out: retry now or stop, how long to wait, and why |
| [`sample-failures.json`](sample-failures.json) | Eleven failures to run it against |
| [`herd.dwl`](herd.dwl) | Ten clients fail at once: when do their retries land, for three ways of choosing the wait? |
| [`herd-input.json`](herd-input.json) | The random numbers it uses (fixed, so the result can be repeated) |

### What was wrong with the earlier version

The earlier version of this recipe counted attempts with a variable set inside `until-successful` and slept for `1000 * 2^(count-1)` plus up to 500 ms. The Until Successful documentation (Mule 4.13) says each retry "starts with the same variables and values present before the execution of the block", and changes made during a failed attempt "aren't visible in the next execution". So the counter never gets past 1, the computed sleep is always 0, and every retry waits only `millisBetweenRetries`: a fixed 1000 ms, with no jitter. The backoff table it showed never happened.

This was found from the documentation, not by running the old flow.

### The rule

`backoff-plan.dwl` reads the output of [`status-map.dwl`](../../http-errors/status-code-mapper/status-map.dwl) (`retry`, `safeToRepeat`, `retryAfterSeconds`) plus the attempt number, the time spent so far and a random number. It applies these checks in order:

1. **Not safe to repeat:** stop. This covers `fix-first` and `no`, and a timeout on a POST without an idempotency key.
2. **All attempts used:** stop. Default 4, counting the first call.
3. **Wait would pass the time budget:** stop. Default 15 s for the whole request, waits included.
4. **Otherwise retry.** Wait what `Retry-After` asked for, if anything. If not, wait a random time from 0 up to `min(8000, 1000 * 2^(attempt-1))` ms ("full jitter").

`Retry-After` is used as given, because the server said that is the earliest a retry is useful. If it is longer than the budget, the request stops instead of waiting.

### Running it

```bash
dw run -i payload=sample-failures.json -f backoff-plan.dwl
```

```text
timeout on GET, first failure        retry  wait   620  backoff, attempt 1 of 4
timeout on GET, third failure        retry  wait  3240  backoff, attempt 3 of 4
timeout on GET, fourth failure       stop               all 4 attempts used
timeout on POST, no key              stop               not safe to repeat (retry: if-idempotent)
timeout on POST, with key            retry  wait   500  backoff, attempt 1 of 4
backend busy, Retry-After 3          retry  wait  3000  server asked for 3 s
backend busy, Retry-After 30         stop               waiting 30000 ms would pass the 15000 ms budget (300 ms used)
connection refused, second failure   retry  wait  1900  backoff, attempt 2 of 4
backend says bad request             stop               not safe to repeat (retry: no)
our validation failed                stop               not safe to repeat (retry: fix-first)
timeout, tight budget                stop               waiting 1980 ms would pass the 5000 ms budget (4500 ms used)
```

(Laid out as a table for reading. The script returns JSON.)

### Why the jitter matters

```bash
dw run -i payload=herd-input.json -f herd.dwl
```

Ten clients fail at the same moment and retry three times. The busiest 100 ms window in each retry round:

| Wait | Round 1 | Round 2 | Round 3 | Last retry |
|---|---|---|---|---|
| Fixed 1000 ms (what the earlier version did) | 10 | 10 | 10 | 3.0 s |
| `1000 * 2^(k-1)` + 0-500 ms (what it meant to do) | 3 | 4 | 3 | 7.8 s |
| Full jitter, 0 to `1000 * 2^(k-1)` | 3 | 2 | 2 | 4.4 s |

With a fixed wait, all ten come back in the same instant, three times. The random numbers are fixed in `herd-input.json`; other numbers give other counts.

### Wiring it into a Mule flow

This part has **not been run**. The DataWeave was run on the DataWeave CLI; the flow below is a sketch to adapt.

`until-successful` can't carry an attempt count from one try to the next, and it retries on any error. For Each can: its documentation says each iteration "starts with the variables and values from the previous execution of the block". So the loop is a For Each over the attempt numbers, with a flag to skip the rest once the call has succeeded or retrying has stopped.

```xml
<set-variable variableName="outcome" value="pending"/>
<set-variable variableName="startedAt" value="#[now()]"/>
<foreach collection="#[1 to 4]">
    <choice>
        <when expression="#[vars.outcome == 'pending']">
            <try>
                <http:request config-ref="Orders_Config" method="GET" path="/orders/{id}"/>
                <set-variable variableName="outcome" value="done"/>
                <set-variable variableName="result" value="#[payload]"/>
                <error-handler>
                    <on-error-continue type="ANY">
                        <!-- describe the failure, map it (status-map.dwl), then decide (backoff-plan.dwl) -->
                        <ee:transform>
                            <ee:variables>
                                <ee:set-variable variableName="plan" resource="dwl/describe-map-plan.dwl"/>
                            </ee:variables>
                        </ee:transform>
                        <choice>
                            <when expression="#[vars.plan.retryNow]">
                                <scripting:execute engine="groovy">
                                    <scripting:code>Thread.sleep(vars.plan.waitMs as long)</scripting:code>
                                </scripting:execute>
                            </when>
                            <otherwise>
                                <set-variable variableName="outcome" value="stopped"/>
                            </otherwise>
                        </choice>
                    </on-error-continue>
                </error-handler>
            </try>
        </when>
    </choice>
</foreach>
<choice>
    <when expression="#[vars.outcome != 'done']">
        <raise-error type="APP:UPSTREAM_UNAVAILABLE" description="#[vars.plan.why]"/>
    </when>
</choice>
```

`describe-map-plan.dwl` stands for the step that builds the descriptor from `error`, runs the status mapping, and adds `attempt` (the For Each counter), `elapsedMs` (from `vars.startedAt`) and `random: random()`. It isn't in this folder.

### Retry in one layer

If an agent retries a tool call 3 times and the API behind the tool retries its backend 4 times, one stuck request can cost up to 3 x 4 = 12 backend calls. Add a layer and it multiplies again. Decide which layer retries. If the API retries, it should tell its caller not to (`retryable: false` once its own budget is spent). If the caller retries, the API should fail fast and send `Retry-After`.

### Gotchas
- `Thread.sleep()` blocks a thread for the whole wait. Keep the budget short, or move long waits to a queue.
- `Retry-After` can be a number of seconds or an HTTP date. `backoff-plan.dwl` only reads seconds.
- `millisBetweenRetries` on `until-successful` defaults to 60000 ms. If you keep `until-successful` for simple fixed-interval retries, set it on purpose.
- Jitter spreads retries out. It doesn't reduce how many there are. A backend that stays down still gets every retry, which is what a [circuit breaker](../circuit-breaker-object-store/) is for.

### Related
- [Status Code Mapper](../../http-errors/status-code-mapper/) — the `retry` and `safeToRepeat` this recipe reads
- [Idempotency Key](../idempotency-key/) — what makes a repeated POST safe on the server side
- [HTTP 429 Backoff](../../connector-errors/http-429-backoff/) — waiting for `Retry-After`
- [Until Successful Basic](../until-successful-basic/) — fixed-interval retry
- [Circuit Breaker](../circuit-breaker-object-store/) — stop calling a backend that keeps failing
