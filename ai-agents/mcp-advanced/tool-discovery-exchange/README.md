<!-- type: recipe -->
<!-- added: 2026-04 -->
<!-- updated: 2026-12 -->
<!-- mulesoft-version: 4.9.6+ -->
<!-- status: ga -->
<!-- version: 2.0 -->

## Publish an MCP server to Exchange, with an owner, a version and a review

> A tool nobody can discover is an API nobody calls. Exchange has an asset type for MCP servers. This recipe covers what to put in it and what to check before each version goes in.

### What changed from version 1.0

Version 1.0 described a custom `mcp-tool` asset type and a Mule flow that queried Exchange to build a tool list. Neither is how Exchange works today (docs read 24 Dec 2026):

| In version 1.0 | Today |
|---|---|
| Publish each tool as a custom asset of type `mcp-tool` | Exchange has an **MCP** asset type. The asset is the server; its tools are listed inside it |
| A `serverUrl` per tool | One transport per server |
| A Mule flow at `/mcp/tools/list` that calls the Exchange API and returns tools | Not needed. Agents ask the MCP server for its tools. To search the catalogue, Exchange has its own MCP endpoint |
| "Cache the tool list: Exchange API has rate limits" | Removed. It belonged to the flow above |

### Step 1: Publish the server

In Exchange: **Publish new asset**, enter a name, choose the **MCP** asset type, then one of two methods.

| Method | What you give it |
|---|---|
| **Fetch MCP URL** | The server's URL, and credentials if it needs them. **Test Connection**, then **Preview** the schema |
| **Upload MCP file** | A JSON file that describes the server |

Then pick the platform and **Publish**. The asset appears on the **Agents & Tools** tab.

[`orders-mcp-server.exchange.json`](orders-mcp-server.exchange.json) is a file for the second method, for the tool from [`mcp-server-basics`](../../mcp-server-basics). It follows the rules on the Creating an Asset page: `transport` is the one required property, each tool needs `name` and `inputSchema`, and `protocolVersion` must be one of the listed values. It has **not** been uploaded to Exchange. MuleSoft says its schema is a customised version of the official one, so validate it there before relying on it.

Other ways in, from the Exchange overview: publishing an agent network project from Anypoint Code Builder creates an asset for each MCP server in it, and scanners import MCP servers from external providers.

### Step 2: Fill in the card

Exchange holds the name, description, version and lifecycle state. The rest is yours to add in the asset's description or custom fields. This is the card the review in step 3 reads:

| Field | Why |
|---|---|
| `assetId` | The name other projects refer to |
| `owner` | A team, not a person. Who answers when a tool misbehaves |
| `contact` | How to reach the owner |
| `version`, `previousVersion` | Major.minor.patch |
| `lifecycle` | `development`, `stable` or `deprecated`, the three Exchange states |
| `reviewedBy` | Someone other than the owner |
| `replacedBy`, `sunsetDate` | Only when deprecated |

### Step 3: Review before publishing

[`release-check.dwl`](release-check.dwl) compares the tool list about to be published with the one from the version before, and reads the card.

```
dw run -i payload=one-release.json -f release-check.dwl
```

The input is `{ card, previous, current }`, where `previous` and `current` are `tools/list` results (`previous` is null for a first publish). [`sample-releases.json`](sample-releases.json) has twelve cases; copy one into `one-release.json`.

What decides the size of the version bump:

| Change | Bump |
|---|---|
| A tool removed or renamed | major |
| A new required argument, or an optional one made required | major |
| An argument removed, or its type or pattern changed | major |
| A new tool | minor |
| A new optional argument | minor |
| A description reworded | patch, and re-test with an agent |

What holds a release:

- No owner, or no contact
- Stable with no reviewer, or reviewed by its own owner
- The declared version is a smaller bump than the changes need
- The content changed but the version did not
- Deprecated without a replacement or a date
- A deprecated version that changes what it exposes

On the twelve samples: five pass, seven are held.

### Step 4: Deprecate on purpose

Exchange has three lifecycle states: development, stable and deprecated. A version must be stable before it can be deprecated. Deprecating hides the version; it does not stop the server answering.

So a deprecation is three things, and only the first is in Exchange:

1. Change the lifecycle state of the old version.
2. Say in the card what replaces it and the date after which it stops answering.
3. Keep the old server running until that date, then turn it off.

A deleted asset is not gone at once: Exchange waits 7 days before it removes it for good, and the same group, asset id and version cannot be reused in that time.

### Finding it again

- People: the **Agents & Tools** tab in Exchange.
- AI clients: Exchange has an MCP endpoint, `https://anypoint.mulesoft.com/exchange/mcp`, for searching assets and reading their metadata. It needs Anypoint credentials for private assets. Not tried here.

### What was run, and what was not

Run on 24 Dec 2026 with DataWeave 2.12.2: `release-check.dwl` on the twelve samples. Both JSON files parse.

Not run: nothing was published to Exchange, no Anypoint organisation was used, and the Exchange MCP endpoint was not called. The steps are from the documentation.

### Gotchas

- The asset type is fixed when the asset is created. An MCP server published as a custom asset stays a custom asset.
- A new version keeps the previous version's name, icon and description. Editing those changes every version.
- The Exchange description is for people browsing the catalogue. The tool descriptions inside the schema are what an agent reads. Check both; see [`mcp-ide-setup`](../../mcp-ide-setup) for a check on the second.
- Rewording a tool description is a patch by the rules above, but it can change which tool an agent picks. Re-test.

### Related
- [MCP Server Basics](../../mcp-server-basics/) — the tool this recipe publishes
- [MCP IDE Setup](../../mcp-ide-setup/) — reading the tool list and checking descriptions
- [MCP Client](../../mcp-client/) — `check-tool.dwl`, the same contract seen from the caller
- [OAuth Security](../oauth-security/) — securing tool access

### References
- [Creating an Asset: Create an MCP Server](https://docs.mulesoft.com/exchange/to-create-an-asset)
- [Anypoint Exchange Overview](https://docs.mulesoft.com/exchange/)
- [Manage Versions](https://docs.mulesoft.com/anypoint-exchange/to-deprecate-asset)
- [Publishing Assets Using the Exchange API: lifecycle state](https://docs.mulesoft.com/exchange/exchange-api)
- [Retrieving Asset Metadata Using an MCP Server Endpoint](https://docs.mulesoft.com/exchange/retrieve-asset-metadata-using-mcp)
- [Publish Agent Network Assets](https://docs.mulesoft.com/agent-network/latest/af-publish-agent-network-assets)
