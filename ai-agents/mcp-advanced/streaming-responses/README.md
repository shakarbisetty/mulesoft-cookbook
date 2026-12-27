<!-- type: recipe -->
<!-- added: 2026-04 -->
<!-- updated: 2026-12 -->
<!-- mulesoft-version: 4.x -->
<!-- status: ga -->
<!-- version: 2.0 -->

## Slow MCP tools: progress, timeouts, and when not to stream
> What a tool that takes a minute should do so the caller does not have to guess whether it is alive: progress on the response stream where the server can send it, and a start tool plus a status tool where it cannot.

Checked against the MCP specification revision 2026-07-28 and the MuleSoft MCP Connector 1.7 documentation on 26 Dec 2026.

### What changed in v2.0
- v1.0 streamed "partial results" with an `isPartial` field and a `progress` object inside the result. Neither is in the protocol. A request gets one result. Progress is a separate notification.
- v1.0 built its own SSE endpoint on an HTTP listener at `/mcp/tools/...`. An MCP server has one endpoint, and the connector owns the transport.
- v1.0 said nothing about timeouts. Most of v2.0 is about them.
- New: a check for a recorded response stream, a stand-in slow tool to try timeouts against, and a two-tool sketch for Mule.

### When to Use
- A tool whose work takes longer than the caller is willing to wait in silence
- A tool whose result is too large to be useful in one answer
- Anyone asking "should this tool stream?"

### What the specification says
In my words. Read the specification for the exact text.

| Topic | Revision 2026-07-28 |
|---|---|
| The answer to a call | Either one JSON object, or an SSE stream that belongs to that one request |
| On that stream | Notifications about this request, for example `notifications/progress`, then the response, which ends it |
| Asking for progress | The caller puts a `progressToken` in the request's `_meta`. The server may still send none |
| A progress notification | `progressToken`, `progress`, optional `total`, optional `message`. `progress` must go up every time |
| A broken stream | The request is lost. Streams are not resumable. The caller sends it again as a new request |
| Cancelling | The caller closes the stream. The server should stop and send nothing more |
| The result | Carries `resultType: "complete"`. There is no partial result |
| Sessions | Gone. State across calls is a handle the server gives out and the caller passes back as an ordinary argument |

There is also a tasks extension for long-running work. It is not part of the core revision and is not covered here.

### What the connector documentation says
MCP Connector 1.7 reference, as read on 26 Dec 2026. I have not run any of it.

| Setting | Documented default |
|---|---|
| Streamable HTTP server, Request Timeout | 10 seconds |
| Streamable HTTP client, Request Timeout | 30 seconds, and the Call Tool operation can fail with `MCP:REQUEST_TIMEOUT` |
| Streamable HTTP server, Response Content Type | SSE (the other choice is JSON) |
| Tool Listener | The response is generated when the flow finishes, successfully or with an error |

I found no operation in the reference that sends a progress notification from inside a tool flow. If that is right, a Mule tool cannot report progress while it works, and a slow Mule tool has to be designed so that no single call is slow.

### Choosing

| The tool | Do this |
|---|---|
| Answers well inside the caller's timeout | Nothing. One answer |
| Returns a lot of rows | Do not stream them. Take `limit` and `cursor` arguments and return a page and the next cursor |
| Takes longer than the timeout, and the server can send progress | Progress notifications, and a caller that resets its timer on them |
| Takes longer than the timeout, and the server cannot send progress | Two tools: one starts the work and returns a job id, one reads the job |
| Takes minutes, or must survive a disconnect | Two tools, whatever the server can do |

### Files

| File | What it is | Run? |
|---|---|---|
| `progress-check.dwl` | Reads the messages sent on one response stream and lists what breaks the rules above | Yes, DataWeave CLI 2.12.2 |
| `one-stream.json` | One recorded stream, ready to run | Input for the script |
| `sample-streams.json` | 13 streams: 4 clean, 9 with something wrong, including what v1.0 of this recipe sent | Input for the script |
| `stand-in/slow_tool_server.py` | A slow tool on `127.0.0.1:8765`, standard library only. Not an MCP SDK, not Mule | Yes, Python 3.13 |
| `stand-in/try_timeouts.py` | Calls the stand-in eight ways and prints what each side saw | Yes |
| `job-tools.xml` | `start-export` and `get-export-status` as two Mule tools over an object store | **Not run.** Well-formed XML only |

### Run the check

From this folder:

```bash
dw run -i payload=one-stream.json -f progress-check.dwl
```

Results on 26 Dec 2026 over the 13 streams: 4 ok, 9 held.

| Stream | Result |
|---|---|
| five progress events, then the result | ok |
| no progress asked, none sent, one result | ok |
| progress asked, server sends none | ok |
| total unknown, progress still goes up | ok |
| v1.0 of this recipe: partial results with `isPartial` | held: three responses on one stream, `isPartial`, no `resultType` |
| progress sent without being asked | held |
| progress repeats a value | held |
| progress goes backwards | held |
| another request's token | held |
| progress after the result | held |
| the stream breaks before the result | held |
| the server asks the client something on the stream | held |
| a result without `resultType` | held |

### Run the stand-in

Two terminals, both in the `stand-in` folder:

```bash
python3 slow_tool_server.py
```

```bash
python3 try_timeouts.py
```

The tool needs 5 seconds. The caller gives up after 2 seconds of silence. On 26 Dec 2026:

| Call | What the caller saw | What the server did |
|---|---|---|
| One JSON answer at the end | Timed out at 2 s | All the work, then found nobody there |
| Stream, caller asked for progress | 5 progress events, result at 5 s | All the work, answered |
| Stream, caller did not ask | Timed out at 2 s | All the work, and wrote an answer nobody read |
| Stream, keep-alive comments only | Result at 5 s, told nothing on the way | All the work, answered |
| Stream with progress, caller has a 2 s total deadline | Gave up at 2 s after 2 events | 4 of 5 units, then stopped |
| Stream with progress, caller closes after the first event | Closed at 1 s | 3 of 5 units, then stopped |
| Start tool, then status tool | Result after 5 status calls, no call over a few milliseconds | Every call answered at once |
| Start tool, caller away 6 s, one status call | The result | The job id outlived the connection |

What I take from it:
- Progress only helps a caller whose timeout is "this long without hearing anything". A caller with a fixed total deadline gives up anyway.
- A keep-alive keeps the connection open. It tells the agent nothing.
- The stand-in only noticed a closed stream when it tried to write. A tool that writes nothing until the end does all the work for nobody.
- With two tools there is nothing to time out, and the result is still there after a disconnect.

### The two-tool shape
- `start-export` returns `{ jobId, status: "running", pollAfterSeconds }` at once.
- `get-export-status` takes the `jobId` and returns status, steps done, and the result when finished.
- Say in both descriptions what the other tool is for and how long to wait. The model reads descriptions, not flows.
- Starting twice starts two jobs unless the start tool takes an idempotency key.
- Keep job state somewhere every replica can read, with a lifetime.
- The job id is a handle that grants access. Check that the caller asking for a job is the caller that started it.

### Gotchas
- Do not put progress inside the result. One request, one result.
- Do not invent a streaming endpoint beside the MCP endpoint. Clients will not find it.
- A long tool behind a proxy needs the proxy's idle timeout too. The slowest setting on the path wins.
- If the stream breaks, the caller will send the request again. A tool that is not safe to repeat should not be a single long call.
- `pollAfterSeconds` is advice to the model. It may ask sooner.

### Not covered
- The tasks extension.
- Elicitation and other multi-round-trip results.
- Rate limits on the status tool.
- Proving any of this on a Mule runtime.

### Related
- [MCP Server Basics](../../mcp-server-basics/) - the server these tools live in
- [MCP Client](../../mcp-client/) - the calling side, where the client timeout is set
- [OAuth for MCP servers](../oauth-security/) - who is allowed to ask for a job
- [MCP Load Balanced Server](../load-balanced-server/) - why job state cannot live in one replica

### References
- MCP specification, Streamable HTTP, revision 2026-07-28: https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http
- MCP specification, Progress: https://modelcontextprotocol.io/specification/2026-07-28/basic/patterns/progress
- MCP specification, Key Changes: https://modelcontextprotocol.io/specification/2026-07-28/changelog
- MCP Connector 1.7 Reference: https://docs.mulesoft.com/mcp-connector/latest/mcp-connector-reference
