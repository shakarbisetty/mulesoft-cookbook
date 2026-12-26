<!-- type: recipe -->
<!-- added: 2026-04 -->
<!-- updated: 2026-12 -->
<!-- mulesoft-version: 4.x -->
<!-- status: ga -->
<!-- version: 2.0 -->

## OAuth for MCP servers: who is this agent?
> Decide what an MCP server answers once it knows what the bearer token is: let the call through, send 401 with a pointer to the authorization server, or send 403 naming the scope the tool needs.

Checked against the MCP specification revision 2026-07-28 and the MuleSoft documentation on 25 Dec 2026.

### What changed in v2.0
- v1.0 said MCP does not define authorization. It does. Since the 2025-06-18 revision an MCP server on an HTTP transport is an OAuth resource server, and the 2026-07-28 revision is what this recipe follows.
- v1.0 had invalid XML in the 401 branch (an unquoted attribute) and an `http:response` element placed in the flow, where it is not allowed. Both are gone.
- v1.0 only asked "is the token active?". v2.0 also asks who issued it, whether it was issued for this server, and whether it carries the scope the tool needs.
- The decision is now a DataWeave script with sample cases, so it can be run without a Mule runtime or an authorization server.

### When to Use
- An MCP server reachable over HTTP by agents you do not control
- Tools that read for some callers and write for others
- A review where somebody asks "which agent made this call, and for which user?"

Not for stdio servers. The specification says those take credentials from the environment.

### What the specification asks of the server
In my words. Read the specification for the exact text.

| Topic | What the server does |
|---|---|
| Role | Acts as an OAuth 2.1 resource server. It does not issue tokens. |
| Discovery | Publishes protected resource metadata (RFC 9728) that names its authorization server. |
| No token, or a bad one | 401 with a `WWW-Authenticate: Bearer` header carrying `resource_metadata`, and ideally `scope`. |
| Audience | Accepts only tokens issued for this server. The client asks for them with the `resource` parameter (RFC 8707). |
| Passing tokens on | Never forwards the caller's token to the system behind the tool. |
| Missing scope | 403 with `error="insufficient_scope"` and all the scopes the operation needs, in one go. |
| Scope hierarchy | A broader scope that implies a narrower one must count. |

Authorization is optional in MCP. If you support it over HTTP, this is the shape.

### Files

| File | What it is | Run? |
|---|---|---|
| `token-decision.dwl` | Introspection result + tool name in, `200` / `401` / `403` and the `WWW-Authenticate` value out | Yes, DataWeave CLI 2.12.2 |
| `one-request.json` | One case, ready to run | Input for the script |
| `sample-requests.json` | 14 cases: no token, inactive, expired, wrong issuer, wrong audience, each scope and tool pairing, an unmapped tool, a token about to expire | Input for the script |
| `protected-resource-metadata.json` | The document to serve at `/.well-known/oauth-protected-resource` | Valid JSON, not served anywhere |
| `validate-token.xml` | Sub-flow sketch: introspect (RFC 7662), then run the script | **Not run.** Well-formed XML only |

### The decision

```dataweave
if (tok == null)
    unauthorized("no token", false)
else if (tok.active != true)
    unauthorized("token is not active", true)
else if (tok.exp != null and tok.exp <= nowS)
    unauthorized("token has expired", true)
else if (tok.iss != cfg.issuer)
    unauthorized("token was issued by a different authorization server", true)
else if (not (audiences contains cfg.resource))
    unauthorized("token was not issued for this server", true)
else if (not isEmpty(missing))
    forbidden(...)
else { status: 200, ... cacheSeconds: cacheFor }
```

The order matters. Identity questions come first and all end in 401. The scope question comes last and ends in 403, because by then the server knows who is asking.

Scopes per tool are configuration, not code:

```json
"toolScopes": {
  "get-order-status": ["orders:read"],
  "list-orders-for-customer": ["orders:read"],
  "cancel-order": ["orders:write"]
},
"implies": { "orders:write": ["orders:read"] }
```

A tool that is missing from `toolScopes` is refused for everyone. Adding a tool and forgetting its scope fails closed.

### Run it

From this folder, with the DataWeave CLI installed. `one-request.json` is one case (a read token calling the write tool). `sample-requests.json` holds all 14 in the same shape, plus a `case` label:

```bash
dw run -i payload=one-request.json -f token-decision.dwl
```

Results on 25 Dec 2026 over the 14 cases: 6 allowed, 5 answered 401, 3 answered 403.

| Case | Status | Reason |
|---|---|---|
| no token | 401 | no token |
| token is not active | 401 | token is not active |
| expired a minute ago | 401 | token has expired |
| issued by another authorization server | 401 | different authorization server |
| valid, but issued for a different API | 401 | not issued for this server |
| read scope, read tool | 200 | cache 60 s |
| read scope, list the tools | 200 | cache 60 s |
| read scope, write tool | 403 | missing scope: orders:write |
| write scope, write tool | 200 | cache 60 s |
| write scope, read tool | 200 | write implies read |
| no scopes at all | 403 | missing scope: orders:read |
| a tool with no scope mapping | 403 | nobody may call it |
| audience is a list that includes this server | 200 | cache 60 s |
| valid, 20 seconds left | 200 | cache 20 s, not 60 |

The 401 for a missing token:

```
WWW-Authenticate: Bearer resource_metadata="https://mcp.example.com/.well-known/oauth-protected-resource", scope="orders:read"
```

The 403 for a read token calling the write tool:

```
WWW-Authenticate: Bearer error="insufficient_scope", scope="orders:write", resource_metadata="https://mcp.example.com/.well-known/oauth-protected-resource"
```

### Caching
- Cache only good answers, keyed by a hash of the token, never the token itself.
- Keep it short. The script returns the smaller of the configured lifetime and the time the token has left, so a cached answer never outlives the token.
- A cached answer means a revoked token keeps working until the entry expires. Choose the lifetime with that sentence in mind.
- Cache the token check, not the scope check. The scope check is a lookup and depends on the tool.

### Where to enforce it on MuleSoft
Two places, as the documentation described them on 25 Dec 2026. I have not deployed either.

1. **In the Mule app.** The MCP Connector 1.7 page on server security shows an On New Session Listener that validates an OAuth token and rejects the session with a status code. Its examples use the SSE transport, which the same page limits to single-replica deployments. The page has no authentication example for a Streamable HTTP server and nothing on per-tool scopes. That is why `validate-token.xml` is a sub-flow and not a complete app.
2. **At the gateway.** Omni Gateway's OAuth 2.0 Token Introspection policy can add the `WWW-Authenticate` pointer and serve the metadata document (`enableProtectedResourceMetadata`), and it caches validated tokens (`validatedTokenTTL`, default 600 as documented). There is a separate OAuth 2.0 Protected Resource Metadata policy with per-path scope overrides, and an MCP Attribute-Based Access Control policy for rules per tool. The introspection policy page does not mention an audience check, so confirm how your setup rejects a token issued for another API.

### Gotchas
- "Active" is not enough. A token that is valid for another API of yours is still the wrong token here.
- Do not hand the caller's token to the backend. The tool calls the backend with its own credentials.
- One shared client for every agent gives you one identity in the log. Give each agent its own client, and keep the user in `sub`.
- `tools/list` needs a decision too. This recipe asks for the base scope; it does not hide tools the caller cannot use.
- 401 means "get a token". 403 means "get a better token". Mixing them sends clients round in circles.
- Do not put `offline_access` in the scopes the server advertises. Refresh tokens are between the client and the authorization server.

### Not covered
- The client side: PKCE, the `resource` parameter, client registration, issuer checks on the redirect.
- Validating a JWT locally with the authorization server's keys instead of introspection.
- Sender-constrained tokens (DPoP, mTLS).

### Related
- [MCP Server Basics](../../mcp-server-basics/) - the server these checks sit in front of
- [MCP Client](../../mcp-client/) - the calling side
- [Tool Discovery via Exchange](../tool-discovery-exchange/) - publishing the server
- [Load Balanced Server](../load-balanced-server/) - scaling MCP servers

### References
- MCP specification, Authorization, revision 2026-07-28: https://modelcontextprotocol.io/specification/2026-07-28/basic/authorization
- MCP Connector 1.7, Applying Security to the MCP Server: https://docs.mulesoft.com/mcp-connector/latest/mcp-connector-config-topics
- Omni Gateway, OAuth 2.0 Token Introspection Policy: https://docs.mulesoft.com/gateway/latest/policies-included-oauth-token-introspection
- Omni Gateway, OAuth 2.0 Protected Resource Metadata Policy: https://docs.mulesoft.com/gateway/latest/policies-included-oauth-protected-resource-metadata
- RFC 7662 (introspection), RFC 8707 (resource indicators), RFC 9728 (protected resource metadata), RFC 6750 (bearer tokens)
