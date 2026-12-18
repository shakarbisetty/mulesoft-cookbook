%dw 2.0
output application/json
import dw::Crypto
import toHex from dw::core::Binaries

// Decide what to do with a write request that carries an Idempotency-Key.
//
// Input (payload): one case, or an array of them
//   request   { method, path, idempotencyKey?, body? }
//   stored    what the key store returned for this key, or null:
//             { fingerprint, state: "in-progress" | "done", storedAt, status?, body? }
//   now       the current time (DateTime string)
//   policy?   { ttlSeconds, keyRequired }  overrides for the defaults below
//
// Output: { action, status?, why, fingerprint, ... }
//   process              no usable record: do the write, store the result under the key
//   replay               same key, same request, finished: return the stored result
//   reject-in-progress   same key, same request, first attempt still running: 409
//   reject-mismatch      same key, different request: 422
//   reject-missing-key   key required and not sent: 400
// The three reject codes follow the IETF draft "The Idempotency-Key HTTP
// Header Field" (draft-ietf-httpapi-idempotency-key-header-08, not an RFC).

var defaults = { ttlSeconds: 86400, keyRequired: true }

// Sort object keys at every level, so the same body always becomes the same text.
fun canon(v: Any): Any =
    v match {
        case o is Object -> (o orderBy ((value, key) -> key as String)) mapObject ((value, key) -> { (key): canon(value) })
        case a is Array  -> a map canon($)
        else -> v
    }

// What "the same request" means: method, path and canonical body.
fun fingerprint(r: Object): String =
    lower(toHex(Crypto::hashWith(
        (upper(r.method default "") ++ " " ++ (r.path default "") ++ "\n" ++
         write(canon(r.body default {}), "application/json", { indent: false })) as Binary { encoding: "UTF-8" },
        "SHA-256")))

fun ageSeconds(storedAt: String, now: String): Number =
    ((now as DateTime) - (storedAt as DateTime)) as Number { unit: "seconds" }

fun decide(c: Object): Object = do {
    var p = (c.policy default {}) ++ defaults
    var r = c.request
    var key = r.idempotencyKey default ""
    var fp = fingerprint(r)
    var s = c.stored
    var expired = s != null and ageSeconds(s.storedAt, c.now) > p.ttlSeconds
    ---
    if (isEmpty(key))
        (if (p.keyRequired)
            { action: "reject-missing-key", status: 400, why: "this operation needs an Idempotency-Key" }
         else
            { action: "process", why: "no key sent and none required; a repeat will write again", fingerprint: fp })
    else if (s == null)
        { action: "process", why: "first time this key is seen", fingerprint: fp }
    else if (expired)
        { action: "process", why: "key was seen " ++ ageSeconds(s.storedAt, c.now) ++ " s ago, older than the " ++ p.ttlSeconds ++ " s lifetime; this writes again", fingerprint: fp }
    else if (s.fingerprint != fp)
        { action: "reject-mismatch", status: 422, why: "this key was already used for a different request" }
    else if (s.state == "in-progress")
        { action: "reject-in-progress", status: 409, why: "the first request with this key is still running" }
    else
        { action: "replay", status: s.status, body: s.body, why: "same key, same request: returning the stored result", fingerprint: fp }
}
---
if (payload is Array) (payload map ((c) -> { name: c.name } ++ decide(c))) else decide(payload)
