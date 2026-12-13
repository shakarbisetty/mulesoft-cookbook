/**
 * Pattern: Unmask Model Answer
 * Category: Security & Encoding
 * Difficulty: Intermediate
 * Description: Put real values back into a model's answer after it has
 * worked on a tokenised payload (see mask-for-model.dwl). Runs on your
 * side, after the model call, using the vault that never left.
 *
 * Input (application/json):
 * {
 *   "answer": "Refund <CARD_1> and confirm to <EMAIL_1>.",
 *   "vault": { "<CARD_1>": "4111111111111234", "<EMAIL_1>": "maya.okafor@example.com" }
 * }
 *
 * Output (application/json):
 * {
 *   "text": "Refund 4111111111111234 and confirm to maya.okafor@example.com.",
 *   "unknownTokens": []
 * }
 */
%dw 2.0
output application/json
var restored = (payload.vault pluck ((value, token) -> { token: token as String, value: value as String }))
    reduce ((entry, acc = payload.answer as String) -> acc replace entry.token with entry.value)
---
{
    text: restored,
    // A token the vault doesn't know was invented by the model. Don't send it on.
    unknownTokens: flatten(restored scan /<[A-Z]+_\d+>/) distinctBy $
}
