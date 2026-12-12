## JSON Schema Validation
> Validate incoming JSON against a strict schema, collect every violation, and return them in a shape a caller (a person or an AI agent) can act on.

### When to Use
- You need validation beyond what APIkit provides
- Custom JSON payloads without a RAML/OAS spec
- You want all violations in a single response, not one at a time
- The API is called by an AI agent as a tool, and the same schema will describe that tool

### Files

| File | What it is |
|------|------------|
| [`schemas/refund-schema.json`](schemas/refund-schema.json) | A strict example schema: types, limits, enums, required fields, `additionalProperties: false` |
| [`examples/violations-to-problems.dwl`](examples/violations-to-problems.dwl) | DataWeave that turns the module's violation report into `field` / `rule` / `problem` entries |
| [`examples/sample-violations.json`](examples/sample-violations.json) | A sample report in the shape MuleSoft documents for Draft 3 / Draft 4, to run the DataWeave on the CLI |

### Configuration / Code

```xml
<flow name="refund-request-flow">
    <http:listener config-ref="HTTP_Listener" path="/api/refunds" method="POST">
        <http:error-response statusCode="#[vars.httpStatus default 500]"/>
    </http:listener>
    <try>
        <json:validate-schema schema="schemas/refund-schema.json"/>
        <error-handler>
            <on-error-propagate type="JSON:SCHEMA_NOT_HONOURED">
                <set-variable variableName="httpStatus" value="400"/>
                <ee:transform>
                    <ee:message>
                        <ee:set-payload><![CDATA[%dw 2.0
output application/json
fun fieldOf(v) =
    if (v.missing != null) (v.missing joinBy ", ")
    else if (!isEmpty(v.instance.pointer default "")) ((v.instance.pointer as String) replace /^\// with "")
    else "(request body)"
---
{
    error: "SCHEMA_VALIDATION_FAILED",
    retryable: true,
    schema: "refund-schema.json",
    problems: error.errorMessage.payload map (v) -> {
        field: fieldOf(v),
        rule: v.keyword,
        problem: v.message
    }
}]]></ee:set-payload>
                    </ee:message>
                </ee:transform>
            </on-error-propagate>
        </error-handler>
    </try>
    <flow-ref name="process-refund"/>
</flow>
```

### How It Works
1. `json:validate-schema` checks the payload against the JSON Schema file
2. On violation it raises `JSON:SCHEMA_NOT_HONOURED`. The report is a JSON array of violation objects, available as `error.errorMessage.payload`
3. DataWeave maps each violation to the field it concerns, the schema rule that failed and the message
4. Nothing after the `try` block runs for an invalid request

An earlier version of this recipe split `error.description` on newlines. The JSON module documentation describes the report as a JSON array and reads it from `error.errorMessage.payload`, so the recipe now does the same.

### Loose schema vs strict schema

A schema that only lists property types accepts almost anything. Eight sample requests against a types-only schema and against `refund-schema.json`:

| Request | Types-only schema | `refund-schema.json` |
|---------|-------------------|----------------------|
| Valid request | Accepted | Accepted |
| `currency: "usd"` | Accepted | Rejected (enum) |
| `reason: "customer unhappy"` | Accepted | Rejected (enum) |
| `amount: 5000` | Accepted | Rejected (maximum) |
| `orderId: "10482"` | Accepted | Rejected (pattern) |
| Extra fields `force`, `notifyCustomer` | Accepted | Rejected (additionalProperties) |
| `reason` and `currency` missing | Accepted | Rejected (required, twice) |
| `amount: "ten"` | Rejected (type) | Rejected (type) |

### Reusing the schema for an agent tool

The same schema can describe the tool an agent calls. The `description` on each property is what the model reads, and the `enum`, limits and `additionalProperties: false` are what stop a wrong call. The Model Context Protocol defaults a tool's `inputSchema` to JSON Schema 2020-12 when there is no `$schema` field. `refund-schema.json` declares Draft 4 and uses only keywords that behave the same in Draft 7 and 2020-12 for these samples, so change the `$schema` line when you reuse it and re-run your checks.

### What was verified

- **Schema:** the eight requests above, with the Python `jsonschema` library (Draft 4, and again as Draft 7 and 2020-12 with the same results), December 2026
- **DataWeave:** `examples/violations-to-problems.dwl` on DataWeave CLI 2.12.3 against `examples/sample-violations.json`
- **Not verified:** the flow has not been run in a Mule runtime for this update. The messages in the sample report are illustrative; the exact wording comes from the module

```bash
dw run -i payload=sample-violations.json -f violations-to-problems.dwl
```

### Gotchas
- Schema file path is relative to `src/main/resources/`
- The JSON module must be added as a dependency in `pom.xml`
- Supported schema versions are Draft 3, 4, 6, 7, 2019-09 and 2020-12. Drafts 3 and 4 return a different report shape from the later drafts, so check `error.errorMessage.payload` for your draft before relying on `instance.pointer`, `keyword` and `missing`
- A violation at the top level (a missing required field, an unknown field) has an empty pointer. Take the field names from the violation's own properties or its message
- For large payloads, validation can be CPU-intensive
- Schema validation checks shape, not permission. Whether this caller may refund this amount is a separate check

### Related
- [XSD Validation](../xsd-validation/) — XML schema validation
- [Custom Business Validation](../custom-business-validation/) — business rule validation
- [dw-validation-utils](../../../dataweave/modules/dw-validation-utils/) — the same checks in pure DataWeave
