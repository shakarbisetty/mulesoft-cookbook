%dw 2.0
output application/json
// Compares two agent cards and says how big the change is, and whether the
// new "version" admits it. The rules are this recipe's convention, not A2A's.
// Input: an array of { name, old, new } where old and new are agent cards.

var rank = { none: 0, patch: 1, minor: 2, major: 3 }

fun parts(v) = (v splitBy ".") map ($ as Number)
fun declared(o, n) = do {
    var a = parts(o)
    var b = parts(n)
    ---
    if (b[0] > a[0]) "major"
    else if (b[0] == a[0] and b[1] > a[1]) "minor"
    else if (b[0] == a[0] and b[1] == a[1] and b[2] > a[2]) "patch"
    else "none"
}

fun skillIds(c) = (c.skills default []) map $.id
fun protocols(c) = ((c.supportedInterfaces default []) map $.protocolVersion) distinctBy $
fun skillText(c) = (c.skills default []) reduce ((s, acc = {}) -> acc ++ { (s.id): s.description default "" })

fun findings(o, n) = do {
    var removedSkills = skillIds(o) -- skillIds(n)
    var addedSkills = skillIds(n) -- skillIds(o)
    var droppedProtocols = protocols(o) -- protocols(n)
    var addedProtocols = protocols(n) -- protocols(o)
    var kept = skillIds(o) -- removedSkills
    var reworded = kept filter ((id) -> skillText(o)[id] != skillText(n)[id])
    var otherText = (o.description != n.description) or (o.documentationUrl != n.documentationUrl)
    ---
    (removedSkills map { size: "major", what: "skill removed: $($)" })
    ++ (droppedProtocols map { size: "major", what: "A2A $($) no longer served" })
    ++ (addedSkills map { size: "minor", what: "skill added: $($)" })
    ++ (addedProtocols map { size: "minor", what: "A2A $($) now served" })
    ++ (reworded map { size: "minor", what: "skill description reworded: $($)" })
    ++ (if (otherText) [{ size: "patch", what: "card text changed" }] else [])
}

fun biggest(f) = if (isEmpty(f)) "none" else (f maxBy rank[$.size]).size

---
payload map ((c) -> do {
    var f = findings(c.old, c.new)
    var needs = biggest(f)
    var says = declared(c.old.version, c.new.version)
    ---
    {
        name: c.name,
        versions: "$(c.old.version) -> $(c.new.version)",
        needs: needs,
        declared: says,
        verdict:
            if (needs != "none" and says == "none") "changed without a new version"
            else if (rank[says] < rank[needs]) "under-declared"
            else "ok",
        why: f map $.what
    }
})
