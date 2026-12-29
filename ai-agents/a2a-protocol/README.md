<!-- type: guide -->
<!-- added: 2026-04 -->
<!-- updated: 2026-12 -->
<!-- mulesoft-version: 4.x -->
<!-- status: ga -->
<!-- version: 2.0 -->

# A2A in plain words: agents calling agents

> What an agent card, a task, a message and an artifact are in A2A 1.0, a minimal exchange you can run, and what changed since 0.3.

Checked against the A2A 1.0 specification, its "What's New in v1.0" page, `a2a.proto`, and the MuleSoft A2A Connector release notes on 28 Dec 2026.

## What changed in v2.0 of this guide

v1.0 of this guide was written for A2A 0.3.0 and A2A Connector 1.0.1. Both have moved.

- A2A 1.0.0 is the released version of the protocol. It renames every method, changes how roles, states and parts are written, and reorganises the agent card.
- A2A Connector 2.0.0 (3 Aug 2026) moved the connector to A2A 1.0.0. The release notes call it a breaking change. 2.0.1 (2 Nov 2026) is the latest.
- The Mule XML in v1.0 of this guide used connector 1.x elements, including the stream listener that 2.0 removed. I took it out. The documentation I read names the 2.x elements and shows no XML, and I have not run the connector, so this guide has no Mule XML. v1.0 is in the git history.
- New: a stand-in to run a 1.0 exchange, and a script that checks an agent card.

## MCP and A2A

MCP gives an agent tools. A2A gives it colleagues. A tool does one thing when called and returns. An agent on the other end of A2A can take the work, ask a question back, keep going after the caller has hung up, and refuse.

| Use a tool when | Use another agent when |
|---|---|
| The call has fixed inputs and one answer | The work may need a question back before it can finish |
| It finishes in one call | It can run past the call and be asked about later |
| You own the logic, or it is a plain API | Another team owns it, with its own model, rules and release cycle |
| The caller decides every step | The other side decides how to do the work |

If none of the right-hand column applies, a tool is enough.

## The four words

| Word | What it is | Required fields in 1.0 |
|---|---|---|
| Agent card | A JSON document the agent publishes at `/.well-known/agent-card.json`: who it is, where to call it, what it can do | `name`, `description`, `version`, `supportedInterfaces`, `capabilities`, `defaultInputModes`, `defaultOutputModes`, `skills` |
| Message | One turn, from the caller (`ROLE_USER`) or the agent (`ROLE_AGENT`) | `messageId`, `role`, `parts` |
| Task | The unit of work the remote agent tracks. The server makes its id | `id`, `status` |
| Artifact | What a task produced | `artifactId`, `parts` |

A part carries exactly one of `text`, `raw`, `url` or `data`.

Task states: `TASK_STATE_SUBMITTED`, `TASK_STATE_WORKING`, then either an interrupted state (`TASK_STATE_INPUT_REQUIRED`, `TASK_STATE_AUTH_REQUIRED`) or a terminal one (`TASK_STATE_COMPLETED`, `TASK_STATE_FAILED`, `TASK_STATE_CANCELED`, `TASK_STATE_REJECTED`). A task in a terminal state takes no more messages.

## A minimal exchange

The card:

```json
{
  "name": "Carrier Booking Agent",
  "description": "Books carrier pickups for shipments and answers questions about pickup hours.",
  "version": "1.0.0",
  "supportedInterfaces": [
    { "url": "https://carrier-agent.example.com/a2a", "protocolBinding": "JSONRPC", "protocolVersion": "1.0" }
  ],
  "capabilities": { "streaming": false, "pushNotifications": false },
  "defaultInputModes": ["text/plain"],
  "defaultOutputModes": ["text/plain", "application/json"],
  "skills": [
    { "id": "book-pickup", "name": "Book a pickup",
      "description": "Books a carrier pickup for one shipment. Needs a shipment id and a pickup date.",
      "tags": ["logistics", "booking"],
      "examples": ["Book a pickup for SHP-4471 on 2027-01-06"] }
  ]
}
```

The request, with the header `A2A-Version: 1.0`:

```json
{
  "jsonrpc": "2.0", "id": 1, "method": "SendMessage",
  "params": {
    "message": {
      "messageId": "6f0c1a52-3f0e-4b7c-9a55-2f4e1f6f8a10",
      "role": "ROLE_USER",
      "parts": [{ "text": "Book a pickup for SHP-4471" }]
    }
  }
}
```

The reply is a task that is waiting for the caller:

```json
{
  "jsonrpc": "2.0", "id": 1,
  "result": {
    "task": {
      "id": "0b8f6c1e-3a52-4d0e-8a77-5d3c2b1a9e44",
      "contextId": "c2a4e6f8-1b3d-4f5a-9c7e-0a1b2c3d4e5f",
      "status": {
        "state": "TASK_STATE_INPUT_REQUIRED",
        "message": { "messageId": "…", "role": "ROLE_AGENT",
                     "parts": [{ "text": "Which date should I book the pickup for SHP-4471? Use YYYY-MM-DD." }] }
      }
    }
  }
}
```

The caller answers with a new message that carries the same `taskId` and `contextId`. The task then reaches `TASK_STATE_COMPLETED` and has an artifact.

## Run it

From the `stand-in` folder:

```bash
python3 a2a_demo.py
```

One script starts the remote agent on localhost and plays the calling agent. Standard library only. It is not an A2A SDK and not Mule, and no model is called. Results on 28 Dec 2026:

| # | The caller does | The remote agent answers |
|---|---|---|
| 1 | Reads the card | 1 skill, JSONRPC 1.0 at `/a2a` |
| 2 | Asks about pickup hours | A Message, and no task |
| 3 | Asks for a booking with no date | A task, `TASK_STATE_INPUT_REQUIRED`, with a question |
| 4 | Sends the date on the same task | `TASK_STATE_COMPLETED`, with an artifact |
| 5 | Sends one more message to that task | Refused: the task is in a terminal state |
| 6 | Books with `returnImmediately` | A task, `TASK_STATE_WORKING` |
| 7 | Calls `GetTask` until it is done | `TASK_STATE_COMPLETED`, after 4 calls in my run |
| 8 | Cancels a third booking while it works | `TASK_STATE_CANCELED` |
| 9 | Cancels the booking that completed | Refused: not cancelable |
| 10 | Sends a 0.3 request, with no version header | Refused: version not supported |
| 11 | Adds the header, keeps `message/send` | Refused: no such method |
| 12 | Uses `SendMessage` with the 0.3 body | Refused: role must be `ROLE_USER` |
| 13 | Fixes the role, keeps `kind` in the part | Refused |

Rows 10 to 13 are one 0.3 client being fixed one step at a time. Refusing a part that still has `kind` is this stand-in's rule. A real server may ignore the extra field. The error names are the specification's, and the numeric codes are the stand-in's.

## From 0.3 to 1.0

| | 0.3 | 1.0 |
|---|---|---|
| Send | `message/send` | `SendMessage` |
| Stream | `message/stream` | `SendStreamingMessage` |
| Read a task | `tasks/get` | `GetTask` |
| List tasks | not there | `ListTasks` |
| Cancel | `tasks/cancel` | `CancelTask` |
| Reconnect to a stream | `tasks/resubscribe` | `SubscribeToTask` |
| Role | `user`, `agent` | `ROLE_USER`, `ROLE_AGENT` |
| State | `completed`, `input-required` | `TASK_STATE_COMPLETED`, `TASK_STATE_INPUT_REQUIRED` |
| Part | `{"kind": "text", "text": "…"}` | `{"text": "…"}` |
| Where to call | `url` on the card | `supportedInterfaces[]`, each with a binding and a version |
| Version | `protocolVersion` on the card | per interface, and an `A2A-Version` header on each request |
| End of a stream | a `final` flag on the event | the stream closes |
| Wait or not | | `returnImmediately` in the request configuration |

A request with no `A2A-Version` is read as 0.3.

## Check a card

From this folder:

```bash
dw run -i payload=old-card.json -f card-check.dwl
```

`card-check.dwl` reports missing required fields as errors, fields that only existed in 0.3 as leftovers, and a few things worth a look as notes. `old-card.json` is the card v1.0 of this guide showed. Results on 28 Dec 2026 over the 12 cards in `sample-cards.json`: 4 ready, 8 not.

| Card | Result |
|---|---|
| A 1.0 card | ready |
| The card v1.0 of this guide showed | 1 error (no `supportedInterfaces`), 1 leftover (`url`) |
| A 0.3 card with every old field | 1 error, 5 leftovers |
| Half migrated: interfaces added, `url` kept | 1 leftover |
| Interface without a protocol version | 1 error |
| Protocol version written as `1.0.0` | 1 error |
| Two interfaces, 1.0 and 0.3 | ready |
| Plain http address | ready, with a note |
| No skills | 1 error |
| A skill with no tags | 1 error |
| No security schemes | ready, with a note |
| No description | 1 error |

"Ready" means no errors and no leftovers. It does not mean the agent works. The script checks that a security scheme is present, not that it is right. The scheme in the sample cards is a placeholder and its shape was not checked.

## On Mule

From the A2A Connector release notes and the upgrade page for 2.x. I have not run any of it.

| Topic | Connector 1.x | Connector 2.x |
|---|---|---|
| Protocol | A2A 0.3.0 | A2A 1.0.0 |
| Runtime | Mule 4.9.8+, Java 17 | Mule 4.9.8+, Java 17 |
| Transports | JSON-RPC | JSON-RPC and HTTP+JSON on one connection. No gRPC |
| Server connection | agent path | agent path plus a required interfaces block, one entry per protocol and path. Startup fails if they don't match the card |
| Listening | a task listener and a separate stream listener | one task listener for blocking, non-blocking and streaming. The stream listener is removed |
| Client connection | one client connection | a JSON-RPC client connection or an HTTP+JSON one. Sends `A2A-Version: 1.0` by default |
| Reconnect | Task Resubscribe | Subscribe To Task |
| New operations | | List Tasks, Get Tasks, Get Tasks By Context, Set Task Metadata |
| Errors | `REQUEST_TIMEOUT`, `METHOD_NOT_FOUND`, `JSON_RPC_ERROR` | removed. `VERSION_UNSUPPORTED` and four others added |

Two rules the 2.x notes state that match the stand-in: one `SendMessage` at a time per task, and a task in a terminal state cannot take another message.

## Gotchas

- A 0.3 client fails against a 1.0 agent at the first call, and then three more times. See rows 10 to 13.
- The server makes the task id. A caller that sends its own id for a new task gets "task not found".
- A reply can be a Message with no task. Don't write the caller as if every call returns a task.
- `TASK_STATE_INPUT_REQUIRED` is not a failure. The caller has to answer on the same task.
- A card with no `securitySchemes` declares no authentication. Check that this is what you mean.
- Upgrading the connector from 1.x to 2.x changes what goes over the wire. Agents on both sides have to move together, or the card has to offer both versions.

## Not covered

- Streaming, push notifications, signed cards, multi-tenancy, the HTTP+JSON and gRPC bindings.
- Mule XML for connector 2.x.
- Authentication between agents.

## Related

- [Agent card registry](../a2a-advanced/agent-card-registry/) - publishing and finding cards
- [Protocol versioning](../a2a-advanced/protocol-versioning/) - running two versions side by side
- [MCP Server Basics](../mcp-server-basics/) - the tool side

## References

- A2A specification: https://a2a-protocol.org/latest/specification/
- What's New in A2A Protocol v1.0: https://a2a-protocol.org/latest/whats-new-v1/
- a2a.proto: https://github.com/a2aproject/A2A/blob/main/specification/a2a.proto
- A2A Connector release notes: https://docs.mulesoft.com/release-notes/connector/a2a-connector-release-notes-mule-4
- Upgrading and Migrating A2A Connector to Version 2.x: https://docs.mulesoft.com/a2a-connector/latest/a2a-connector-upgrade-migrate
