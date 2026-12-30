%dw 2.0
output application/json
// Checks one registry entry: an A2A agent card plus the facts a registry needs
// to govern it (owner, review, status). Says whether the entry may be listed.
//
// In:  payload = { today: "YYYY-MM-DD",
//                  entry: { key, owner, contact, status, submittedBy, reviewedBy,
//                           reviewedOn, reviewEveryDays, card } }
// Out: { key, listable, holds: [...], notes: [...] }
//
// The card fields follow A2A 1.0. Everything about owner, review and status is
// this recipe's rule: A2A does not define a registry.

var e = payload.entry
var card = e.card default {}
var today = payload.today as Date
fun blank(v) = v == null or (v is String and trim(v) == "")

var requiredCard = ["name", "description", "version", "supportedInterfaces", "capabilities",
                    "defaultInputModes", "defaultOutputModes", "skills"]
var skills = if (card.skills is Array) card.skills else []

var cardHolds =
    (requiredCard filter ((n) -> blank(card[n])) map ((n) -> "card is missing $(n)"))
    ++ (if (card.url != null) ["card has the 0.3 field url; 1.0 uses supportedInterfaces"] else [])
    ++ (if ((not blank(card.version)) and (not ((card.version as String) matches /^\d+\.\d+\.\d+$/)))
            ["card version $(card.version) is not major.minor.patch, so a breaking change cannot be told from a small one"] else [])
    ++ flatten(skills map ((s, i) ->
        (["id", "name", "description"] filter ((n) -> blank(s[n])) map ((n) -> "skill $(i) is missing $(n)"))
        ++ (if (isEmpty(s.tags default [])) ["skill $(s.id default i) has no tags, so it cannot be found by tag"] else [])))

var ownerHolds =
    (if (blank(e.owner)) ["no owning team"] else [])
    ++ (if (blank(e.contact)) ["no contact for the owning team"] else [])

var reviewAge = if (blank(e.reviewedOn)) null else (today - (e.reviewedOn as Date)).days
var reviewHolds =
    if (e.status != "approved") []
    else (
        (if (blank(e.reviewedBy)) ["marked approved with no reviewer"] else [])
        ++ (if ((not blank(e.reviewedBy)) and e.reviewedBy == e.submittedBy) ["reviewed by the person who submitted it"] else [])
        ++ (if (reviewAge == null) ["no review date"]
            else if (reviewAge > (e.reviewEveryDays default 180))
                ["last reviewed $(reviewAge) days ago; this entry is due every $(e.reviewEveryDays default 180) days"]
            else [])
        ++ (if (isEmpty(card.securitySchemes default {})) ["approved, but the card declares no authentication"] else [])
    )

var statusHolds =
    if (["approved"] contains e.status) []
    else ["status is $(e.status default 'not set'); only approved entries are listed"]

var notes =
    flatten(skills map ((s) -> if (isEmpty(s.examples default [])) ["skill $(s.id default '?') has no examples"] else []))
    ++ (if (isEmpty(card.signatures default [])) ["card is not signed"] else [])
    ++ (if (blank(card.provider)) ["card names no provider"] else [])

var holds = cardHolds ++ ownerHolds ++ statusHolds ++ reviewHolds
---
{
    key: e.key,
    listable: isEmpty(holds),
    holds: holds,
    notes: notes
}
