<!-- type: guide -->
<!-- added: 2026-04 -->
<!-- updated: 2026-12 -->
<!-- mulesoft-version: 4.9.6+ -->
<!-- status: ga -->
<!-- version: 2.0 -->

# MCP Client

> Call a tool on another MCP server from a Mule flow, and decide what to do with whatever comes back.

**What is run and what is not.** `check-tool.dwl` was run on five tool lists and `call-outcome.dwl` on twelve outcomes, with MuleSoft's `dataweave-native` 2.12.2 (22 Dec 2026). `order-status-client.xml` is a sketch: it is well-formed XML and has **not** been run on a Mule runtime, and no MCP server was called. The order and the ids are made up.

## What this is, and what it is not

The MCP Connector's client side lets a Mule app call tools that another MCP server exposes. A flow that calls a tool by a fixed name is a client. It is not an agent: nothing in it chooses which tool to call. That difference decides how to use the two main operations, below.

## Versions (checked 22 Dec 2026)

MCP Connector **1.7.4**, Mule 4.9.6 or later, Java 17. The connector's release notes name MCP protocol `2025-06-18`. See [MCP Server Basics](../mcp-server-basics/) for what that means against the current specification.

## Configuration

```xml
<mcp:client-config name="Orders_MCP_Client" clientName="orders-flow" clientVersion="1.0.0">
    <mcp:streamable-http-client-connection serverUrl="${orders.mcp.url}" mcpEndpointPath="/mcp"
                                           requestTimeout="10" requestTimeoutUnit="SECONDS">
        <mcp:default-request-headers>
            <mcp:default-request-header key="Authorization" value="Bearer ${secure::orders.mcp.token}" />
        </mcp:default-request-headers>
    </mcp:streamable-http-client-connection>
</mcp:client-config>
```

- The **request timeout** is on the connection. The reference gives its default as 30 seconds. Set it to what the caller of your flow can wait for.
- The reference also lists an **Authentication** parameter on the client connection, and the release notes for 1.6.0 say the client refreshes an OAuth bearer token when a request gets a 401. I have not used either.
- The SSE client connection is marked deprecated. Use Streamable HTTP.

## Client operations

Call Tool, List Tools, List Resources, Read Resource, List Prompts, Get Prompt, Ping. (List Prompts and Get Prompt came with connector 1.5.0.)

## List tools: a contract check

For a model, the tool list is a menu. A flow already knows which tool it wants, so the list is useful for one thing: checking that the tool is still there and still takes what the flow sends. `list-tools` returns the array of tools itself.

`check-tool.dwl` takes that array and what the flow expects:

```text
the tool is there, same arguments                 ok true
the tool was renamed                              ok false  no tool named get-order-status. Did you mean get_order_status?
a new required argument was added                 ok false  the tool requires 'region', which this flow does not send
the flow sends an argument the tool does not take ok false  this flow sends 'customer', which the tool does not accept
the server lists no tools                         ok false  no tool named get-order-status
```

Run it at start-up and on a schedule, and fail loudly. Don't list tools before every call.

## Call tool: two ways to fail

```xml
<mcp:call-tool config-ref="Orders_MCP_Client" toolName="get-order-status" extractStructuredContent="false">
    <mcp:arguments><![CDATA[#[{ orderId: vars.orderId }]]]></mcp:arguments>
</mcp:call-tool>
```

`extractStructuredContent` defaults to true since 1.5.0: the payload is then the tool's structured content, or the parsed JSON of a single text result, and the full response is in `attributes.rawMcpResponse`. With `false`, the payload is the full response and the text is at `payload.contents[0].text`, as in the connector's own example.

A call can fail in two ways:

1. **The call fails.** The connector raises a Mule error. The reference lists these for Call Tool: `MCP:CONNECTIVITY`, `MCP:REQUEST_TIMEOUT`, `MCP:UNAUTHORIZED`, `MCP:SERVER_ERROR`, `MCP:INTERNAL_ERROR`, `MCP:INVALID_PARAMS`, `MCP:INVALID_REQUEST`, `MCP:METHOD_NOT_FOUND`, `MCP:SCHEMA_VALIDATION_FAILED`, `MCP:PARSE_ERROR`, `MCP:JSON_RPC_ERROR`, `MCP:RETRY_EXHAUSTED`.
2. **The call works and the tool says no.** The MCP specification reports this inside the result, with `isError: true` and text. The connector's reference does not say whether that raises a Mule error or comes back as a result, and it does not list an `isError` field on the response. **Check this on your runtime before relying on it.** The samples here assume it comes back as a result with `isError`, as in the specification.

`call-outcome.dwl` takes either and returns one of three next steps:

```text
the tool answered                use     {"orderId": "ORD-7741", "status": "in transit", ...}
tool said: no such order         stop    No order ORD-0000 was found. Check the order id with the customer. Do not retry with the same id.
tool said: retry after 30        retry   after 30 s  The order system is not available. Retry after 30 seconds.
tool said: retry once            retry   The order system is not available. Retry once after a short wait.
tool said: try again in a bit    stop    The order system is busy. Please try again in half a minute.
empty result                     stop    the tool returned no content
connection refused               retry   MCP:CONNECTIVITY: the call did not reach the tool or the server failed
timeout, tool only reads         retry   MCP:REQUEST_TIMEOUT: no answer, and the tool only reads
timeout, tool changes something  stop    MCP:REQUEST_TIMEOUT: no answer, and the tool changes something. It may have run
401 from the server              stop    MCP:UNAUTHORIZED: fix the credentials
arguments refused                stop    MCP:INVALID_PARAMS: fix the call. Sending it again gives the same answer
no such tool                     stop    MCP:METHOD_NOT_FOUND: fix the call. Sending it again gives the same answer
```

Two things to notice:

- **A timeout is only safe to repeat on a tool that reads.** For a tool that changes something, the call may have run. See [idempotency-key](../../error-handling/retry/idempotency-key/).
- **A flow cannot read a sentence.** The fifth line is a tool error that says "try again in half a minute". The script looks for "Retry after N seconds" and "Retry once", finds neither, and stops. Tool errors are written for a model. If a program will call your tool too, return the decision as structured content as well, not only as text.

`retry` here is a decision, not a loop. The retry itself belongs to the backoff and circuit-breaker recipes under [error-handling](../../error-handling/).

## What was wrong in version 1.0 of this recipe

Found by reading, on 22 Dec 2026, against the connector's reference, examples and release notes:

- **The discovery example read `payload.tools`.** The reference gives the output of List Tools as an array of tools. On an array, `payload.tools map ...` is `null` in DataWeave (run with `dataweave-native` 2.12.2).
- **No error handling at all,** and no mention of the two ways a call can fail.
- **"Your Mule flow becomes an AI agent."** It becomes a client.
- **The connector version was 1.3.** It is 1.7.4, and Call Tool changed in 1.5.0 (`extractStructuredContent`).
- **The operations table left out List Prompts and Get Prompt.**
- **"Connection timeouts default may be too low."** The default request timeout is 30 seconds, set on the connection.

## Gotchas

- The arguments default to `#[payload]`. Set them explicitly.
- Tool names have to match what List Tools returns. `get-order-status` and `get_order_status` are two different tools.
- A tool list can change while your app is running.

## Next steps

- [MCP Server Basics](../mcp-server-basics/): expose your own tool
- [MCP IDE Setup](../mcp-ide-setup/)

## References

- [MCP Connector reference](https://docs.mulesoft.com/mcp-connector/latest/mcp-connector-reference)
- [MCP Connector examples](https://docs.mulesoft.com/mcp-connector/latest/mcp-connector-examples)
- [MCP Connector release notes](https://docs.mulesoft.com/release-notes/connector/mcp-connector-release-notes-mule-4)
- [MCP tools, 2025-06-18](https://modelcontextprotocol.io/specification/2025-06-18/server/tools)
