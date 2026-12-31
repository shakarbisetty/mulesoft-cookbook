%dw 2.0
output application/json
// Checks one hand-off before an orchestrator sends it to another agent.
//
// In:  payload = { rules:  { maxHop, budget },
//                  desk:   { name, mayCall: [agent names], handOffsSoFar },
//                  target: { name, skills: [skill ids from its agent card] },
//                  skill:  the skill id the desk wants,
//                  request: the JSON-RPC body it is about to send }
// Out: { target, send, holds: [...], notes: [...] }
//
// The message shape follows A2A 1.0. caseId, hop and path in message.metadata,
// the list of agents a desk may call and the budget are this recipe's rules.
// A2A does not define them.

var r = payload.request default {}
var m = r.params.message
var meta = m.metadata default {}
var parts = if (m.parts is Array) m.parts else []
var rules = payload.rules default {}
var desk = payload.desk default {}
var target = payload.target default {}
fun blank(v) = v == null or (v is String and trim(v) == "")
fun carried(p) = sizeOf(["text", "raw", "url", "data"] filter ((k) -> p[k] != null))

var shapeHolds =
    (if (r.method != "SendMessage") ["method is $(r.method default 'missing'); A2A 1.0 uses SendMessage"] else [])
    ++ (if (r.params.task != null) ["params.task is the 0.3 shape; 1.0 sends params.message"] else [])
    ++ (if (m == null) ["no params.message"] else (
        (if (blank(m.messageId)) ["message has no messageId"] else [])
        ++ (if (m.role != "ROLE_USER") ["role is $(m.role default 'missing'); a request carries ROLE_USER"] else [])
        ++ (if (isEmpty(parts)) ["message has no parts"] else [])
        ++ flatten(parts map ((p, i) ->
            (if (p."type" != null or p.kind != null) ["part $(i) has a type or kind field; 1.0 parts carry text, raw, url or data"] else [])
            ++ (if (carried(p) != 1) ["part $(i) needs exactly one of text, raw, url, data"] else [])))
      ))

var caseHolds =
    if (m == null) []
    else if (blank(meta.caseId)) ["no caseId in metadata: the receiver makes its own contextId, so nothing ties this call to the case"]
    else []

var hopHolds =
    if (m == null) []
    else if (not (meta.hop is Number)) ["no hop count in metadata"]
    else if (meta.hop > (rules.maxHop default 3)) ["hop $(meta.hop) is over the limit of $(rules.maxHop default 3)"]
    else []

var pathHolds =
    if (m == null) []
    else if (not (meta.path is Array)) ["no path in metadata"]
    else if (meta.path contains target.name) ["$(target.name default '?') is already in the path $(meta.path joinBy ' > '): this call would loop"]
    else []

var planHolds =
    (if (not ((desk.mayCall default []) contains target.name)) ["$(target.name default '?') is not an agent $(desk.name default 'this desk') may call"] else [])
    ++ (if (not ((target.skills default []) contains payload.skill)) ["$(target.name default '?') has no skill $(payload.skill default '?') on its card"] else [])
    ++ (if ((desk.handOffsSoFar default 0) >= (rules.budget default 6)) ["the case has used its $(rules.budget default 6) hand-offs"] else [])

var textLen = sum(parts map ((p) -> sizeOf(p.text default "")))
var notes =
    (if (textLen > 2000) ["the hand-off carries $(textLen) characters of text: pass ids and let the agent read what it needs"] else [])
    ++ (if ((not blank(m.contextId)) and blank(m.taskId)) ["a contextId is sent with no taskId: fine to continue a conversation with this agent, but it is not the case ID"] else [])

var holds = shapeHolds ++ caseHolds ++ hopHolds ++ pathHolds ++ planHolds
---
{
    target: target.name,
    send: isEmpty(holds),
    holds: holds,
    notes: notes
}
