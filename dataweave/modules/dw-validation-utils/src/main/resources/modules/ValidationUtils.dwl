%dw 2.0
import try from dw::Runtime

/**
 * ValidationUtils — Reusable validation functions for DataWeave 2.x
 *
 * Validate incoming data before processing. Each validation function
 * returns an Object with { valid: Boolean, error: String? } for
 * consistent error handling.
 *
 * Usage:
 *   import modules::ValidationUtils
 *   ValidationUtils::isRequired(payload.name, "name")
 *   ValidationUtils::validateAll(payload, validationRules)
 *   ValidationUtils::validateAll(payload, validationRules, true)   // strict: reject unknown fields
 */

/**
 * Check if a value is present (not null, not empty string, not empty array).
 * Returns { valid: true } or { valid: false, field: fieldName, error: "..." }
 */
fun isRequired(val: Any, fieldName: String): Object =
    if (val == null) { valid: false, field: fieldName, error: "$(fieldName) is required" }
    else if (val is String and isEmpty(val as String)) { valid: false, field: fieldName, error: "$(fieldName) must not be empty" }
    else if (val is Array and isEmpty(val as Array)) { valid: false, field: fieldName, error: "$(fieldName) must not be empty" }
    else { valid: true }

/**
 * Validate minimum string length.
 */
fun minLength(s: String, min: Number, fieldName: String = "field"): Object =
    if (sizeOf(s) < min) { valid: false, field: fieldName, error: "$(fieldName) must be at least $(min) characters" }
    else { valid: true }

/**
 * Validate maximum string length.
 */
fun maxLength(s: String, max: Number, fieldName: String = "field"): Object =
    if (sizeOf(s) > max) { valid: false, field: fieldName, error: "$(fieldName) must not exceed $(max) characters" }
    else { valid: true }

/**
 * Validate a number is within a range (inclusive).
 */
fun inRange(n: Number, min: Number, max: Number, fieldName: String = "field"): Object =
    if (n < min or n > max) { valid: false, field: fieldName, error: "$(fieldName) must be between $(min) and $(max)" }
    else { valid: true }

/**
 * Validate a string matches a regex pattern.
 */
fun matchesPattern(s: String, regex: String, fieldName: String = "field"): Object =
    if (s matches (regex as Regex)) { valid: true }
    else { valid: false, field: fieldName, error: "$(fieldName) does not match required pattern" }

/**
 * Validate a string is a parseable date in the given format.
 */
fun isValidDate(s: String, fmt: String, fieldName: String = "field"): Object =
    do {
        var parsed = try(() -> s as Date {format: fmt})
        ---
        if (parsed.success) { valid: true }
        else { valid: false, field: fieldName, error: "$(fieldName) is not a valid date (expected format: $(fmt))" }
    }

/**
 * Validate a value is one of an allowed set.
 */
fun isOneOf(val: Any, allowed: Array, fieldName: String = "field"): Object =
    if (allowed contains val) { valid: true }
    else { valid: false, field: fieldName, error: "$(fieldName) must be one of: $((allowed map ($ as String)) joinBy ', ')" }

/**
 * Validate a string is a valid UUID (v4 format).
 */
fun isUUID(s: String): Boolean =
    s matches /^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$/

/**
 * Validate a string is a valid URL.
 */
fun isURL(s: String): Boolean =
    s matches /^https?:\/\/[^\s\/$.?#].[^\s]*$/

/**
 * Validate a string matches E.164 phone number format.
 */
fun isPhone(s: String): Boolean =
    s matches /^\+?[1-9]\d{1,14}$/

/**
 * Name the JSON type of a value: "null", "string", "number", "boolean", "array", "object".
 */
fun typeName(val: Any): String =
    if (val == null) "null"
    else if (val is String) "string"
    else if (val is Number) "number"
    else if (val is Boolean) "boolean"
    else if (val is Array) "array"
    else if (val is Object) "object"
    else "other"

/**
 * Validate the JSON type of a value.
 * expected: "string", "number", "integer", "boolean", "array" or "object".
 * A number sent as text ("10") is not a number.
 */
fun isType(val: Any, expected: String, fieldName: String = "field"): Object = do {
    var want = lower(expected)
    var got = typeName(val)
    var ok = if (want == "integer") (val is Number and (val as Number) == floor(val as Number))
             else got == want
    ---
    if (ok) { valid: true }
    else if (want == "integer" and got == "number") { valid: false, field: fieldName, error: "$(fieldName) must be a whole number" }
    else { valid: false, field: fieldName, error: "$(fieldName) must be of type $(want), got $(got)" }
}

/**
 * Check that an object has no fields outside an allowed list.
 * Returns { valid: true, unknown: [] } or { valid: false, unknown: [...], error: "..." }
 */
fun noUnknownFields(obj: Object, allowed: Array<String>): Object = do {
    var unknown = (namesOf(obj) map ($ as String)) filter (k) -> !(allowed contains k)
    ---
    if (isEmpty(unknown)) { valid: true, unknown: [] }
    else { valid: false, unknown: unknown, error: "Unknown fields: $(unknown joinBy ', ')" }
}

/**
 * Validate an entire payload against a rules object.
 * Rules format: { fieldName: { required: true, type: "string", minLength: 3, maxLength: 50 } }
 * Rule keys: required, type, minLength, maxLength, min, max, pattern, oneOf.
 *
 * - A missing optional field is skipped. A missing required field gives one error.
 * - min or max on a value that is not a number is an error, not a silent pass.
 * - strict = true also rejects fields that have no rule.
 *
 * Returns { valid: Boolean, errors: Array<Object> }
 */
fun validateAll(obj: Object, rules: Object, strict: Boolean = false): Object = do {
    var ruleErrors = (rules pluck (rule, fieldName) -> do {
        var fieldNameStr = fieldName as String
        var value = obj[fieldNameStr]
        var present = value != null
        var declaredType = rule."type"
        var wantsNumber = rule.min != null or rule.max != null
        var fieldErrors: Array = (
            (if (rule.required == true)
                [isRequired(value, fieldNameStr)]
            else [])
            ++ (if (present and declaredType != null)
                [isType(value, declaredType as String, fieldNameStr)]
            else [])
            ++ (if (present and declaredType == null and wantsNumber and !(value is Number))
                [isType(value, "number", fieldNameStr)]
            else [])
            ++ (if (rule.minLength != null and value is String)
                [minLength(value as String, rule.minLength as Number, fieldNameStr)]
            else [])
            ++ (if (rule.maxLength != null and value is String)
                [maxLength(value as String, rule.maxLength as Number, fieldNameStr)]
            else [])
            ++ (if (wantsNumber and value is Number)
                [if (rule.min != null and rule.max != null)
                    inRange(value as Number, rule.min as Number, rule.max as Number, fieldNameStr)
                 else if (rule.min != null and (value as Number) < (rule.min as Number))
                    { valid: false, field: fieldNameStr, error: "$(fieldNameStr) must be at least $(rule.min)" }
                 else if (rule.max != null and (value as Number) > (rule.max as Number))
                    { valid: false, field: fieldNameStr, error: "$(fieldNameStr) must be at most $(rule.max)" }
                 else { valid: true }]
            else [])
            ++ (if (rule.pattern != null and value is String)
                [matchesPattern(value as String, rule.pattern as String, fieldNameStr)]
            else [])
            ++ (if (present and rule.oneOf != null)
                [isOneOf(value, rule.oneOf as Array, fieldNameStr)]
            else [])
        ) filter ($.valid == false)
        ---
        fieldErrors
    }) flatMap $
    var known = namesOf(rules) map ($ as String)
    var unknownErrors = if (strict)
            noUnknownFields(obj, known).unknown map (k) ->
                { valid: false, field: k, error: "$(k) is not an accepted field" }
        else []
    var errors = ruleErrors ++ unknownErrors
    ---
    {
        valid: isEmpty(errors),
        errors: errors
    }
}

/**
 * Check that an object contains all required fields (non-null).
 */
fun hasRequiredFields(obj: Object, fields: Array<String>): Object = do {
    var missing = fields filter (f) -> obj[f] == null
    ---
    if (isEmpty(missing)) { valid: true, missing: [] }
    else { valid: false, missing: missing, error: "Missing required fields: $(missing joinBy ', ')" }
}
