## Idempotency Key for Write APIs
> Make a POST safe to send twice: remember the caller's Idempotency-Key with the first result, replay that result for a repeat, and refuse a key that comes back with a different request.

### When to Use
- A write (create a refund, place an order) may be retried after a timeout
- The caller is an AI agent or a retry loop that can't know whether the first attempt went through
- You told callers a request is safe to repeat when it carries a key ([Status Code Mapper](../../http-errors/status-code-mapper/)); this is the part that makes that true

### Files
| File | What it is |
|------|------------|
| [`idempotency-decision.dwl`](idempotency-decision.dwl) | Request + what the key store holds in, one of five actions out |
| [`sample-cases.json`](sample-cases.json) | Eleven cases to run it against |
| [`replay-sim.dwl`](replay-sim.dwl) | One refund sent four times: how many refunds are created with no key, a 5-minute key and a 24-hour key |
| [`replay-input.json`](replay-input.json) | The four calls |

### The rule

The header is described in an IETF Internet-Draft, "The Idempotency-Key HTTP Header Field" (draft-ietf-httpapi-idempotency-key-header-08, October 2026). It is a draft, not an RFC. The three reject codes below are the ones it recommends.

| What the store holds for this key | Action | Status |
|---|---|---|
| Nothing | `process`: do the write, store the result under the key | the write's own |
| Same request, finished | `replay`: return the stored status and body, no second write | the stored one |
| Same request, still running | `reject-in-progress` | 409 |
| A different request | `reject-mismatch` | 422 |
| (no key sent, key required) | `reject-missing-key` | 400 |
| A record older than the key lifetime | `process`: **this writes again** | the write's own |

"The same request" is decided by a fingerprint: SHA-256 over the method, the path and the body with its keys sorted at every level. Sorting matters. Without it, a retry whose JSON keys come out in a different order gets a different fingerprint and is refused with 422, even though nothing changed.

### Running it

```bash
dw run -i payload=sample-cases.json -f idempotency-decision.dwl
```

```text
first call                                  process
retry after the first finished              replay              201
retry, body keys in another order           replay              201
retry while the first is running            reject-in-progress  409
same key, amount changed                    reject-mismatch     422
same key, different path                    reject-mismatch     422
no key sent                                 reject-missing-key  400
no key, key not required                    process
retry 23 hours later                        replay              201
retry 25 hours later                        process             (older than the 86400 s lifetime; this writes again)
retry 10 minutes later, 5-minute lifetime   process             (older than the 300 s lifetime; this writes again)
```

(Laid out as a table for reading. The script returns JSON.)

Two things to know about the fingerprint: `40` and `40.00` give the same one, because DataWeave writes both as `40`. The number `40` and the text `"40"` give different ones.

### Choose the key lifetime on purpose

```bash
dw run -i payload=replay-input.json -f replay-sim.dwl
```

One refund, sent at 0 s, 2.5 s, 6 s and again 15 minutes later. The backend takes 4 s.

| Setup | Refunds created |
|---|---|
| No key | 4 |
| Key remembered for 5 minutes | 2 |
| Key remembered for 24 hours | 1 |

The key has to live longer than the longest time a caller might wait before trying again. Publish the lifetime; the draft says an expiration policy should be defined and published.

### Wiring it into a Mule flow

This part has **not been run**. The DataWeave was run; the flow below is a sketch to adapt. Operation names and the `OS:KEY_ALREADY_EXISTS` error are from the Object Store Connector 1.3 reference.

```xml
<os:object-store name="Idempotency_Store" persistent="true" entryTtl="24" entryTtlUnit="HOURS"/>

<flow name="create-refund">
    <http:listener config-ref="HTTP_Listener" path="/api/refunds" allowedMethods="POST"/>
    <set-variable variableName="idemKey" value="#[attributes.headers.'idempotency-key']"/>

    <!-- 1. what do we already hold for this key? -->
    <os:retrieve key="#[vars.idemKey default 'none']" objectStore="Idempotency_Store" target="stored">
        <os:default-value>#[{ state: "none" }]</os:default-value>
    </os:retrieve>

    <!-- 2. decide -->
    <ee:transform>
        <ee:variables>
            <ee:set-variable variableName="decision" resource="dwl/idempotency-decision.dwl"/>
        </ee:variables>
    </ee:transform>

    <choice>
        <when expression="#[vars.decision.action == 'process']">
            <!-- 3. claim the key before doing the work. failIfPresent makes a second
                    request that arrives at the same moment fail here, not write twice -->
            <os:store key="#[vars.idemKey]" objectStore="Idempotency_Store" failIfPresent="true">
                <os:value>#[{ fingerprint: vars.decision.fingerprint, state: "in-progress", storedAt: now() }]</os:value>
            </os:store>
            <flow-ref name="do-the-refund"/>
            <!-- 4. keep the result for repeats -->
            <os:store key="#[vars.idemKey]" objectStore="Idempotency_Store">
                <os:value>#[{ fingerprint: vars.decision.fingerprint, state: "done", storedAt: now(), status: 201, body: payload }]</os:value>
            </os:store>
        </when>
        <when expression="#[vars.decision.action == 'replay']">
            <set-payload value="#[vars.decision.body]"/>
            <set-variable variableName="httpStatus" value="#[vars.decision.status]"/>
        </when>
        <otherwise>
            <raise-error type="APP:CONFLICT" description="#[vars.decision.why]"/>
        </otherwise>
    </choice>
</flow>
```

Step 2 needs the descriptor built first (`request`, `stored`, `now: now()`); that small transform is left out. Pass `stored: null` when `vars.stored.state` is `"none"`. The default value can't be null itself: the connector reference says Retrieve throws `OS:KEY_NOT_FOUND` when the key is missing and the default resolves to null. Map `OS:KEY_ALREADY_EXISTS` from step 3 to 409. The `otherwise` branch should return the decision's own status (400, 409 or 422); a single `APP:CONFLICT` is a simplification.

### Gotchas
- **If the write fails, remove the key** (or store the failure), or the caller's retry gets 409 until the entry expires.
- **A crash between step 3 and step 4** leaves the key "in-progress" for the whole lifetime. Give in-progress entries a shorter life, or store a deadline in them.
- The Object Store reference says operations are synchronized at the key level, and across nodes in cluster mode. Outside a cluster it warns of inconsistent results across nodes. A unique constraint on the key in the backend's own database is the stronger guarantee.
- `idempotent-message-validator` is a different tool. It rejects a duplicate with `MULE:DUPLICATE_MESSAGE`; it doesn't return the first result. Its default store is not persistent and keeps entries for 5 minutes.
- The stored body is returned to whoever sends the key. Scope the store key by client (`clientId ++ ":" ++ key`) so one caller can't read another's result.

### Related
- [Status Code Mapper](../../http-errors/status-code-mapper/) — marks a request safe to repeat when it carries a key
- [Exponential Backoff with Jitter](../exponential-backoff-jitter/) — when and how long to wait before the repeat
- [Redelivery Policy](../idempotent-redelivery/) — counting failed deliveries on a queue listener
