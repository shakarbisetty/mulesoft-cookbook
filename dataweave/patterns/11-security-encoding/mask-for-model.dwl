/**
 * Pattern: Mask For Model
 * Category: Security & Encoding
 * Difficulty: Advanced
 * Description: Prepare a payload for an AI model call. Walks the whole
 * payload, replaces sensitive values with stable tokens, scrubs emails,
 * card numbers and SSNs out of free text, and returns the token-to-value
 * map separately so it can stay on your side.
 *
 * Input (application/json): see mask-for-model-input.json
 *
 * Output (application/json):
 * {
 *   "forModel": { ...payload with tokens such as <EMAIL_1>... },
 *   "vault":    { "<EMAIL_1>": "maya.okafor@example.com", ... }
 * }
 * Send forModel to the model and to the log. Keep vault server-side.
 */
%dw 2.0
import firstWith from dw::core::Arrays
output application/json

// Field name (lower case) -> kind of secret. Add your own.
var sensitive = {
    email: "EMAIL", phone: "PHONE", ssn: "SSN",
    creditcard: "CARD", dob: "DOB", name: "NAME"
}

// Patterns for secrets hiding inside free text.
var textPatterns = [
    { kind: "EMAIL", regex: /[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/ },
    { kind: "CARD",  regex: /\b(?:\d[ -]?){12,15}\d\b/ },
    { kind: "SSN",   regex: /\b\d{3}-\d{2}-\d{4}\b/ }
]

// Cards are compared without spaces or dashes, so "4111-1111" and "4111 1111" share a token.
fun norm(kind: String, v: String): String =
    if (kind == "CARD") (v replace /[ -]/ with "") else v

// Pass 1: collect every secret as { kind, value }.
fun collect(v: Any, key: String = ""): Array =
    v match {
        case o is Object -> flatten(o pluck ((child, k) -> collect(child, lower(k as String))))
        case a is Array  -> flatten(a map ((child) -> collect(child, key)))
        case s is String ->
            if (sensitive[key] != null) [{ kind: sensitive[key], value: norm(sensitive[key], s) }]
            else flatten(textPatterns map ((p) ->
                flatten(s scan p.regex) map ((hit) -> { kind: p.kind, value: norm(p.kind, hit) })))
        else -> []
    }

var found = collect(payload) distinctBy ($.kind ++ "|" ++ $.value)

// Number the secrets per kind: <EMAIL_1>, <EMAIL_2>, <CARD_1> ...
var tokens = flatten((found groupBy $.kind) pluck ((items, kind) ->
    items map ((item, i) -> { kind: item.kind, value: item.value, token: "<$(kind)_$(i + 1)>" })))

fun tokenFor(kind: String, v: String): String =
    (tokens firstWith ((t) -> t.kind == kind and t.value == norm(kind, v))).token default "<$(kind)>"

fun scrub(s: String): String =
    textPatterns reduce ((p, acc = s) ->
        (flatten(acc scan p.regex) distinctBy $) reduce ((hit, acc2 = acc) ->
            acc2 replace hit with tokenFor(p.kind, hit)))

// Pass 2: rebuild the payload with tokens in place of secrets.
fun mask(v: Any, key: String = ""): Any =
    v match {
        case o is Object -> o mapObject ((child, k) -> { (k): mask(child, lower(k as String)) })
        case a is Array  -> a map ((child) -> mask(child, key))
        case s is String -> if (sensitive[key] != null) tokenFor(sensitive[key], s) else scrub(s)
        else -> v
    }
---
{
    forModel: mask(payload),
    vault: { (tokens map ((t) -> { (t.token): t.value })) }
}
