%dw 2.0
output application/json

// Input: the array of violations the JSON module puts in
// error.errorMessage.payload when JSON:SCHEMA_NOT_HONOURED is raised.
// Shape follows the Draft 3 / Draft 4 report documented by MuleSoft.
// Output: one entry per problem, naming the field, so a caller
// (a person or an AI agent) can fix the request and retry.

fun fieldOf(v) =
    if (v.missing != null) (v.missing joinBy ", ")
    else if (!isEmpty(v.instance.pointer default "")) ((v.instance.pointer as String) replace /^\// with "")
    else "(request body)"
---
{
    error: "SCHEMA_VALIDATION_FAILED",
    retryable: true,
    schema: "refund-schema.json",
    problems: payload map (v) -> {
        field: fieldOf(v),
        rule: v.keyword,
        problem: v.message
    }
}
