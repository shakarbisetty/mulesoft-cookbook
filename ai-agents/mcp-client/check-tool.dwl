%dw 2.0
output application/json
// Checks that the tool a flow depends on is still there, with the arguments
// the flow sends. Run it on the answer of list-tools, before the first call.
//
// In:  payload = { tools, expect }
//        tools  = the array list-tools returned (each with name, description, inputSchema)
//        expect = { name, sends }   the tool this flow calls and the arguments it sends
// Out: { ok, problems, tool }

var want = payload.expect
var found = (payload.tools default []) filter ($.name == want.name)
var tool = found[0]
var schema = tool.inputSchema default {}
var required = schema.required default []
var known = keysOf(schema.properties default {}) map ($ as String)
// Same name apart from case, dashes and underscores: probably a rename.
fun plain(s) = lower(s replace /[-_]/ with "")
var lookalikes = ((payload.tools default []) filter (plain($.name) == plain(want.name) and $.name != want.name)) map $.name

var problems =
    if (tool == null)
        ["no tool named $(want.name)" ++ (if (isEmpty(lookalikes)) "" else ". Did you mean $(lookalikes joinBy ', ')?")]
    else
        ((required filter (not (want.sends contains $))) map "the tool requires '$($)', which this flow does not send")
        ++ (if (schema.additionalProperties == false)
                ((want.sends filter (not (known contains $))) map "this flow sends '$($)', which the tool does not accept")
            else [])
---
{
    ok: isEmpty(problems),
    problems: problems,
    tool: if (tool == null) null else { name: tool.name, required: required, accepts: known }
}
