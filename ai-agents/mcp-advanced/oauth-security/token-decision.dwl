%dw 2.0
output application/json
import * from dw::core::Strings
// Decides what an MCP server answers once it knows what the token is.
//
// In:  payload = {
//        request: { method, tool },      // the MCP method, and the tool name for tools/call
//        token:   null, or the introspection result for the bearer token:
//                 { active, iss, aud, scope, exp, client_id, sub }
//        now:     the current time in seconds since 1970
//        config:  { resource, issuer, metadataUrl, baseScopes, toolScopes, implies, cacheSeconds }
//      }
// Out: { status, reason, wwwAuthenticate, clientId, subject, cacheSeconds }
//      status 200 lets the request through. 401 and 403 carry the
//      WWW-Authenticate header value to send back.
//
// The checks run in this order: is there a token, is it active, did our
// authorization server issue it, was it issued for this server, and only
// then: does it carry the scope this tool needs.

var req = payload.request default {}
var tok = payload.token
var cfg = payload.config default {}
var nowS = payload.now default 0

fun asList(v) =
    if (v == null) []
    else if (v is Array) v
    else ((v as String) splitBy /\s+/) filter ((s) -> not isBlank(s))

// A broader scope implies narrower ones: orders:write lets you read too.
fun expand(scopes) = (scopes flatMap ((s) -> [s] ++ (cfg.implies[s] default []))) distinctBy $

var granted = expand(asList(tok.scope))
var audiences = asList(tok.aud)

// What this request needs. A tool that is not in the map needs a scope nobody has.
var needed =
    if (req.method == "tools/call")
        (cfg.toolScopes[req.tool default ""] default ["(tool not mapped)"])
    else (cfg.baseScopes default [])

var missing = needed filter ((s) -> not (granted contains s))

fun challenge(parts) = "Bearer " ++ (parts joinBy ", ")
var meta = "resource_metadata=\"$(cfg.metadataUrl default '')\""

fun unauthorized(reason, withError) = {
    status: 401,
    reason: reason,
    wwwAuthenticate: challenge(
        (if (withError) ["error=\"invalid_token\""] else [])
        ++ [meta]
        ++ (if (isEmpty(cfg.baseScopes default [])) [] else ["scope=\"$((cfg.baseScopes) joinBy ' ')\""])),
    clientId: null, subject: null, cacheSeconds: 0
}

fun forbidden(reason) = {
    status: 403,
    reason: reason,
    wwwAuthenticate: challenge(
        ["error=\"insufficient_scope\""]
        ++ (if (needed contains "(tool not mapped)") [] else ["scope=\"$(needed joinBy ' ')\""])
        ++ [meta]),
    clientId: tok.client_id, subject: tok.sub, cacheSeconds: 0
}

// Cache a good answer for a short time, and never past the token's own expiry.
var lifetimeLeft = (tok.exp default 0) - nowS
var cacheFor = max([0, min([cfg.cacheSeconds default 0, lifetimeLeft])])
---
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
    forbidden(
        if (needed contains "(tool not mapped)") "tool $(req.tool default '') has no scope mapping, so nobody may call it"
        else "missing scope: $(missing joinBy ' ')")
else {
    status: 200,
    reason: "ok",
    wwwAuthenticate: null,
    clientId: tok.client_id,
    subject: tok.sub,
    cacheSeconds: cacheFor
}
