%dw 2.0
output application/json
import * from dw::core::Strings
// A review before an MCP server version goes into the catalogue.
//
// In:  payload = {
//        card:     { assetId, owner, contact, version, previousVersion, lifecycle,
//                    reviewedBy, replacedBy, sunsetDate },
//        previous: { tools: [...] } or null     // the tool list of the version before
//        current:  { tools: [...] }             // the tool list about to be published
//      }
//      A tool list is the body of a tools/list result.
// Out: { asset, version, bumpNeeded, bumpDeclared, ok, changes, findings }
//
// The check compares what an agent can see: tool names, descriptions and
// argument schemas. It does not call the server.

var card = payload.card default {}
var prev = payload.previous.tools default []
var curr = payload.current.tools default []
var first = payload.previous == null

fun byName(tools) = tools groupBy ((t) -> t.name) mapObject ((v, k) -> { (k): v[0] })
var P = byName(prev)
var C = byName(curr)

fun props(t) = t.inputSchema.properties default {}
fun required(t) = t.inputSchema.required default []
fun names(o) = o pluck ((v, k) -> k as String)

// Every difference an agent or a calling flow could notice, with the size of bump it needs.
fun toolChanges(name) = do {
    var p = P[name]
    var c = C[name]
    var pp = props(p)
    var cp = props(c)
    ---
    flatten([
        (names(pp) filter ((a) -> cp[a] == null)) map ((a) -> { bump: "major", what: "$(name): argument $(a) removed" }),
        (names(cp) filter ((a) -> pp[a] == null)) map ((a) ->
            if (required(c) contains a) { bump: "major", what: "$(name): new required argument $(a)" }
            else { bump: "minor", what: "$(name): new optional argument $(a)" }),
        (names(cp) filter ((a) -> pp[a] != null and (required(c) contains a) and (not (required(p) contains a))))
            map ((a) -> { bump: "major", what: "$(name): argument $(a) is now required" }),
        (names(cp) filter ((a) -> pp[a] != null and pp[a]."type" != cp[a]."type"))
            map ((a) -> { bump: "major", what: "$(name): argument $(a) changed type" }),
        (names(cp) filter ((a) -> pp[a] != null and pp[a].pattern != cp[a].pattern))
            map ((a) -> { bump: "major", what: "$(name): argument $(a) changed pattern" }),
        if (trim(p.description default "") != trim(c.description default ""))
            [{ bump: "patch", what: "$(name): description changed, so re-test with an agent" }] else []
    ])
}

var changes = if (first) [] else flatten([
    (names(P) filter ((n) -> C[n] == null)) map ((n) -> { bump: "major", what: "tool $(n) removed or renamed" }),
    (names(C) filter ((n) -> P[n] == null)) map ((n) -> { bump: "minor", what: "new tool $(n)" }),
    flatten((names(C) filter ((n) -> P[n] != null)) map ((n) -> toolChanges(n)))
])

var RANK = { none: 0, patch: 1, minor: 2, major: 3 }
var bumpNeeded =
    if (first) "first"
    else if (isEmpty(changes)) "none"
    else (changes maxBy ((c) -> RANK[c.bump])).bump

fun isSemver(v) = (v default "") matches /^[0-9]+\.[0-9]+\.[0-9]+$/
fun parts(v) = (v splitBy ".") map ((x) -> x as Number)

// What the declared version says about itself, compared with the version before.
var bumpDeclared =
    if (first) "first"
    else if ((not isSemver(card.version)) or (not isSemver(card.previousVersion))) "unreadable"
    else do {
        var a = parts(card.previousVersion)
        var b = parts(card.version)
        ---
        if (b[0] > a[0]) "major"
        else if (b[0] == a[0] and b[1] > a[1]) "minor"
        else if (b[0] == a[0] and b[1] == a[1] and b[2] > a[2]) "patch"
        else "none"
    }

var STATES = ["development", "stable", "deprecated"]

var findings = flatten([
    if (isBlank(card.owner default "")) ["no owner"] else [],
    if (isBlank(card.contact default "")) ["no contact for the owner"] else [],
    if (not isSemver(card.version)) ["version $(card.version default 'missing') is not major.minor.patch"] else [],
    if (not (STATES contains (card.lifecycle default ""))) ["lifecycle must be development, stable or deprecated"] else [],
    if (card.lifecycle == "stable" and isBlank(card.reviewedBy default "")) ["stable, but nobody reviewed it"] else [],
    if ((not isBlank(card.reviewedBy default "")) and card.reviewedBy == card.owner) ["reviewed by its own owner"] else [],
    if (card.lifecycle == "deprecated" and isBlank(card.replacedBy default "")) ["deprecated, but it does not say what replaces it"] else [],
    if (card.lifecycle == "deprecated" and isBlank(card.sunsetDate default "")) ["deprecated, but no date after which it stops answering"] else [],
    if (card.lifecycle == "deprecated" and (not isEmpty(changes))) ["a deprecated version should not change what it exposes"] else [],
    if ((not first) and bumpDeclared == "unreadable") ["cannot compare versions"] else [],
    if ((not first) and bumpDeclared != "unreadable" and RANK[bumpNeeded] > RANK[bumpDeclared])
        ["needs a $(bumpNeeded) version, declared as $(bumpDeclared) ($(card.previousVersion) to $(card.version))"] else [],
    if ((not first) and bumpDeclared == "none" and (not isEmpty(changes))) ["the content changed but the version did not"] else [],
    if (isEmpty(curr)) ["no tools in the list"] else []
]) distinctBy $
---
{
    asset: card.assetId,
    version: card.version,
    bumpNeeded: bumpNeeded,
    bumpDeclared: bumpDeclared,
    ok: isEmpty(findings),
    changes: changes map ((c) -> c.what),
    findings: findings
}
