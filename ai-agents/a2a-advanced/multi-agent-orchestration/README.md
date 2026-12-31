<!-- type: recipe -->
<!-- added: 2026-04 -->
<!-- updated: 2026-12 -->
<!-- mulesoft-version: 4.x -->
<!-- status: ga -->
<!-- version: 2.0 -->

## Orchestrating several agents without losing control
> One orchestrator, clear hand-offs, a case ID on every call, limits on depth and loops, and each agent keeping its own tools.

Checked against the A2A 1.0 specification and the MuleSoft Agent Network documentation and Agent Fabric release notes on 30 Dec 2026.

### What changed in v2.0
- v1.0 was one Mule flow that called two agents with `tasks/send` and parts written as `{type: "text"}`. That is A2A 0.3. In A2A 1.0 the method is `SendMessage`, the role is `ROLE_USER`, and a part carries `text`, `raw`, `url` or `data`.
- v1.0 read the answer from `payload.result.task.message.parts[0].text`. A 1.0 answer is a task with a status and artifacts, or a message.
- v1.0 named the risks in its gotchas (loops, failures, task ids) and showed nothing for them. v2.0 is about those.
- The Mule XML is out. I have not run A2A Connector 2.x or an agent broker, so this recipe has no Mule XML and no agent network file. v1.0 is in the git history.
- New: a stand-in with one orchestrator and three agents, and a script that checks one hand-off before it is sent.

### When to Use
- Work that needs more than one specialist agent, in an order that matters
- Agents owned by different teams, each with its own tools
- Anyone asking "what stops two of our agents calling each other forever?"

### The rules in this recipe

| Rule | Why |
|---|---|
| One orchestrator holds the plan. Specialists do not call each other | A loop needs two agents that can call each other |
| The orchestrator holds no tools | It decides who does the work. It cannot do the work around them |
| Every hand-off carries a case ID | A receiving agent can make its own `contextId` and `taskId`, so those cannot be relied on to tie the calls together |
| Every hand-off carries a hop count, and there is a limit | A chain that gets too deep is refused |
| Every hand-off carries the path so far, and an agent refuses a call that already passed through it | A loop is refused on the first repeat |
| The orchestrator may call only the agents in its plan | A new agent in the registry is not automatically a colleague |
| A case has a budget of hand-offs | A plan that keeps trying stops |
| The orchestrator keeps a ledger: step, agent, the agent's task id, state | When a step fails, you know which step and which task |
| The orchestrator stops at the first step that does not complete | The third agent should not act on work the second one did not do |

`caseId`, `hop` and `path` travel in `message.metadata`. That is this recipe's convention. A2A defines `metadata` as a free map and does not define these keys.

### A hand-off

```json
{
  "jsonrpc": "2.0", "id": 1, "method": "SendMessage",
  "params": {
    "message": {
      "messageId": "0b6a3c1e-7c2e-4a0b-9d55-1f4e1f6f8a10",
      "role": "ROLE_USER",
      "parts": [{ "text": "Book a new pickup for SHP-4471 on 2027-01-06." }],
      "metadata": { "caseId": "CASE-2291", "hop": 1, "path": ["shipment-desk"] }
    }
  }
}
```

Sent with the header `A2A-Version: 1.0`.

### Files

| File | What it is | Run? |
|---|---|---|
| `stand-in/orchestration_demo.py` | An orchestrator and three scripted agents on localhost, then the same three with no orchestrator. Standard library only. Not Agent Fabric, not an agent broker, not an A2A SDK. No model is called | Yes, Python 3.13 |
| `handoff-check.dwl` | Checks one hand-off before it is sent: shape, case ID, hop, path, plan, skill, budget | Yes, DataWeave CLI 2.12.2 |
| `one-handoff.json` | One complete hand-off, ready to run | Input for the script |
| `sample-handoffs.json` | 12 hand-offs | Input for the script |

### Run the orchestration

From the `stand-in` folder:

```bash
python3 orchestration_demo.py
```

The case is a late shipment. `tracking` finds it, `booking` books a new pickup, `notice` drafts the note to the customer. Results on 30 Dec 2026, 15 steps:

| # | What happens | Result |
|---|---|---|
| 1 | The desk runs the plan: tracking, booking, notice | Done. 3 hand-offs, 3 calls between agents |
| 2 | Each specialist made its own `contextId` and `taskId` | 3 context ids for one case, none equal to the desk's |
| 3 | Find the case in the specialists' logs by the desk's `contextId` | 0 of 3 entries |
| 4 | Find it by the case ID in metadata | 3 of 3 entries |
| 5 | The same run with no case ID on the hand-offs | 0 of 3 entries can be tied to the case |
| 6 | The plan with no date: booking asks a question | The desk holds booking's task id. The client holds only the desk's |
| 7 | The desk passes the date to booking on the same task, then goes on | Booking completed, notice completed. 4 hand-offs |
| 8 | Booking fails | Stopped at booking. Notice was called 0 times |
| 9 | The desk asks tracking to use booking's tool | Rejected: tracking has no tool called `book_pickup` |
| 10 | Tools the desk holds itself | 0 |
| 11 | A desk whose plan lists two agents tries to call the third | Refused before any call |
| 12 | A desk with a budget of 4 hand-offs is asked for 6 | 4 sent, then refused |
| 13 | No orchestrator: each agent may ask the others | Did not end. Cut at 40 calls between agents |
| 14 | The same, with a depth limit of 5 hops | Refused on call 6 |
| 15 | The same, each agent refusing a call that already passed through it | Refused on call 4 |

Steps 3 to 5 are the reason for the case ID. Step 13 is three agents that are each reasonable: notice asks tracking where the shipment is, tracking asks booking whether a pickup exists, booking asks tracking where the shipment is. Steps 14 and 15 stop it two ways. The path check stops it sooner, and it does not need a number chosen in advance.

### Check a hand-off

From this folder:

```bash
dw run -i payload=one-handoff.json -f handoff-check.dwl
```

Results on 30 Dec 2026 over the 12 hand-offs in `sample-handoffs.json`: 3 would be sent, 9 held.

| Hand-off | Result |
|---|---|
| A complete hand-off | send |
| No case ID | held |
| No hop count and no path | held, 2 reasons |
| Hop 4, limit 3 | held |
| The target is already in the path | held: this call would loop |
| An agent the desk may not call | held |
| A skill the target does not list on its card | held |
| The seventh hand-off on a budget of six | held |
| The request v1.0 of this recipe showed | held, 3 reasons |
| Role written as `user` | held |
| The whole conversation pasted into the hand-off | send, with a note |
| The desk's own `contextId` sent along | send, with a note: it is not the case ID |

### On Agent Fabric
From the Agent Network documentation and the Agent Fabric release notes. I have not run any of it.

| Topic | Documented |
|---|---|
| The orchestrator | An agent broker. The overview calls it an intelligent router that orchestrates work across A2A-compliant agents. A broker can call other brokers |
| A2A version | Agent networks support A2A 1.0. The wire contract page lists the header `A2A-Version: 1.0`, the method `SendMessage` and the role `ROLE_USER`, with the error returned for each when wrong |
| Context and task ids | In a multi-broker network each broker makes its own `contextId` and `taskId` for the requests it receives, and maps its upstream task to the downstream one. The client never sees the downstream ids |
| Metadata | A broker does not forward `message.metadata` to downstream agents by itself. It has to be read in Agent Script and passed on explicitly |
| A question from a downstream agent | The downstream broker returns its `contextId` and `taskId` with the input-required status, and the upstream broker uses them to supply the input |
| Hand-off without a model | A handoff node in `.agent` files calls a downstream A2A agent with no LLM, and pauses and resumes when that agent needs input. Release note of 4 Dec 2026 |
| Loop limits | The IT investigation example sets maximum loop limits, 5 for orchestration and 3 for classification, and says they are there to prevent infinite loops. The page I read does not name the property |
| Tools per step | In that example each node uses only the actions assigned to it. The page calls this least privilege |
| Broker size | A best-practices rule on Exchange flags a broker with more than 10 agent links |

The metadata row matters for this recipe. If the broker does not pass metadata on by itself, a case ID in metadata reaches the next agent only if the broker's script copies it. Check that in your own network before you rely on it.

What I did not find: a depth or hop limit across brokers, or a check that refuses a call which has already passed through the same agent. They may exist. I did not find them on the pages I read.

### Gotchas
- A `contextId` is one agent's name for a conversation. It is not a case ID. A caller can send one, but whether the next agent keeps it is that agent's choice.
- A depth limit needs a number, and the right number depends on the plan. A path check does not.
- An orchestrator with tools of its own will use them when a specialist says no.
- "Retry" at the orchestrator and "retry" inside a specialist multiply. Give the case one budget.
- Stopping at a failed step is not the same as undoing the steps before it. That is the next recipe.

### Not covered
- Undoing completed steps when a later one fails. See Error Recovery.
- Running specialists in parallel.
- Choosing an agent by skill with a model. The plan here is fixed.
- Mule XML for A2A Connector 2.x, and an `agent-network.yaml`.

### Related
- [A2A in plain words](../../a2a-protocol/) - card, task, message, artifact
- [Agent cards and a registry](../agent-card-registry/) - where the agents in a plan come from
- [Error Recovery](../error-recovery/) - when a task fails halfway

### References
- A2A specification: https://a2a-protocol.org/latest/specification/
- Using A2A Protocol in Agent Networks: https://docs.mulesoft.com/agent-network/latest/af-a2a-agent-network
- Agent Network overview: https://docs.mulesoft.com/agent-network/latest/agent-network-overview
- IT investigation broker example: https://docs.mulesoft.com/agent-network/latest/af-example-it-investigation-broker
- Agent Fabric release notes: https://docs.mulesoft.com/release-notes/agent-fabric/agent-fabric-release-notes
- Agent Network best practices, limit broker links: https://anypoint.mulesoft.com/exchange/68ef9520-24e9-4cf2-b2f5-620025690913/agent-network-best-practices/minor/1.0/pages/limit-broker-links
