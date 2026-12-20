%dw 2.0
output application/json

// Build the response for a bulk request: one overall status, counts at the
// top, and one entry for every record that did not go through, each saying
// what the caller should do with that record.
//
// Input (payload): one batch, or an array of them
//   records    the records as they were received (only id is read)
//   failures   one entry per record that failed. Start from the output of
//              ../../http-errors/status-code-mapper/status-map.dwl (it
//              supplies status, side, retry, kind, safeToRepeat and
//              retryAfterSeconds) with path set to "/records/<index>",
//              counting from 0.
//   listAll?   true to list the records that succeeded as well
//
// Output: { httpStatus, retryAfterSeconds?, body }
//
// action is one of:
//   "fix-and-resend"       the record is wrong; sending it again unchanged fails again
//   "resend"               nothing wrong with the record; send it again
//   "check-before-resend"  the backend may already have written it
//   "report"               nothing the caller can change

fun indexOfRecord(f: Object): Number = (f.path splitBy "/")[-1] as Number

fun actionFor(f: Object): String =
    if (f.retry == "fix-first") "fix-and-resend"
    else if (f.safeToRepeat default false) "resend"
    else if (f.retry == "if-idempotent") "check-before-resend"
    else "report"

// What a caller is told about a failure. The detail of a backend failure
// stays in the log: only the record's own problems are spelled out.
fun entry(f: Object, records: Array): Object = do {
    var i = indexOfRecord(f)
    ---
    {
        index: i,
        (id: records[i].id) if (records[i].id != null),
        status: f.status,
        code: f.kind,
        action: actionFor(f),
        (retryAfterSeconds: f.retryAfterSeconds) if (actionFor(f) == "resend" and f.retryAfterSeconds is Number),
        detail: if (f.side == "caller") (f.detail default "The record was not accepted.")
                else "A backend system did not complete this record."
    }
}

fun count(items: Array, action: String): Number = sizeOf(items filter ($.action == action))

fun build(b: Object): Object = do {
    var records = b.records default []
    var failed = ((b.failures default []) map entry($, records)) orderBy $.index
    var total = sizeOf(records)
    var waits = (failed filter ($.retryAfterSeconds != null)) map $.retryAfterSeconds
    var statuses = (failed map $.status) distinctBy $
    // 200 when everything went through. 207 when some did. When nothing did,
    // a 2xx would be read as success by a caller that only looks at the
    // status line, so the batch gets the failure's own status if every
    // record failed the same way.
    var httpStatus =
        if (isEmpty(failed)) 200
        else if (sizeOf(failed) < total) 207
        else if (sizeOf(statuses) == 1) statuses[0]
        else 207
    var failedIndexes = failed map $.index
    var succeeded = (records map ((r, i) -> { index: i, (id: r.id) if (r.id != null), status: 200 }))
                    filter (!(failedIndexes contains $.index))
    ---
    {
        (name: b.name) if (b.name != null),
        httpStatus: httpStatus,
        (retryAfterSeconds: max(waits)) if (!isEmpty(waits) and httpStatus != 207),
        body: {
            // "partial" and "failed" are words a caller can test for without
            // walking the list. See ../../http-errors/status-code-mapper/error-in-200.dwl
            status: if (isEmpty(failed)) "complete" else if (sizeOf(failed) < total) "partial" else "failed",
            summary: {
                total: total,
                succeeded: total - sizeOf(failed),
                failed: sizeOf(failed),
                resend: count(failed, "resend"),
                fixAndResend: count(failed, "fix-and-resend"),
                checkBeforeResend: count(failed, "check-before-resend"),
                report: count(failed, "report")
            },
            (resend: {
                records: (failed filter ($.action == "resend")) map $.index,
                (afterSeconds: max(waits)) if (!isEmpty(waits))
            }) if (count(failed, "resend") > 0),
            failures: failed,
            (succeeded: succeeded) if (b.listAll default false)
        }
    }
}
---
if (payload is Array) (payload map build($)) else build(payload)
