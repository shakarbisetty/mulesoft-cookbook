%dw 2.0
output application/json
// Checks an A2A Agent Card against what A2A 1.0 requires, and names the
// fields that only existed in 0.3.
//
// In:  payload = the agent card as JSON
// Out: { ready, protocol: [versions found], errors: [...], leftovers: [...], notes: [...] }
//
// "ready" means: no errors and no 0.3 leftovers. It does not mean the agent works.

var card = payload
fun blank(v) = v == null or (v is String and trim(v) == "")
fun missing(obj, names) = names filter ((n) -> blank(obj[n]))

var requiredTop = ["name", "description", "version", "supportedInterfaces", "capabilities",
                   "defaultInputModes", "defaultOutputModes", "skills"]
var ifaces = if (card.supportedInterfaces is Array) card.supportedInterfaces else []
var skills = if (card.skills is Array) card.skills else []
var bindings = ["JSONRPC", "GRPC", "HTTP+JSON"]

var topErrors = missing(card, requiredTop) map ((n) -> "missing required field: $(n)")

var ifaceErrors = flatten(ifaces map ((i, idx) ->
    (missing(i, ["url", "protocolBinding", "protocolVersion"]) map ((n) -> "supportedInterfaces[$(idx)]: missing $(n)"))
    ++ (if ((not blank(i.protocolVersion)) and (not ((i.protocolVersion as String) matches /^\d+\.\d+$/)))
            ["supportedInterfaces[$(idx)]: protocolVersion should be Major.Minor, found $(i.protocolVersion)"] else [])
))

var skillErrors = flatten(skills map ((s, idx) ->
    (missing(s, ["id", "name", "description"]) map ((n) -> "skills[$(idx)]: missing $(n)"))
    ++ (if (not (s.tags is Array)) ["skills[$(idx)]: missing tags"] else [])
))

var emptyErrors =
    (if (card.supportedInterfaces is Array and isEmpty(ifaces)) ["supportedInterfaces is empty: there is nowhere to call"] else [])
    ++ (if (card.skills is Array and isEmpty(skills)) ["skills is empty: a caller cannot tell what this agent does"] else [])

// Fields a 0.3 card had and a 1.0 card does not.
var leftovers =
    (if (card.url != null) ["url: the address now lives in supportedInterfaces[].url"] else [])
    ++ (if (card.preferredTransport != null) ["preferredTransport: the first entry of supportedInterfaces is the preferred one"] else [])
    ++ (if (card.additionalInterfaces != null) ["additionalInterfaces: merged into supportedInterfaces"] else [])
    ++ (if (card.protocolVersion != null) ["protocolVersion at the top: it is now per interface"] else [])
    ++ (if (card.supportsAuthenticatedExtendedCard != null) ["supportsAuthenticatedExtendedCard: now capabilities.extendedAgentCard"] else [])

var notes =
    flatten(ifaces map ((i, idx) ->
        (if ((not blank(i.protocolBinding)) and (not (bindings contains i.protocolBinding)))
            ["supportedInterfaces[$(idx)]: binding $(i.protocolBinding) is not one of the three core bindings"] else [])
        ++ (if ((not blank(i.url)) and ((i.protocolBinding default "") != "GRPC") and (not ((i.url as String) startsWith "https://")))
            ["supportedInterfaces[$(idx)]: url is not https"] else [])
    ))
    ++ flatten(skills map ((s, idx) ->
        if (isEmpty(s.examples default [])) ["skills[$(idx)]: no examples, so a calling model has less to go on"] else []))
    ++ (if (isEmpty(card.securitySchemes default {})) ["no securitySchemes: the card declares no authentication"] else [])
    ++ (if (isEmpty(card.signatures default [])) ["no signatures: a caller cannot check who published this card"] else [])

var errors = topErrors ++ emptyErrors ++ ifaceErrors ++ skillErrors
---
{
    ready: isEmpty(errors) and isEmpty(leftovers),
    protocol: (ifaces map ((i) -> i.protocolVersion) filter ((v) -> v != null)) distinctBy $,
    errors: errors,
    leftovers: leftovers,
    notes: notes
}
