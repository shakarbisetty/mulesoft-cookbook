<!-- type: recipe -->
<!-- added: 2026-04 -->
<!-- updated: 2026-12 -->
<!-- mulesoft-version: 4.x -->
<!-- status: ga -->
<!-- version: 2.0 -->

## When an agent task fails halfway
> Timeouts, retries, handing a case to a person, cancelling, undoing earlier steps, and recording what is still true.

Checked against the A2A 1.0 specification (through its "What's New in v1.0" page and excerpts of sections 3.2 and 3.3), the MuleSoft A2A Connector 2.0 reference and the Agent Network documentation on 31 Dec 2026.

### What changed in v2.0
- v1.0 called `/a2a/tasks/send`. That is A2A 0.3. In A2A 1.0 the method is `SendMessage`.
- v1.0 retried three times on a timeout and then called a fallback agent. A timeout does not mean the work was not done. In the stand-in that sequence books five pickups for one shipment.
- v1.0 said "idempotency is critical" in its gotchas and showed nothing for it. v2.0 shows what a caller can and cannot rely on.
- The Mule XML is out. I have not run A2A Connector 2.x, so this recipe has no Mule XML. v1.0 is in the git history.
- New: a stand-in that runs 13 failure scenes, and a script that decides the next step after one step of a case ends.

### When to Use
- One agent calls another, and the second one does something that cannot simply be done again
- A case with several steps, where a later step can fail after an earlier one has changed something
- Anyone asking "what happens today when a downstream agent times out?"

### Three things that are not the same
| What the caller sees | What it means | What it does not mean |
|---|---|---|
| A task in `TASK_STATE_FAILED` | The agent says the work failed | That nothing happened before it failed |
| A task in `TASK_STATE_REJECTED` | The agent will not do this | That a retry will help |
| No answer before the timeout | The caller stopped waiting | That the work was not done |

### What A2A 1.0 gives you
- Terminal states: `TASK_STATE_COMPLETED`, `TASK_STATE_FAILED`, `TASK_STATE_CANCELED`, `TASK_STATE_REJECTED`. A task in one of them takes no more messages and cannot be cancelled. `CancelTask` on it returns `TaskNotCancelableError`.
- `GetTask` returns the state of a task at any time, including after it ended.
- `SendMessage` waits for a terminal or interrupted state unless the caller sets `returnImmediately`, in which case the task comes back in progress, with its id.
- From an excerpt of section 3.3.2: a server should tell temporary failures from permanent ones, and may give retry guidance.

What it does not give you: a rule for what the caller does next, a way to undo a completed task, or a promise that sending the same message twice is safe. A secondary source I read says `SendMessage` may be idempotent and that an agent can deduplicate on `messageId`. I did not find that sentence in the specification text I could open, so treat deduplication as something to confirm with each agent.

### The rules in this recipe

| Rule | Why |
|---|---|
| No answer is its own case. Ask before you resend | The work may have been done |
| For anything that changes the world, ask for the task back at once | With a task id the caller can ask `GetTask` instead of guessing |
| Keep the `messageId` and resend the same one | An agent that deduplicates returns the first task. One that does not books twice, so find out which it is |
| Retry only a failure the agent marks as retryable, and only a set number of times | Retrying a rejection gets the same rejection |
| A deadline ends in `CancelTask`, and the answer is read | Cancel can be refused because the task already finished |
| Every step that changes something names its undo | `CancelTask` cannot undo a completed task. Only another request can |
| Undo in reverse order, and if an undo fails, stop and hand over | A person needs to know exactly what is still true |
| No fallback agent for a step that changes something, unless the first attempt is known to have failed | Two agents doing the same work is two effects |
| Every case ends with an outcome record | `COMPLETED`, `COMPENSATED` or `NEEDS_PERSON`, the task ids, and what is still true |

A `retryable` flag in the task's metadata is this recipe's convention. So are the outcome names.

### Files

| File | What it is | Run? |
|---|---|---|
| `stand-in/recovery_demo.py` | Three scripted agents on localhost and a caller with a 0.3 s timeout. Standard library only. Not Agent Fabric, not an agent broker, not an A2A SDK. No model is called | Yes, Python 3.13 |
| `next-step.dwl` | Given how one step ended and which earlier steps changed something, says what the caller does next | Yes, DataWeave CLI 2.12.2 |
| `one-step.json` | One step, ready to run: notice failed after booking completed | Input for the script |
| `sample-steps.json` | 12 step endings | Input for the script |

### Run the failures

From the `stand-in` folder:

```bash
python3 recovery_demo.py
```

`booking` books a carrier pickup. `notice` drafts the note to the customer. Results on 31 Dec 2026, 13 scenes. "Pickups booked" is what is true in the world afterwards.

| # | What happens | Result | Pickups booked |
|---|---|---|---|
| 1 | Booking answers in time | Completed | 1 |
| 2 | Booking takes 0.6 s, the caller waits 0.3 s | No answer, and the caller holds no task id | 1 |
| 3 | What v1.0 did: retry three times, then a fallback agent | 4 calls to the first agent, then the fallback | 5 |
| 4 | Resend with the same `messageId`, to an agent that recognises it | The second call returns the first task | 1 |
| 5 | The same, to an agent that does not | The second call books again | 2 |
| 6 | Ask for the task back at once, then poll `GetTask` | Working, then completed on poll 3. No resend | 1 |
| 7 | The agent is stuck. At the deadline the caller cancels | Canceled | 0 |
| 8 | `CancelTask` on a task that already completed | `TaskNotCancelableError` | 1 |
| 9 | The decision for each way a step can end | See below | |
| 10 | Booking completes, notice fails, the caller stops | Stopped. The customer has not been told | 1 |
| 11 | Notice fails once and says it can be retried | Completed on attempt 2 | 1 |
| 12 | Notice fails for good. The caller asks booking to cancel the pickup | Compensated | 0 |
| 13 | The cancellation fails too | Needs a person. The record says what is still true | 1 |

Scene 9:

| A step ends as | The caller |
|---|---|
| Failed, marked retryable | retries |
| Failed, marked retryable, third attempt | undoes earlier steps, then hands to a person |
| Failed, not retryable | undoes earlier steps, then hands to a person |
| Rejected | hands to a person. The same request would be rejected again |
| Input required, nobody there | hands to a person |
| No answer | asks `GetTask` if it has a task id, else resends the same `messageId` |

The outcome record of scene 13:

```json
{
  "caseId": "CASE-34",
  "steps": [
    { "agent": "booking", "taskId": "ac18f093", "state": "TASK_STATE_COMPLETED" },
    { "agent": "notice", "taskId": "92fcd4c2", "state": "TASK_STATE_FAILED", "attempt": 1 }
  ],
  "compensation": [
    { "agent": "booking", "undoes": "PU-1-booking", "taskId": "4df5a520", "state": "TASK_STATE_FAILED" }
  ],
  "outcome": "NEEDS_PERSON",
  "stillTrue": ["pickup PU-1-booking is booked", "the customer has not been told"]
}
```

### Decide the next step

From this folder:

```bash
dw run -i payload=one-step.json -f next-step.dwl
```

Results on 31 Dec 2026 over the 12 endings in `sample-steps.json`: 7 need a person.

| A step ends as | Next |
|---|---|
| Completed | go on |
| Failed, marked retryable, first attempt | retry |
| Failed, marked retryable, third attempt | compensate: cancel the pickup, then a person |
| Failed, not retryable, an earlier step booked a pickup | compensate, then a person |
| Failed, and the earlier step has no undo | a person, with a note that the step cannot be undone |
| Failed on the first step, nothing to undo | a person |
| Rejected | compensate, then a person |
| No answer, the caller holds a task id | `GetTask` |
| No answer, no task id, same `messageId` kept | resend the same message, with a note |
| No answer, no task id, no `messageId` kept | a person: the work may or may not have been done |
| Still working | wait, then cancel at the deadline |
| Input required and nobody there | a person |

### On MuleSoft
From the A2A Connector 2.0 reference and the Agent Network documentation. I have not run any of it.

| Topic | Documented |
|---|---|
| Client operations | Send Message, Get Task, Cancel Task, List Tasks, Subscribe To Task, among others |
| Request timeout | Both client connection types have a Request Timeout, 30 seconds by default |
| Waiting or not | The client Send Message operation has no return-immediately parameter on the page I read. The page mentions `returnImmediately` on the server side, for a listener that handles non-blocking requests |
| Cancel | Cancel Task can raise `A2A:TASK_NOT_CANCELABLE` and `A2A:TASK_NOT_FOUND` |
| Send to an ended task | Send Message can raise `A2A:UNSUPPORTED_OPERATION` |
| Retries | Operations have a reconnection strategy for connectivity errors, and `A2A:RETRY_EXHAUSTED` is in the error lists. The page I read was cut off before any retry counts |
| Failure paths in a broker | The orchestration use case describes explicit routing in Agent Script for inventory shortfalls, payment failures and partial fulfilment. From a search excerpt |

The reference page is long and the last part did not load, so anything near its end is missing from this table.

What I did not find: a built-in undo for a completed downstream task, or a setting that deduplicates a resent message. They may exist. I did not find them on the pages I read.

### Gotchas
- A timeout with no task id is the worst place to be. Arrange to have the id before the work starts.
- `until-successful` around a call that changes something multiplies the change.
- A fallback agent is a second agent that may also succeed.
- "Cancel" and "undo" are different requests. One stops work in progress. The other reverses work that finished.
- An undo can fail. Plan for the record a person will read.
- A retry budget inside the agent and another in the caller multiply.

### Not covered
- Streaming and push notifications as a way to learn that a task ended.
- Undo steps that are themselves long-running.
- A circuit breaker for an agent that keeps failing. See the Circuit Breaker recipe.
- Mule XML for A2A Connector 2.x.

### Related
- [Multi-Agent Orchestration](../multi-agent-orchestration/) - the plan, the case ID and the ledger this recipe builds on
- [A2A in plain words](../../a2a-protocol/) - task states
- [Circuit Breaker](../../../error-handling/retry/circuit-breaker-object-store/) - for sustained failures

### References
- A2A specification: https://a2a-protocol.org/latest/specification/
- What's New in A2A Protocol v1.0: https://a2a-protocol.org/latest/whats-new-v1/
- A2A Connector 2.0 reference: https://docs.mulesoft.com/a2a-connector/latest/a2a-connector-reference
- A2A Connector release notes: https://docs.mulesoft.com/release-notes/connector/a2a-connector-release-notes-mule-4
- Agent network orchestration use case: https://docs.mulesoft.com/agent-network/latest/af-use-case-orchestration
