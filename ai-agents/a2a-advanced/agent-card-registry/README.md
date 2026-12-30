<!-- type: recipe -->
<!-- added: 2026-04 -->
<!-- updated: 2026-12 -->
<!-- mulesoft-version: 4.x -->
<!-- status: ga -->
<!-- version: 2.0 -->

## Agent cards and a registry you can govern
> What goes in an A2A agent card, and the rules a registry needs so that every agent has an owner, a review and a version.

Checked against the A2A 1.0 specification (`a2a.proto`, the agent discovery topic and "What's New in v1.0") and the MuleSoft Agent Fabric glossary and release notes on 29 Dec 2026.

### What changed in v2.0
- v1.0 showed an A2A 0.3 card: a `url`, an `authentication` block, skills with no `id` or `tags`. In A2A 1.0 the card has `supportedInterfaces` and `securitySchemes`, and a skill needs an `id`, a `name`, a `description` and `tags`.
- v1.0 served the card at `/.well-known/agent.json`. The path is `/.well-known/agent-card.json`.
- v1.0 called one flow that serves one card a registry. That is publishing a card. A registry is the place that holds many cards and decides which ones may be found.
- New: a registry stand-in with the rules, and a script that checks one registry entry.

### When to Use
- More than a handful of agents, built by more than one team
- An orchestrator that should pick an agent by skill
- Anyone asking "which agents do we have, and who owns them?"

### What goes in a card (A2A 1.0)

| Field | Required | What a registry uses it for |
|---|---|---|
| `name`, `description` | yes | What a person reads in the catalogue |
| `version` | yes | Telling a small change from a breaking one |
| `supportedInterfaces[]` (`url`, `protocolBinding`, `protocolVersion`) | yes | Where to call, and the identity of the running agent |
| `capabilities` | yes | Streaming, push notifications, extended card |
| `defaultInputModes`, `defaultOutputModes` | yes | Which callers can use it |
| `skills[]` (`id`, `name`, `description`, `tags`) | yes | Search. `tags` and `description` are what an orchestrator matches on |
| `skills[].examples` | no | Helps a calling model choose |
| `provider` | no | The organisation behind the agent |
| `securitySchemes`, `securityRequirements` | no | How a caller authenticates. Never the secret itself |
| `signatures` | no | Lets a caller check who published the card |

A card says what an agent claims about itself. It has no field for an owning team, a reviewer, a review date or a status. Those live in the registry entry around the card.

### How agents are found
From the A2A agent discovery topic, in my words: a card can be found at the well-known URL on the agent's own domain, through a curated registry, or by direct configuration. The topic says the protocol does not define a registry API. So the rules below are a design, not a standard.

### The rules in this recipe

| Rule | Why |
|---|---|
| An entry needs an owning team and a contact | Someone has to answer for the agent |
| A new entry is pending until someone other than the submitter approves it | A second pair of eyes before an orchestrator can pick it |
| Search returns approved entries only | Pending, deprecated and retired agents are not offered |
| The same version cannot be registered twice with different content | A version number has to mean one thing |
| Removing a skill or an interface needs a new major version | Callers that depended on it get a signal |
| Only the owning team can register a new version | Nobody else changes what the agent claims |
| A review has a date and expires | An approval from last year says little about today |
| The registry compares what it holds with what the agent serves | Cards drift, and agents appear that nobody registered |

### Files

| File | What it is | Run? |
|---|---|---|
| `stand-in/registry_demo.py` | Three agents serving cards on localhost and a small registry with the rules above. Standard library only. Not Agent Fabric, not Exchange, not an A2A SDK | Yes, Python 3.13 |
| `entry-check.dwl` | Checks one registry entry: the card plus owner, review and status. Says whether it may be listed | Yes, DataWeave CLI 2.12.2 |
| `one-entry.json` | One entry, ready to run: approved, last reviewed 14 months ago | Input for the script |
| `sample-entries.json` | 12 entries | Input for the script |
| `agent-card.json` | A 1.0 card. Its `securitySchemes` is a placeholder and its shape was not checked | Example |

### Run the registry

From the `stand-in` folder:

```bash
python3 registry_demo.py
```

Results on 29 Dec 2026, 18 steps:

| # | What happens | The registry answers |
|---|---|---|
| 1 | A team registers its agent, card read from the agent's own URL | Accepted as pending |
| 2 | An orchestrator searches for the tag `booking` | 0 found |
| 3 | The submitter approves her own entry | Refused |
| 4 | A reviewer approves it | Listed |
| 5 | The same search | 1 found |
| 6 | A second agent, registered with no owner | Refused |
| 7 | With an owner, but a skill has no tags | Refused |
| 8 | Complete, then approved | Listed |
| 9 | Version 1.0.0 again with a changed description | Refused: change the version |
| 10 | Version 1.1.0, which adds a skill | Accepted as pending |
| 11 | Search for the new skill before approval | 0 found |
| 12 | Approved, and the search again | 1 found |
| 13 | Version 1.2.0, which drops a skill | Refused: needs 2.0.0 |
| 14 | The same card as 2.0.0, approved | Listed. 1.0.0 and 1.1.0 superseded |
| 15 | Another team registers a version of that agent | Refused: it has an owner |
| 16 | Search by free text | 1 found |
| 17 | Search for the tag `rates` | 0 found |
| 18 | Compare the registry with what three hosts serve | 1 matches, 1 has drifted, 1 is not in the registry |

Step 18 is the one to read twice. The registry lists version 2.0.0 of the booking agent. The agent still serves 1.0.0. And a third agent that answers on the network is in nobody's list, which is why step 17 found nothing.

### Check an entry

From this folder:

```bash
dw run -i payload=one-entry.json -f entry-check.dwl
```

Results on 29 Dec 2026 over the 12 entries in `sample-entries.json`: 1 listed, 11 held.

| Entry | Result |
|---|---|
| A complete, approved entry | listed |
| No owner | held |
| Still pending | held |
| Approved by the submitter | held |
| Approved with no reviewer recorded | held |
| Last reviewed 14 months ago | held: due every 180 days |
| A 90-day cycle, reviewed 4 months ago | held |
| Approved, no authentication declared | held |
| The card v1.0 of this recipe showed | held, 11 reasons |
| A skill with no tags | held |
| Version written as `v2` | held |
| Deprecated | held |

Holding an approved entry because its card declares no authentication is my rule. A2A leaves `securitySchemes` optional.

### On Agent Fabric
From the Agent Fabric glossary and release notes, and the Agent Network YAML reference for the card versions row. I have not run any of it.

| Topic | Documented |
|---|---|
| Registering an agent | Manually, by uploading an agent card or pointing at an A2A endpoint so the card is fetched. Or by a scanner |
| Scanners | A configured connection to a supported platform. It finds agents, APIs and MCP servers and registers them, on a schedule or on demand |
| Non-A2A agents | An A2A bridge in front of the agent publishes a card for it |
| Governance | A governance strategy is a named set of requirements for a group of services. Its status is active, disabled or draft. A service comes out conformant, nonconformant or pending |
| Card versions | The agent network file takes an A2A 1.x card or a 0.3 card for an agent |
| Extended card | Supported for agent networks since 31 Aug 2026 |
| Search | Global search covers private and public assets in the registry since 9 Nov 2026 |

What I did not find in the glossary: a field for the owning team, a review date on an entry, or search by skill. They may be elsewhere in the product. Check before you rely on them.

### Gotchas
- A registry that only stores what teams hand in will not know about the agent nobody handed in. Scan, or compare against the network.
- A registered version and a deployed version are two facts. Check both.
- Don't put a secret in a card. `securitySchemes` says how to authenticate.
- Skill descriptions and tags are read by a model choosing an agent. Write them for that reader.
- An approval with no date is permanent by accident.

### Not covered
- Signed cards and how a caller verifies them.
- The extended agent card for authenticated callers.
- Access control on the registry itself.
- Mule XML for serving a card with A2A Connector 2.x.

### Related
- [A2A in plain words](../../a2a-protocol/) - card, task, message, artifact
- [Multi-Agent Orchestration](../multi-agent-orchestration/) - using the agents a registry returns
- [Protocol Versioning](../protocol-versioning/) - offering 0.3 and 1.0 side by side

### References
- A2A agent discovery: https://a2a-protocol.org/latest/topics/agent-discovery/
- a2a.proto: https://github.com/a2aproject/A2A/blob/main/specification/a2a.proto
- What's New in A2A Protocol v1.0: https://a2a-protocol.org/latest/whats-new-v1/
- Agent Fabric glossary: https://docs.mulesoft.com/agent-fabric/glossary
- Agent Fabric release notes: https://docs.mulesoft.com/release-notes/agent-fabric/agent-fabric-release-notes
- Agent Network YAML reference: https://docs.mulesoft.com/agent-network/latest/af-agent-network-yaml-reference
