/**
 * Pattern: AI/LLM Response Parser
 * Category: AI Integration
 * Difficulty: Intermediate
 * Description: Treat a model's reply as an untrusted payload. Find the JSON
 * in the text, parse it, validate the fields the flow depends on, keep only
 * those fields, and return a named error when anything is wrong. Pairs with
 * ai-prompt-builder.dwl, which asks for {"summary": string, "handleFirst": string}.
 *
 * Verified: dw-cli 2.12.3 (DataWeave runtime 2.12.2), 9 Dec 2026.
 *   dw run -i payload=input.json -f ai-response-parser.dwl
 *
 * Named errors:
 *   NO_JSON_FOUND    the reply has no JSON object in it
 *   INVALID_JSON     something JSON-like was found but it does not parse
 *   SCHEMA_MISMATCH  it parsed, but a required field is missing or the wrong type
 *   UNKNOWN_TICKET   handleFirst is not one of the ticket IDs that were sent
 *
 * Limits: this checks shape, not truth. A well-formed reply can still be
 * wrong. Extend the validation block for your own fields.
 *
 * Input (application/json):
 * {
 *   "rawResponse": "Here is my analysis:\n```json\n{\"summary\": \"Timeout is the critical issue.\", \"handleFirst\": \"INC-101\", \"mood\": \"confident\"}\n```\nLet me know if you need more.",
 *   "knownTicketIds": ["INC-101", "INC-098", "INC-095"]
 * }
 *
 * Output (application/json):
 * {
 *   "ok": true,
 *   "parseMethod": "fenced_block",
 *   "value": {
 *     "summary": "Timeout is the critical issue.",
 *     "handleFirst": "INC-101",
 *     "reason": ""
 *   }
 * }
 */
%dw 2.0
output application/json
import try from dw::Runtime

var raw = (payload.rawResponse default "") as String
var known = payload.knownTicketIds default []

// 1. Find the JSON: a fenced block first, otherwise the outermost braces
var fenced = raw scan /(?s)```(?:json)?\s*(\{.*?\})\s*```/
var first = raw indexOf "{"
var last = raw lastIndexOf "}"
var candidate =
    if (!isEmpty(fenced)) { text: fenced[0][1], method: "fenced_block" }
    else if (first >= 0 and last > first) { text: raw[first to last], method: "outer_braces" }
    else if (first >= 0) { text: raw[first to -1], method: "unclosed" }
    else null

// 2. Parse it, and accept only a JSON object
var parsed = if (candidate != null) try(() -> read(candidate.text, "application/json")) else null
var obj = if (parsed != null and parsed.success and (parsed.result is Object)) parsed.result else null

// 3. Validate the fields the flow depends on
var problems = if (obj == null) [] else flatten([
    if (!(obj.summary is String) or isBlank(obj.summary)) ["summary must be a non-empty string"] else [],
    if (!(obj.handleFirst is String)) ["handleFirst must be a string"] else []
])

fun fail(code: String, detail: String) = { ok: false, error: { code: code, detail: detail } }
---
if (candidate == null)
    fail("NO_JSON_FOUND", "The reply contains no JSON object")
else if (obj == null)
    fail("INVALID_JSON", "A JSON-like block was found but could not be parsed as an object")
else if (!isEmpty(problems))
    fail("SCHEMA_MISMATCH", problems joinBy "; ")
else if (!(known contains obj.handleFirst))
    fail("UNKNOWN_TICKET", "handleFirst is not one of the tickets that were sent")
else {
    ok: true,
    parseMethod: candidate.method,
    // 4. Keep only the fields we asked for, with a safe default
    value: {
        summary: trim(obj.summary),
        handleFirst: obj.handleFirst,
        reason: if (obj.reason is String) trim(obj.reason) else ""
    }
}
