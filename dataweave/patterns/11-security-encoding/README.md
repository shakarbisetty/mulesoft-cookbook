# 11 — Security & Encoding

Patterns for encoding, decoding, masking, and security-related transformations in DataWeave 2.x.

| Pattern | File | Difficulty | Description |
|---------|------|-----------|-------------|
| Base64 Encode/Decode | [base64-encoding.dwl](base64-encoding.dwl) | Beginner | Encode and decode binary data and file attachments |
| JWT Token Decode | [jwt-decode.dwl](jwt-decode.dwl) | Intermediate | Parse JWT header and payload without verification |
| URL Encode/Decode | [url-encoding.dwl](url-encoding.dwl) | Beginner | Handle query parameters and special characters in URLs |
| Data Masking | [data-masking.dwl](data-masking.dwl) | Intermediate | PII masking for SSN, credit cards, phone numbers, emails |
| Mask For Model | [mask-for-model.dwl](mask-for-model.dwl) | Advanced | Tokenise sensitive values across a whole payload before an AI model call; returns the token map separately |
| Unmask Model Answer | [unmask-model-answer.dwl](unmask-model-answer.dwl) | Intermediate | Put real values back into a model's answer using the token map; flags tokens the model invented |
| HMAC Signature | [hmac-signature.dwl](hmac-signature.dwl) | Advanced | Generate HMAC-SHA256 for webhook verification |
| XML Signature Prep | [xml-signature-prep.dwl](xml-signature-prep.dwl) | Advanced | Canonicalize XML for WS-Security signing |

## Masking for an AI model

`mask-for-model.dwl` walks the whole payload, replaces sensitive values with tokens such as `<EMAIL_1>`, scrubs emails, card numbers and SSNs out of free text, and returns two things: `forModel` and `vault`. Send `forModel` to the model and to your logs. Keep `vault` on your side, and use `unmask-model-answer.dwl` to restore values afterwards.

```bash
dw run -i payload=mask-for-model-input.json -f mask-for-model.dwl
```

Known limits: a name inside free text is not detected, only values under a listed field name and the three text patterns are. The field list treats any field called `name` as a person's name. Verified on DataWeave CLI 2.12.3 (runtime 2.12.2), December 2026.

---

[Back to all patterns](../../README.md)
