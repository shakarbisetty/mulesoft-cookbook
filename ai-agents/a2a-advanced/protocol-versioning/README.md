<!-- type: recipe -->
<!-- added: 2026-04 -->
<!-- updated: 2027-01 -->
<!-- mulesoft-version: 4.x -->
<!-- status: ga -->
<!-- version: 2.0 -->

## Versioning agents the way you version APIs
> Three versions on one agent, two versions side by side, a deprecation with a date, and a check before switching.

Checked on 1 Jan 2027 against the A2A 1.0 specification (section 3.6 and the Agent Card table in 4.4.1, which I read; the rest from search excerpts), the A2A Connector and Anypoint Exchange release notes (search excerpts only).

### What changed in v2.0
- v1.0 read the protocol version from the `jsonrpc` field. That field is the JSON-RPC version and is always `"2.0"`. It says nothing about A2A. In A2A 1.0 the protocol version travels in the `A2A-Version` header.
- v1.0 routed `tasks/send`, `tasks/get` and `tasks/cancel`. Those are A2A 0.3 method names. In 1.0 they are `SendMessage`, `GetTask` and `CancelTask`.
- v1.0 showed a card with `"version": "2.0"` as if it were the protocol version. In a 1.0 card, `version` is the agent's own version. The protocol version sits on each entry of `supportedInterfaces`.
- The Mule XML is out. I have not run A2A Connector 2.x, so this recipe has no Mule XML. v1.0 is in the git history.
- New: a stand-in that runs 12 scenes, and a script that compares two agent cards and says whether the new version number admits the change.

### When to Use
- An agent that other agents call is about to change
- You call someone else's agent and want to know when it changes
- A fleet moving from A2A 0.3 to 1.0

### Three versions, not one

| Version | Where it lives | Who changes it | What a caller does with it |
|---|---|---|---|
| Protocol | `A2A-Version` header on every request, and `protocolVersion` on each interface in the card | The A2A project | Picks an interface it can speak |
| Agent | `version` in the card | The agent's owner | Pins a major version, watches for a new one |
| Behaviour | Nowhere. It is what the skill returns | Anyone who deploys the agent, its prompt or its model | Nothing, unless it tests |

The third row is the reason for this recipe. An agent can return something different tomorrow with the same card, the same version and no error.

### What A2A 1.0 gives you
From section 3.6, which I read:
- A version is `Major.Minor`. Patch numbers are not part of negotiation.
- A client must send `A2A-Version` with each request. A server must read an empty value as 0.3.
- A server must answer with the semantics of the version asked for, or return `VersionNotSupportedError`.
- A server may expose several interfaces with different versions, at the same URL or different ones.
- A client that needs a specific version should ask for it and not fall back to an older one on its own.

From the Agent Card table in 4.4.1, which I read:
- `version` is required and is the version of the agent. The example is `"1.0.0"`.
- `supportedInterfaces` is an ordered list. The first entry is preferred.

From search excerpts only:
- The A2A agent-discovery guidance says card endpoints should send `Cache-Control` and an `ETag`, so a client can ask again cheaply.
- A2A Connector 2.0.1 lists A2A protocol 1.0.0.
- Anypoint Exchange can publish an A2A 1.0 card, and one asset version can carry both a 0.3 card and a 1.0 card.

What it does not give you: a rule for when the agent's `version` must change, a version on a skill (I did not find one; I did not open that section today), a deprecation field, or anything that tells a caller the behaviour changed.

### The rules in this recipe

| Rule | Why |
|---|---|
| Send `A2A-Version` on every request | With no header the agent must assume 0.3 |
| On `VersionNotSupportedError`, stop and report. No silent fallback | An older protocol can drop features without an error |
| Serve an old protocol version as its own interface in the same card | One card, and each caller picks what it speaks |
| Treat the card's `version` as semver: removed skill or dropped protocol is major, added skill or reworded skill description is minor, other text is patch | A caller that pins a major version needs the number to mean something |
| A reworded skill description is at least a minor change | Calling agents choose a skill by its description |
| Serve the card with an `ETag`. Callers keep it and ask again with `If-None-Match` | A changed card is noticed on the next poll |
| A new major version gets its own URL and its own card, and runs beside the old one | Callers move when they are ready |
| Deprecate with a date, on every answer, with a pointer to the successor | A date in a changelog is not read by an agent |
| Know who still calls the old version | You cannot switch off what you cannot count |
| Callers keep pinned examples and run them on a schedule and before any switch | It is the only thing that notices a behaviour change |
| After the date, the old URL answers with where to go | A timeout tells the caller nothing |

The semver mapping, the pinned examples and the answer after the date are this recipe's conventions. `Deprecation` (RFC 9745), `Sunset` (RFC 8594) and the `successor-version` link relation (RFC 5829) are HTTP standards, not A2A. I wrote those three from what I know of the RFCs and did not re-read them today.

### Files

| File | What it is | Run? |
|---|---|---|
| `stand-in/versioning_demo.py` | One scripted quote agent on localhost with two agent versions, and a consumer with five pinned examples. Standard library only. Not Agent Fabric, not an agent broker, not an A2A SDK. No model is called | Yes, Python 3.13 |
| `card-change-check.dwl` | Compares pairs of agent cards. Says how big the change is and whether the new `version` admits it | Yes, DataWeave 2.12.2 |
| `sample-changes.json` | 12 card changes, made up | Input |
| `one-change.json` | One of them | Input |

### What the stand-in shows

```
python3 stand-in/versioning_demo.py
```

| # | Scene | Result |
|---|---|---|
| 1 | No `A2A-Version` header, 1.0 interface | `VersionNotSupportedError` |
| 2 | Header `1.0` | ok |
| 3 | Header `1.1` | `VersionNotSupportedError`, the caller stops |
| 4 | One card, a 1.0 and a 0.3 interface | a 0.3 caller is served on the 0.3 interface and refused on the other |
| 5 | Card fetched again with its ETag | 304 |
| 6 | The total starts to include tax, the card is untouched | card 304, same version; pinned examples 5 of 5 before, 2 of 5 after |
| 7 | 1.4.0 and 2.0.0 side by side | two URLs, two cards, calls counted per caller |
| 8 | 1.x deprecated | `Deprecation`, `Sunset` and a successor link on every answer; the answer itself unchanged |
| 9 | Who still calls 1.x | two callers, by name |
| 10 | Pinned examples against 2.0.0, unchanged | 2 of 5 pass |
| 11 | One line changed in the consumer | 5 of 5, then it switches |
| 12 | The day after the date | HTTP 410 with the successor's card URL |

Scene 6 is the one to run first. The agent answered every call with no error, the field name and type were the same, and the number was 20% higher.

### What the card check shows

```
dw run -i payload=sample-changes.json -f card-change-check.dwl
```

12 changes: 8 ok, 3 under-declared, 1 changed without a new version.

```json
{
  "name": "skill removed, minor",
  "versions": "1.4.0 -> 1.5.0",
  "needs": "major",
  "declared": "minor",
  "verdict": "under-declared",
  "why": ["skill removed: stock"]
}
```

The check reads cards only. It cannot see scene 6. Nothing that reads cards can.

### Gotchas
- `jsonrpc: "2.0"` is not the A2A version. Do not route on it.
- A missing header is 0.3, not "latest".
- Patch numbers do not belong in `A2A-Version`.
- The card's `version` and the interface's `protocolVersion` move independently. Agent 2.0.0 can speak A2A 0.3.
- Changing the model or the prompt behind an agent changes its behaviour. Decide in advance whether that raises the version.
- Pinned examples for an agent backed by a model need tolerances. The stand-in is scripted, so it compares exact values. That part does not carry over as is.
- The caller names in scene 9 come from a header the caller sends. In a real network that is the authenticated caller.

### Related
- [Agent cards and a registry you can govern](../agent-card-registry/)
- [Orchestrating several agents without losing control](../multi-agent-orchestration/)
- [When an agent task fails halfway](../error-recovery/)
