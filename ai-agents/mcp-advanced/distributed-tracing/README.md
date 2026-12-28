<!-- type: recipe -->
<!-- added: 2026-04 -->
<!-- updated: 2026-12 -->
<!-- mulesoft-version: 4.x -->
<!-- status: ga -->
<!-- version: 2.0 -->

## One trace ID from agent to backend
> Carry one trace id and one business case id through every tool call, so a failed agent run can be followed across the tool, the API and the backend with one search.

Checked against the MCP specification revision 2026-07-28, W3C Trace Context and the MuleSoft documentation on 27 Dec 2026.

### What changed in v2.0
- v1.0 read the trace context from the HTTP header only. In MCP it travels in the request's `_meta`, under the reserved keys `traceparent`, `tracestate` and `baggage`.
- v1.0 fell back to the Mule correlation id and sent that as `traceparent`. A correlation id is not a valid traceparent, so the next system ignores it and starts its own trace.
- v1.0 forwarded the incoming `traceparent` unchanged. Every system downstream then reports the agent as its parent, and the tree cannot be rebuilt.
- v1.0 logged a duration from `vars.startTime`, which was never set.
- New: a business case id next to the trace id, a script that checks incoming trace context, and a stand-in to try the whole chain.

### When to Use
- An agent run fails and the first question is "which call?"
- Support asks what happened to one invoice, order or ticket
- You run more than one layer behind a tool and each has its own logs

### What the specifications say
In my words. Read them for the exact text.

| Source | Point |
|---|---|
| MCP, `_meta` | `traceparent`, `tracestate` and `baggage` are reserved keys for trace context. When present they follow the W3C formats. Sending them is optional |
| W3C Trace Context | `traceparent` is `version-traceid-parentid-flags`: 2, 32, 16 and 2 lower-case hex characters. An all-zero trace id or parent id is invalid |
| W3C Trace Context | A participant keeps the trace id, puts its own span id in the parent position for the next hop, and ignores a `traceparent` it cannot parse |
| W3C Baggage | Key-value pairs that travel with the trace. This recipe uses one, `case.id` |

### What the MuleSoft documentation says
Read on 27 Dec 2026. I have not run any of it.

| Topic | Documented |
|---|---|
| Runtime | Mule exports OpenTelemetry traces and logs from 4.11.0, through Direct Telemetry Stream (Advanced and Titanium tiers) |
| HTTP Listener | Incoming W3C Trace Context headers become the remote parent of the flow span |
| HTTP Request | The current span is propagated to the server automatically (HTTP Connector 1.8 or later) |
| Logs | With `mule.put.trace.id.and.span.id.in.mdc` set to `true`, `trace_id` and `span_id` are in the logging context |
| Sampling | `parentbased_traceidratio` at 0.1 by default, so one trace in ten unless the caller already decided |
| MCP Connector | The upgrade notes say it supports distributed tracing since 1.2. I found nothing on whether a tool flow can read `_meta.traceparent` |
| Tracing module | Adds variables to the logging context for an event |

So on Mule there are two parts. The trace id is the runtime's job once tracing is on: do not set `traceparent` by hand in that case. The case id is yours: nothing puts an invoice number into a log line unless the flow does.

### Files

| File | What it is | Run? |
|---|---|---|
| `trace-context.dwl` | Reads `_meta` and the headers, checks the `traceparent`, picks the case id, and returns the headers for the next hop and the fields to log | Yes, DataWeave CLI 2.12.2 |
| `one-call.json` | One call, ready to run: `_meta` and the header disagree | Input for the script |
| `sample-calls.json` | 14 calls, including what v1.0 of this recipe sent | Input for the script |
| `stand-in/trace_demo.py` | An agent, a tool server, an API and a backend on localhost, run four ways. Standard library only. Not an MCP SDK, not Mule, not OpenTelemetry | Yes, Python 3.13 |
| `traced-tool.xml` | A tool flow with the script, the logging variables and the outgoing headers | **Not run.** Well-formed XML only |

### Run the check

From this folder:

```bash
dw run -i payload=one-call.json -f trace-context.dwl
```

Results on 27 Dec 2026 over the 14 calls: 8 joined the caller's trace, 6 started a new one.

| Call | Trace taken from | Note |
|---|---|---|
| trace context in `_meta` | `_meta` | |
| trace context in the HTTP header only | header | |
| both, and they agree | `_meta` | |
| both, and they disagree | `_meta` | reported as a finding |
| nothing sent | new trace | |
| v1.0 of this recipe: a correlation id in the header | new trace | not a valid traceparent |
| upper-case hex | new trace | |
| all-zero trace id | new trace | |
| a version this script does not handle | new trace | only version 00 is read |
| not sampled | `_meta` | the flag is passed on as it came |
| case id arrives in baggage | `_meta` | baggage wins over the argument |
| no baggage | `_meta` | case id taken from the tool argument and added to baggage |
| tracestate with an invalid traceparent | new trace | tracestate dropped with it |
| no case id anywhere | `_meta` | reported: the call can only be found by trace id |

Preferring `_meta` over the header when they disagree is my rule. The specifications I read do not say which wins.

### Run the stand-in

From the `stand-in` folder:

```bash
python3 trace_demo.py
```

Twenty agent runs at once, one invoice fails at the backend, and the API retries it once. The failing run has five spans. On 27 Dec 2026:

| Mode | Found by the trace id | Parent links that hold | Found by the invoice number |
|---|---|---|---|
| Nothing passed on | 1 of 5 | 0 of 4 | 3 of 5 |
| v1.0, agent uses `_meta` | 1 of 5 | 2 of 4 | 3 of 5 |
| v1.0, agent also sends the header | 5 of 5 | 2 of 4 | 3 of 5 |
| v2.0 | 5 of 5 | 4 of 4 | 5 of 5 |

- The third row is the trap. One search finds every span, so it looks finished. But the tool forwarded the agent's `traceparent` unchanged, so the API names the agent as its parent and the tool span hangs loose.
- The invoice number finds three spans in the first three rows because it happens to be in the tool arguments and the API path. The backend only sees a vendor id. Baggage is what carries the case to it.

### Log fields
Log the same four names at every layer: `trace_id`, `span_id`, `parent_span_id`, `case_id`. The names matter more than the format. One layer that calls it `traceId` is one layer the search misses.

### Gotchas
- A correlation id is not a trace id. Do not put one in `traceparent`.
- Do not forward `traceparent` unchanged. Put your own span id in it, or let the runtime do it.
- If the runtime propagates the trace, do not also set the header by hand.
- With the default sampling, nine traces in ten are not exported. The log lines still carry the ids. A failed run you need may only exist in logs.
- Baggage is sent to every system downstream, including ones outside your company. A case id is fine. A customer name is not.
- If the agent sends no trace context, the trace starts at the tool. The agent's own log cannot be joined to it unless the agent gets the id back.

### Not covered
- Exporting spans to a collector, and anything about a tracing backend.
- Sampling decisions beyond passing the flag on.
- Async hops: queues, batch jobs, the two-tool pattern from the streaming recipe.
- Proving any of this on a Mule runtime.

### Related
- [MCP Server Basics](../../mcp-server-basics/) - the tool these ids pass through
- [MCP Client](../../mcp-client/) - the calling side, where the first trace id is made
- [Slow MCP tools](../streaming-responses/) - a job id is a third id to log
- [OTel Telemetry Export](../../../api-management/analytics/otel-telemetry-export/) - OTLP export

### References
- MCP specification, Overview, `_meta` (2026-07-28): https://modelcontextprotocol.io/specification/2026-07-28/basic
- W3C Trace Context: https://www.w3.org/TR/trace-context/
- W3C Baggage: https://www.w3.org/TR/baggage/
- OpenTelemetry Support in Mule Runtime: https://docs.mulesoft.com/mule-runtime/latest/otel-support
- Upgrading MCP Connector to Version 1.7: https://docs.mulesoft.com/mcp-connector/latest/mcp-connector-upgrade-migrate
