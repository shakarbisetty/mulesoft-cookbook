## Saga with Compensating Steps
> Run several steps across systems that share no transaction. If one fails, undo the ones that went through, in reverse order, and tell the caller exactly where things stand.

### When to Use
- One operation touches several systems (inventory, payment, shipping) and no single transaction covers them
- Each step has a step that undoes it
- The caller (a client, an AI agent) has to know after a failure whether everything was undone, and whether it is safe to try again

### Files
| File | What it is |
|------|------------|
| [`saga-outcome.dwl`](saga-outcome.dwl) | The steps and the log of what happened in; the state, the undo steps to run next, and what needs a person out |
| [`sample-sagas.json`](sample-sagas.json) | Nine logs to run it against |

### The rule

Every step is declared with the step that undoes it, or with `undo: null` when it cannot be undone. Every attempt is logged with one of three outcomes:

| Outcome | Meaning | Undo it? |
|---|---|---|
| `ok` | the other system did it | yes |
| `failed` | the other system refused; nothing changed | no |
| `unknown` | no answer (a timeout) | **yes, after checking**: it may have happened |

From the log the script works out one of five states:

| State | Meaning | Safe to send the whole thing again? |
|---|---|---|
| `completed` | every step is done | no need |
| `in-progress` | nothing has failed yet | |
| `undo-pending` | a step failed; `next` lists the undo steps, last step first | not yet |
| `rolled-back` | a step failed and everything before it is undone | **yes** |
| `needs-attention` | an undo failed, or a step that went through has no undo | **no** |

### Running it

```bash
dw run -i payload=sample-sagas.json -f saga-outcome.dwl
```

```text
all three steps succeed                       completed
shipment refused, nothing undone yet          undo-pending      next: refund-payment, release-inventory
shipment refused, both undone                 rolled-back       safe to retry
payment timed out, only inventory released    undo-pending      next: refund-payment (check first)
shipment refused, refund failed               needs-attention   charge-payment: undo refund-payment did not succeed after 1 attempt(s)
email sent, then shipment refused             needs-attention   send-confirmation-email: this step has no undo
first step refused                            rolled-back       safe to retry
shipment refused, inventory released twice    rolled-back       warning: undo for reserve-inventory succeeded more than once
shipment timed out                            undo-pending      next: cancel-shipment (check first), refund-payment, release-inventory
```

(Laid out as a table for reading. The script returns JSON.)

Things to notice:

- **A timeout is not a "no".** In the fourth and ninth logs the step that timed out is on the undo list, marked `checkFirst`. The payment may have been taken.
- **One failed undo does not stop the others.** In the fifth log the refund failed and the inventory was still released. The result names the one step that is still in place.
- **A step with no undo has to be last.** The sixth log also returns a warning that can be checked before anything runs: `send-confirmation-email cannot be undone and is not the last step`.
- **`rolled-back` is the only state that is safe to retry as a whole.** Sending the operation again on top of `needs-attention` repeats the first steps while an earlier charge is still in place.

### What the first version of this recipe did

The first version nested one `try` inside another, each with an `on-error-propagate` handler that called the undo steps. Reading it against the Mule documentation, which says On Error Propagate re-throws the error and makes the containing Try scope fail:

| What failed | Undo calls made | Problem |
|---|---|---|
| Step 3, shipment | refund once, **release twice** | the inner handler released the inventory, re-threw, and the outer handler released it again |
| Step 2, payment, refused | release once | correct |
| Step 2, payment, timed out | release once | **no refund**, though the payment may have gone through |
| Step 3, and the refund then fails | refund attempted | the release that follows it in the same handler is skipped, and the payment stays charged |

In every case the caller got the same body: "Order failed, all steps compensated". This is from the configuration. The flow was not run.

### Wiring it into a Mule flow

This part has **not been run**. The DataWeave was run; the flow below is a sketch to adapt.

```xml
<flow name="place-order">
    <http:listener config-ref="HTTP_Listener" path="/api/orders" allowedMethods="POST">
        <http:response statusCode="#[vars.httpStatus default 201]"/>
    </http:listener>

    <set-variable variableName="sagaId" value="#[attributes.headers.'idempotency-key' default uuid()]"/>
    <set-variable variableName="order" value="#[payload]"/>
    <set-variable variableName="log" value="#[[]]"/>
    <!-- vars.steps: the declared steps, [{ name, undo }], from configuration -->

    <!-- one try, no nesting: every step logs itself, one handler undoes -->
    <try>
        <flow-ref name="do-reserve-inventory"/>
        <flow-ref name="do-charge-payment"/>
        <flow-ref name="do-create-shipment"/>
        <error-handler>
            <on-error-continue type="ANY">
                <!-- what has to be undone, in order -->
                <set-payload value="#[{ steps: vars.steps, log: vars.log }]"/>
                <ee:transform>
                    <ee:variables>
                        <ee:set-variable variableName="outcome" resource="dwl/saga-outcome.dwl"/>
                    </ee:variables>
                </ee:transform>
                <foreach collection="#[vars.outcome.next]">
                    <try>
                        <!-- each undo sends Idempotency-Key: sagaId ++ ':' ++ payload.run -->
                        <flow-ref name="#['undo-' ++ payload.'for']"/>
                        <set-variable variableName="log" value="#[vars.log ++ [{ step: payload.'for', phase: 'undo', outcome: 'ok' }]]"/>
                        <error-handler>
                            <on-error-continue type="ANY">
                                <set-variable variableName="log" value="#[vars.log ++ [{ step: payload.'for', phase: 'undo', outcome: 'failed' }]]"/>
                            </on-error-continue>
                        </error-handler>
                    </try>
                </foreach>
            </on-error-continue>
        </error-handler>
    </try>

    <!-- read the log once more and answer with the state -->
</flow>
```

Left out: the `do-...` sub-flows, each of which appends `{ step, phase: "do", outcome }` to `vars.log`, with `unknown` for `HTTP:TIMEOUT` and `failed` for a refusal, and then re-raises; loading `vars.steps`; and the last transform, which runs the script again and sets the status. For `rolled-back`, return the failed step's own status from [Status Code Mapper](../../http-errors/status-code-mapper/). For `needs-attention`, return 500 with `retryable: false` and the `needsAttention` list.

### Gotchas
- **Send an idempotency key with every step and every undo**, built from the saga id and the step name. An undo may be sent twice (the retry after a timeout, a restart), and a refund that runs twice is worse than one that does not run. See [Idempotency Key](../../retry/idempotency-key/).
- **Keep the log somewhere that survives a restart.** In the sketch it is a flow variable. If the app stops between step 2 and step 3, nothing remembers that a payment was taken. Store the log under the saga id (Object Store, a database table) and resume from it.
- **Undo does not always mean "put it back".** A refund is a new transaction, not a deleted charge. Microsoft's description of the pattern says a compensating transaction "doesn't necessarily return the system data to its state at the start of the original operation".
- **Put the step that cannot be undone last**, after everything that can fail. If it needs a person's approval, ask before the saga starts, not in the middle.
- **Other callers can see the half-done state.** Between step 1 and the end, the inventory is reserved for an order that may never exist. This pattern gives no isolation.
- **The undo itself can be refused by the circuit breaker.** If the payment system is down, the refund fails fast with `APP:CIRCUIT_OPEN`. Log it as `failed` and keep the saga for a later retry.

### Related
- [Idempotency Key](../../retry/idempotency-key/) — what makes a repeated step or undo safe
- [Partial Success with HTTP 207](../../recovery/partial-success-207/) — the same question for many records in one request
- [Circuit Breaker](../../retry/circuit-breaker-object-store/) — what a step sees when its backend is down
- [XA Transaction Rollback](../xa-transaction-rollback/) — one transaction, for resources that support it
