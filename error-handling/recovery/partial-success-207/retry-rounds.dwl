%dw 2.0
output application/json

// One bulk request where a few records fail. What does the caller send next,
// with three kinds of answer?
//
//   "batch failed"           one status for the whole request, no per-record
//                            result. The caller can only send everything again.
//   "every failure is 422"   per-record results, but every failure has the
//                            same status (this recipe as it was first written).
//                            The caller reads 422 as "fix the record" and does
//                            not resend it unchanged.
//   "status and action"      per-record results from batch-result.dwl. The
//                            caller resends only the records marked "resend".
//
// payload: { total, attemptsAllowed, problems: [{ index, fails, kind }] }
//   fails: "always" (the record is wrong) or "first" (a timeout that clears)
// This is counting, not a load test.

var P = payload

fun failsIn(p: Object, round: Number): Boolean = p.fails == "always" or (p.fails == "first" and round == 1)

// ---- whole batch again until it passes or the attempts run out -------------
fun wholeBatch(): Object = do {
    var rounds = (1 to P.attemptsAllowed) reduce ((r, acc = []) ->
        if (!isEmpty(acc) and acc[-1].failed == 0) acc
        else acc + { round: r, sent: P.total, failed: sizeOf(P.problems filter failsIn($, r)) })
    var n = sizeOf(rounds)
    // a record is written in every round in which it does not fail
    var writes = P.problems map ((p) -> sizeOf((1 to n) filter !failsIn(p, $)))
    ---
    {
        answer: "batch failed",
        rounds: n,
        recordsSent: sum(rounds map $.sent),
        writtenMoreThanOnce: (if (n > 1) P.total - sizeOf(P.problems) else 0) + sizeOf(writes filter ($ > 1)),
        neverWritten: sizeOf(writes filter ($ == 0)),
        callerKnows: if (rounds[-1].failed == 0) "it worked"
                     else "the batch failed " ++ n ++ " times; not which records, or why"
    }
}

// ---- per-record results, every failure reported as 422 ----------------------
fun allAs422(): Object = {
    answer: "every failure is 422",
    rounds: 1,
    recordsSent: P.total,
    writtenMoreThanOnce: 0,
    neverWritten: sizeOf(P.problems),
    callerKnows: sizeOf(P.problems) ++ " records need fixing ("
                 ++ sizeOf(P.problems filter ($.fails == "first")) ++ " of them has nothing wrong with it)"
}

// ---- per-record status and action -------------------------------------------
fun statusAndAction(): Object = do {
    var resend = P.problems filter ($.fails == "first")
    var fix = P.problems filter ($.fails == "always")
    ---
    {
        answer: "status and action",
        rounds: if (isEmpty(resend)) 1 else 2,
        recordsSent: P.total + sizeOf(resend),
        writtenMoreThanOnce: 0,
        neverWritten: sizeOf(fix),
        callerKnows: sizeOf(fix) ++ " records need fixing, with the reason for each"
    }
}
---
[wholeBatch(), allAs422(), statusAndAction()]
