%dw 2.0
output application/json
import * from dw::core::Strings
// Reads a tools/list result the way a tool-picking model has to: only the
// name, the description and the argument schema. Flags what is missing.
//
// In:  payload = { tools: [ { name, description, inputSchema }, ... ] }
//      (the body of a tools/list result; a bare array of tools also works)
// Out: one entry per tool: { tool, ok, findings: [ ... ] }
//
// These are word checks on English text. They catch a description that says
// too little. They cannot tell you whether an agent will pick the tool.

var tools = if (payload is Array) payload else (payload.tools default [])

fun has(text, pattern) = (lower(text default "") contains pattern)

// "use it when ...", "when a customer ...", "for ...-ing ..."
fun saysWhen(d) = has(d, /\b(use (it|this)( only)? (when|to|for)|when (a|an|the|you|someone)|if (a|an|the|you))\b/)

// Says whether the call changes anything.
fun saysEffect(d) = has(d, /\b(read-only|does not change|doesn't change|changes|creates|updates|deletes|cancels|sends|writes|cannot be undone|can be undone)\b/)

fun props(t) = (t.inputSchema.properties default {})

fun undocumented(t) =
    (props(t) pluck ((v, k) -> if (isBlank(v.description default "")) (k as String) else null))
        filter ((k) -> k != null)

// An id-like string with no pattern, no enum and no example leaves the format to guesswork.
fun unformatted(t) =
    (props(t) pluck ((v, k) ->
        if ((v."type" default "") == "string"
            and has(k as String, /(id|code|number|date)$/)
            and v.pattern == null and v."enum" == null and v.format == null
            and (not has(v.description default "", /(for example|e\.g\.|such as|like )/)))
            (k as String) else null))
        filter ((k) -> k != null)

fun missingRequired(t) =
    (t.inputSchema.required default []) filter ((r) -> props(t)[r] == null)

fun sameDescription(t) =
    (tools filter ((o) -> o.name != t.name
        and trim(lower(o.description default "")) == trim(lower(t.description default ""))
        and (not isBlank(t.description default "")))) map ((o) -> o.name)

fun findings(t) = flatten([
    if (isBlank(t.description default "")) ["no description"]
    else if (sizeOf(t.description) < 40) ["description is $(sizeOf(t.description)) characters: too short to choose from"]
    else [],
    if ((not isBlank(t.description default "")) and (not saysWhen(t.description))) ["does not say when to use it"] else [],
    if ((not isBlank(t.description default "")) and (not saysEffect(t.description))) ["does not say whether it changes anything"] else [],
    undocumented(t) map ((k) -> "argument $(k) has no description"),
    unformatted(t) map ((k) -> "argument $(k) has no pattern, enum or example"),
    missingRequired(t) map ((k) -> "required argument $(k) is not in properties"),
    if (t.inputSchema.additionalProperties != false and (not isEmpty(props(t)))) ["extra arguments are not refused (additionalProperties is not false)"] else [],
    sameDescription(t) map ((n) -> "same description as $(n)")
])
---
tools map ((t) -> do {
    var f = findings(t)
    ---
    { tool: t.name, ok: isEmpty(f), findings: f }
})
