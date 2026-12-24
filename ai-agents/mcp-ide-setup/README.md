<!-- type: guide -->
<!-- added: 2026-04 -->
<!-- updated: 2026-12 -->
<!-- mulesoft-version: 4.9.6+ -->
<!-- status: ga -->
<!-- version: 2.0 -->

# MCP IDE Setup: wire a server into an IDE and try it

> Two different servers get wired into an IDE. One helps you build Mule apps. The other is the tool you built. This recipe covers both, and how to check a tool's description before an agent reads it.

## Two servers, two jobs

| | MuleSoft MCP Server | Your own MCP server |
|---|---|---|
| What it is | An npm package from MuleSoft, `mulesoft-mcp-server` | A Mule app with an MCP Connector tool listener, like [`mcp-server-basics`](../mcp-server-basics) |
| Who it is for | You, while you build | The agent that will call your tool |
| Runs where | On your machine, started by the IDE (stdio) | On a Mule runtime, reached by URL (Streamable HTTP) |
| Tools | 49 in the tool reference summary table (read 23 Dec 2026) | The ones you wrote |
| Needs | Node.js 20+, Git, Anypoint Extension Pack 1.10.0+, a connected app | Mule 4.9.6+, Java 17, MCP Connector 1.7.x |

Version 1.0 of this recipe covered only the first one, and had the package name and the VS Code file format wrong. See the change log at the end.

## Step 1: Put the server in the IDE's config file

The files in [`configs/`](configs) hold both servers. Delete the one you do not need.

### Cursor

`.cursor/mcp.json` in the project, or `~/.cursor/mcp.json` for every project. Top-level key `mcpServers`. A remote server needs only `url`. See [`configs/cursor.mcp.json`](configs/cursor.mcp.json).

```json
{
  "mcpServers": {
    "orders": { "url": "http://localhost:8081/mcp" }
  }
}
```

### VS Code

VS Code has two formats, and they are easy to mix up (configuration reference, read 23 Dec 2026):

| File | Top-level key | Notes |
|---|---|---|
| `.mcp.json` at the workspace root, or `~/.copilot/mcp-config.json` | `mcpServers` | The portable format, read by the Copilot harness. [`configs/vscode.mcp.json`](configs/vscode.mcp.json) |
| `.vscode/mcp.json`, or `mcp.json` in your profile | `servers` (plus `inputs`) | The editor-managed format. The reference marks the harness that reads it as deprecated. [`configs/vscode-legacy.mcp.json`](configs/vscode-legacy.mcp.json) |

```json
{
  "mcpServers": {
    "orders": { "type": "http", "url": "http://localhost:8081/mcp", "tools": ["*"] }
  }
}
```

The safest route is the **MCP: Add Server** command, which writes the file for you. The MuleSoft getting-started page still shows `mcp` then `servers` for VS Code. Check which format your VS Code version reads before you copy either.

### The MuleSoft MCP Server entry

```json
"mulesoft": {
  "command": "npx",
  "args": ["-y", "mulesoft-mcp-server", "start"],
  "env": {
    "ANYPOINT_CLIENT_ID": "...",
    "ANYPOINT_CLIENT_SECRET": "...",
    "ANYPOINT_REGION": "PROD_US"
  }
}
```

The package is `mulesoft-mcp-server`. Regions: `PROD_US`, `PROD_EU`, `PROD_CA`, `PROD_JP`. The connected app needs the scopes listed on the getting-started page, per product. Do not put the client secret in a file you commit: the example configs read it from the environment or ask for it.

Other clients use the same server entry under a different key: Claude Desktop, Cline, Windsurf and Trae use `mcpServers`, Zed uses `context_servers`.

## Step 2: Look at what the client sees, before any agent does

An agent picks a tool from three things: its name, its description and its argument schema. You can read exactly those three without an IDE.

With the MCP Inspector (needs Node 22.19.0 or newer):

```bash
npx @modelcontextprotocol/inspector --cli http://localhost:8081/mcp --transport http --method tools/list
```

Save the output and run [`describe-check.dwl`](describe-check.dwl) on it. It flags a description that says too little:

| Check | Why |
|---|---|
| No description, or under 40 characters | Nothing to choose from |
| Does not say when to use it | The agent has to guess the occasion |
| Does not say whether it changes anything | A read and a write look the same |
| An argument with no description | The agent guesses what goes in it |
| An id-like argument with no pattern, enum or example | The agent guesses the format |
| A required argument that is not in `properties` | The call can never be valid |
| Extra arguments are not refused | A wrong argument name passes silently |
| Same description as another tool | The agent cannot tell them apart |

[`sample-tool-descriptions.json`](sample-tool-descriptions.json) has five tools. Two pass and three are flagged with 16 findings between them.

These are word checks on English text. They catch a description that says too little. They cannot tell you whether an agent will pick the tool. Step 3 does that.

## Step 3: Ask in plain words and watch

Open the agent chat in the IDE and ask for the task the way a user would, without naming the tool:

```text
Where is order ORD-7741?
Has my order arrived? The number is 7741.
Cancel order ORD-7741.
```

For each one, expand the tool call and note three things: which tool was picked, what arguments were sent, and what came back.

| What you see | What to change |
|---|---|
| No tool picked | The description does not say when to use it |
| The wrong tool picked | Two descriptions overlap. Say what each one is not for |
| Right tool, wrong argument format (`7741`) | Add a pattern and an example to the argument, and make the refusal say what to send |
| Right tool, invented extra arguments | Set `additionalProperties` to `false` |
| The tool is used for something it cannot do (cancel) | Say in the description that it is read-only |

Change the description, restart the server, ask the same question again. Do not fix it by rewording your question: the next user will not word it your way.

## Trying the wiring without a Mule runtime

[`stand-in/order_status_stand_in.py`](stand-in/order_status_stand_in.py) serves the same tool as `mcp-server-basics` (same name, description and schema, three made-up orders) on `http://127.0.0.1:8081/mcp`. It is a Python stand-in, not the Mule flow. Use it to check the client config and to see the calls arrive, then point the same config at your Mule app.

```bash
pip install mcp jsonschema uvicorn
python stand-in/order_status_stand_in.py            # the description from mcp-server-basics
python stand-in/order_status_stand_in.py --vague    # "Gets order data.", to compare
python stand-in/try_calls.py http://127.0.0.1:8081/mcp ../mcp-server-basics/sample-arguments.json
```

`try_calls.py` sends `initialize`, `tools/list` and one `tools/call` per sample, the way a client does, and prints what came back.

## What was run, and what was not

Run on 23 Dec 2026: the stand-in (Python MCP SDK 2.4.1), `try_calls.py` against it (7 calls: 1 accepted, 6 refused, as expected), the MCP Inspector CLI 2.20.0 against it (`tools/list`, `tools/call`), and `describe-check.dwl` on the sample file and on the stand-in's own tool list (DataWeave 2.12.2).

Not run: no IDE and no agent. The config files are from the vendors' documentation and are checked only as valid JSON. The Mule flow in `mcp-server-basics` is still a sketch that has not been run. The MuleSoft MCP Server was not installed.

## Common gotchas

- `@mulesoft/mcp-server` is not the package name. It is `mulesoft-mcp-server`.
- In VS Code, `mcpServers` and `servers` belong to different files. The wrong key in the right file is ignored without an error you will notice.
- A client caches the tool list. After you change a description, restart the server in the IDE (VS Code has **MCP: Reset Cached Tools**).
- `localhost` in the config means the machine the IDE's agent runs on. In a dev container or a remote session that is not your laptop.
- SSE is deprecated in the MCP Connector. Use the Streamable HTTP endpoint (`/mcp`).

## References

- [MuleSoft MCP Server: getting started](https://docs.mulesoft.com/mulesoft-mcp-server/getting-started)
- [MuleSoft MCP Server: tool reference](https://docs.mulesoft.com/mulesoft-mcp-server/reference-mcp-tools)
- [MCP Connector](https://docs.mulesoft.com/mcp-connector/latest/)
- [VS Code: MCP configuration reference](https://code.visualstudio.com/docs/agents/reference/mcp-configuration)
- [Cursor: Model Context Protocol](https://cursor.com/docs/mcp)
- [MCP Inspector](https://modelcontextprotocol.io/docs/tools/inspector)

## Change log

- **2.0 (Dec 2026).** Added the second server (your own tool) and the try-it steps. Fixed the package name (`mulesoft-mcp-server`, was `@mulesoft/mcp-server`). Fixed the VS Code config (was `mcp` then `servers` in `.vscode/mcp.json`). Replaced "37+ tools" with the count from the reference page. Removed the claim that missing scopes and old Node versions "fail silently", which I could not confirm. Added `describe-check.dwl`, the sample file, the config files and the stand-in.
