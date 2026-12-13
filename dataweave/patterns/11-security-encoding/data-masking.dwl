/**
 * Pattern: Data Masking
 * Category: Security & Encoding
 * Difficulty: Intermediate
 * Description: Mask PII (Personally Identifiable Information) in payloads
 * for logging, audit trails, and non-production environments. Covers SSN,
 * credit cards, phone numbers and emails. Each function keeps just enough
 * of the value for a person to recognise it.
 * For payloads going to an AI model, see mask-for-model.dwl.
 *
 * Input (application/json):
 * {
 *   "customer": {
 *     "name": "John Smith",
 *     "ssn": "123-45-6789",
 *     "creditCard": "4111-1111-1111-1234",
 *     "phone": "+1-202-555-0143",
 *     "email": "john.smith@example.com"
 *   },
 *   "order": {
 *     "id": "ORD-001",
 *     "total": 129.99
 *   }
 * }
 *
 * Output (application/json):
 * {
 *   "customer": {
 *     "name": "John Smith",
 *     "ssn": "***-**-6789",
 *     "creditCard": "************1234",
 *     "phone": "*******0143",
 *     "email": "j****@example.com"
 *   },
 *   "order": {
 *     "id": "ORD-001",
 *     "total": 129.99
 *   }
 * }
 */
%dw 2.0
import repeat from dw::core::Strings
output application/json

fun digitsOf(s: String): String = s replace /[^0-9]/ with ""
fun keepLast4(s: String): String = do {
    var d = digitsOf(s)
    ---
    if (sizeOf(d) <= 4) repeat("*", sizeOf(d)) else repeat("*", sizeOf(d) - 4) ++ d[-4 to -1]
}
fun maskSSN(ssn: String): String = ssn replace /^\d{3}-\d{2}/ with "***-**"
fun maskCC(cc: String): String = keepLast4(cc)
fun maskPhone(p: String): String = keepLast4(p)
fun maskEmail(e: String): String = do {
    var parts = e splitBy "@"
    ---
    if (sizeOf(parts) != 2 or isEmpty(parts[0])) "****" else parts[0][0] ++ "****@" ++ parts[1]
}
---
{
    customer: {
        name: payload.customer.name,
        ssn: maskSSN(payload.customer.ssn),
        creditCard: maskCC(payload.customer.creditCard),
        phone: maskPhone(payload.customer.phone),
        email: maskEmail(payload.customer.email)
    },
    order: payload.order
}
