<!-- type: guide -->
<!-- added: 2026-04 -->
<!-- updated: 2026-12 -->
<!-- mulesoft-version: 4.9.6+ -->
<!-- status: ga -->
<!-- version: 2.0 -->

# MCP Server Basics

> Put one MCP tool in front of a Process API you already have.

**What is run and what is not.** `tool-result.dwl` was run on the eight sample responses with MuleSoft's `dataweave-native` 2.12.2 (21 Dec 2026). The parameters schema was checked against the six sample arguments with a JSON Schema draft-07 validator. `order-status-tool.xml` is a sketch: it is well-formed XML and has **not** been run on a Mule runtime, and no MCP client has been pointed at it. The order, the API and the ids are made up.

## What an MCP server exposes

The [Model Context Protocol](https://modelcontextprotocol.io/specification/2026-07-28) lists three things a server can offer:

| Feature | What it is | Who decides to use it |
|---|---|---|
| **Tools** | Functions the model can call | the model |
| **Resources** | Context and data to read | the application or the user |
| **Prompts** | Templated messages and workflows | the user |

This recipe covers one tool. The MCP Connector also has a Resource Listener and a Prompt Listener.

## Versions (checked 21 Dec 2026)

| | |
|---|---|
| MCP Connector | **1.7.4** (19 Nov 2026) |
| Mule runtime | 4.9.6 or later |
| Java | 17 |
| MCP protocol the connector's release notes name | `2025-06-18` |
| Current MCP specification | `2026-07-28` |

The last two rows differ. The 2026-07-28 revision removes the `initialize` handshake and protocol-level sessions. The connector's release notes still name 2025-06-18, and its server has a session idle timeout and an On New Session listener. I have not tested a 2026-07-28 client against it. Check the [release notes](https://docs.mulesoft.com/release-notes/connector/mcp-connector-release-notes-mule-4) before you rely on either behaviour.

```xml
<!-- pom.xml -->
<dependency>
    <groupId>com.mulesoft.connectors</groupId>
    <artifactId>mule-mcp-connector</artifactId>
    <version>1.7.4</version>
    <classifier>mule-plugin</classifier>
</dependency>
```

## A tool is one flow

`order-status-tool.xml` has the whole thing. The parts:

**1. The server.** One HTTP listener, one MCP server config on it, Streamable HTTP.

```xml
<mcp:server-config name="orders-mcp-server" serverName="Orders MCP Server" serverVersion="1.0.0">
    <mcp:streamable-http-server-connection listenerConfig="mcp-http-listener" mcpEndpointPath="/mcp" />
</mcp:server-config>
```

The SSE server and SSE client connections are both marked deprecated in the connector reference. Use Streamable HTTP.

**2. The tool.** A name, a description and a schema. The connector reference requires all three plus at least one response.

```xml
<mcp:tool-listener config-ref="orders-mcp-server" name="get-order-status">
    <mcp:description>Look up the current status and estimated delivery date of one order, by order id. Read-only. Use it when a customer asks where an order is. It does not change the order.</mcp:description>
    <mcp:parameters-schema><![CDATA[ ...order-status-schema.json... ]]></mcp:parameters-schema>
    <mcp:responses>
        <mcp:text-tool-response-content text="#[payload.text]" />
    </mcp:responses>
    <mcp:on-error-responses>
        <mcp:text-tool-response-content text="#[error.description]" />
    </mcp:on-error-responses>
</mcp:tool-listener>
```

**3. The arguments are the payload.** The reference says the flow receives "a Java map of the input arguments". Read them from `payload`, and keep what you need in a variable before the HTTP call replaces the payload.

```xml
<set-variable variableName="orderId" value="#[payload.orderId]" />
```

**4. Call the API you already have,** and let every status code through, so the next step can decide what the model is told.

**5. Shape the answer.** `tool-result.dwl`, below.

## The schema

`order-status-schema.json`. It is the contract the client validates against, so it should refuse what the API would refuse.

```text
a valid id               {"orderId": "ORD-7741"}                          accepted
no arguments             {}                                               refused   'orderId' is a required property
id without the prefix    {"orderId": "7741"}                              refused   '7741' does not match '^ORD-[0-9]{4,10}$'
id as a number           {"orderId": 7741}                                refused   7741 is not of type 'string'
an extra argument        {"orderId": "ORD-7741", "customer": "C-9"}       refused   Additional properties are not allowed
wrong argument name      {"order_id": "ORD-7741"}                         refused   'orderId' is a required property
```

(Checked with the Python `jsonschema` package 4.26.0, draft-07. A client may or may not validate before it calls. The flow should not assume it did.)

## The answer

A Process API answers for another program. A tool answers for a model. `tool-result.dwl` takes the API's status, headers and body and returns two fields: `isError` and `text`.

```bash
dw run -i payload=one-response.json -f tool-result.dwl
```

`sample-responses.json` holds eight responses. The script takes one at a time.

```text
the order exists                       isError false  {"orderId": "ORD-7741","status": "in transit","estimatedDelivery": "2026-12-23","lastUpdated": "2026-12-21T08:14:00Z","itemCount": 2}
no such order                          isError true   No order ORD-0000 was found. Check the order id with the customer. Do not retry with the same id.
order system down, with Retry-After    isError true   The order system is not available. Retry after 30 seconds.
order system down, no Retry-After      isError true   The order system is not available. Retry once after a short wait.
rate limited                           isError true   The order system is limiting requests. Retry after 12 seconds.
not allowed                            isError true   This tool is not allowed to read order ORD-9002. Do not retry.
200 with an error body                 isError true   The order system answered without an order for ORD-7741. Do not retry. Tell the customer the status could not be read.
server error                           isError true   The order system failed (status 500). Do not retry. Tell the customer the status could not be read.
```

Two things to notice:

- **The success answer is smaller than the API's.** The sample API response also carries a customer email, a warehouse bin and a margin. The tool promises four fields and an item count, and returns only those.
- **Every failure says what to do next.** The MCP specification has two kinds of error: protocol errors (unknown tool, invalid arguments) and tool execution errors, reported in the result with `isError: true`. The second kind is text the model reads, so it should be an instruction.

In the flow, a failure is raised as an error so that it leaves through `mcp:on-error-responses`. I expect the client to receive that as a tool execution error. I have not seen it on the wire.

## Test it from a client (not run)

The MCP Inspector is the quickest client:

```bash
npx @modelcontextprotocol/inspector
```

Choose Streamable HTTP, enter `http://localhost:<your http.port>/mcp`, list the tools, and call `get-order-status` with `{"orderId": "ORD-7741"}`. Then call it with an id that does not exist and read the text that comes back.

## What was wrong in version 1.0 of this recipe

Found by reading, on 21 Dec 2026, against the connector's reference and examples pages:

- **The weather tool never used its argument.** The schema took `city`, and the flow sent `vars.lat` and `vars.lon`, which nothing set.
- **The vendor example read its arguments from `attributes.queryParams`.** Tool arguments arrive in `payload`. After the HTTP call the attributes are the HTTP response's, so the page number and size always fell back to their defaults.
- **The vendor example's paging returned `null`.** `payload[0 to 49]` on a list of three items is `null` in DataWeave, not three items. Run with `dataweave-native` 2.12.2: page 1 of size 50 over 3 items gives `null`; `(payload drop 0) take 50` gives the 3 items.
- **The connector version was 1.3.0.** It is 1.7.4.
- **The authentication list was on the wrong side.** Basic, OAuth, Digest and NTLM are the authentication types of the connector's *client* connections. The server connections list no authentication parameter. For the server side, see [OAuth security](../mcp-advanced/oauth-security/), which I have not re-checked.
- **The SSE server was described as "legacy".** The reference marks it deprecated.
- **"Real-world example" was not one.** It was adapted from the connector's documentation. It is removed.

## Gotchas

- The parameters schema is required, even for a tool with no arguments.
- The description is what the model chooses by. Say what the tool does, when to use it, and whether it changes anything.
- The session idle timeout of the Streamable HTTP server defaults to 5 minutes.
- Do not hand the model the whole API response.

## Next steps

- [MCP Client](../mcp-client/): call other MCP servers from a Mule flow
- [MCP IDE Setup](../mcp-ide-setup/)
- [Agent Fabric](../agent-fabric/)

## References

- [MCP Connector documentation](https://docs.mulesoft.com/mcp-connector/latest/)
- [MCP Connector examples](https://docs.mulesoft.com/mcp-connector/latest/mcp-connector-examples)
- [MCP Connector reference](https://docs.mulesoft.com/mcp-connector/latest/mcp-connector-reference)
- [MCP Connector release notes](https://docs.mulesoft.com/release-notes/connector/mcp-connector-release-notes-mule-4)
- [MCP specification 2026-07-28](https://modelcontextprotocol.io/specification/2026-07-28) and its [key changes](https://modelcontextprotocol.io/specification/2026-07-28/changelog)
- [MCP tools, 2025-06-18](https://modelcontextprotocol.io/specification/2025-06-18/server/tools)
