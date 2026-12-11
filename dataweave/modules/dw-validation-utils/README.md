# dw-validation-utils

> 15 reusable validation functions for DataWeave 2.x: field validation, type checks, pattern matching, unknown-field checks, and bulk payload validation.

## Installation

```xml
<dependency>
    <groupId>cb0ecddd-1505-4354-870f-45c4217384c2</groupId>
    <artifactId>dw-validation-utils</artifactId>
    <version>1.0.0</version>
</dependency>
```

## Usage

```dwl
%dw 2.0
import modules::ValidationUtils
output application/json
---
ValidationUtils::validateAll(payload, {
    name: { required: true, minLength: 2, maxLength: 50 },
    email: { required: true, pattern: "^[^@]+@[^@]+\\.[^@]+$" },
    age: { min: 1, max: 150 },
    status: { oneOf: ["ACTIVE", "INACTIVE", "PENDING"] }
})
```

## Function Reference

| Function | Signature | Description |
|----------|-----------|-------------|
| `isRequired` | `(val: Any, fieldName: String) -> Object` | Check if value is non-null and non-empty |
| `minLength` | `(s: String, min: Number, fieldName: String) -> Object` | Validate minimum string length |
| `maxLength` | `(s: String, max: Number, fieldName: String) -> Object` | Validate maximum string length |
| `inRange` | `(n: Number, min: Number, max: Number, fieldName: String) -> Object` | Validate number is within range |
| `matchesPattern` | `(s: String, regex: String, fieldName: String) -> Object` | Validate string matches regex |
| `isValidDate` | `(s: String, fmt: String, fieldName: String) -> Object` | Validate date format |
| `isOneOf` | `(val: Any, allowed: Array, fieldName: String) -> Object` | Validate value is in allowed set |
| `isUUID` | `(s: String) -> Boolean` | Check UUID v4 format |
| `isURL` | `(s: String) -> Boolean` | Check URL format |
| `isPhone` | `(s: String) -> Boolean` | Check E.164 phone format |
| `typeName` | `(val: Any) -> String` | Name the JSON type of a value |
| `isType` | `(val: Any, expected: String, fieldName: String) -> Object` | Validate JSON type (`string`, `number`, `integer`, `boolean`, `array`, `object`) |
| `noUnknownFields` | `(obj: Object, allowed: Array<String>) -> Object` | Reject fields outside an allowed list |
| `validateAll` | `(obj: Object, rules: Object, strict: Boolean = false) -> Object` | Bulk validate payload against rules; `strict` also rejects fields with no rule |
| `hasRequiredFields` | `(obj: Object, fields: Array<String>) -> Object` | Check all required fields present |

## Rule keys for `validateAll`

| Key | Applies to | Meaning |
|-----|-----------|---------|
| `required` | any | Value must be present and not empty |
| `type` | any | `string`, `number`, `integer`, `boolean`, `array` or `object` |
| `minLength`, `maxLength` | strings | Length limits |
| `min`, `max` | numbers | Inclusive range; either one can be used alone |
| `pattern` | strings | Regex the whole value must match |
| `oneOf` | any | Value must be in the list |

Behaviour to know:

- A missing optional field is skipped. A missing required field gives one error.
- `min` or `max` on a value that is not a number is an error (`amount must be of type number, got string`). Before this change the range check was skipped and the value passed.
- `validateAll(payload, rules, true)` also rejects any field that has no rule.

## Validating agent tool arguments

When an AI agent calls your API as a tool, validate every argument before the backend sees it, and return the errors in a shape the agent can act on.

```dwl
%dw 2.0
import modules::ValidationUtils
output application/json

var rules = {
    orderId:  { required: true, "type": "string", pattern: "^SO-[0-9]{5}\$" },
    amount:   { required: true, "type": "number", min: 0.01, max: 500 },
    currency: { required: true, oneOf: ["USD", "EUR", "GBP"] },
    reason:   { required: true, oneOf: ["damaged", "late", "wrong_item"] },
    note:     { "type": "string", maxLength: 200 }
}
var result = ValidationUtils::validateAll(payload, rules, true)
---
if (result.valid)
    { ok: true, arguments: payload }
else
    {
        ok: false,
        error: "INVALID_ARGUMENTS",
        retryable: true,
        problems: result.errors map { field: $.field, problem: $.error }
    }
```

For `{"orderId":"SO-10482","amount":"ten","currency":"usd","reason":"damaged","force":true}` this returns:

```json
{
  "ok": false,
  "error": "INVALID_ARGUMENTS",
  "retryable": true,
  "problems": [
    { "field": "amount", "problem": "amount must be of type number, got string" },
    { "field": "currency", "problem": "currency must be one of: USD, EUR, GBP" },
    { "field": "force", "problem": "force is not an accepted field" }
  ]
}
```

Verified on DataWeave CLI 2.12.3 (runtime 2.12.2), December 2026.

## Validation Result Format

All validation functions return a consistent format:

```json
// Success
{ "valid": true }

// Failure
{ "valid": false, "field": "email", "error": "email is required" }

// validateAll result
{ "valid": false, "errors": [{ "valid": false, "field": "name", "error": "..." }] }
```

## Testing

34 MUnit test cases covering the functions with basic, edge, and boundary inputs (date formats, range boundaries, pattern mismatches, allowed-value sets, type checks, unknown fields, strict mode).

```bash
mvn clean test
```

## License

[MIT](../../LICENSE)
