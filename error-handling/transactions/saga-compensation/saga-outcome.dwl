%dw 2.0
output application/json

// Read the log of a multi-step operation and say where it stands: what is
// done, what has to be undone next and in which order, what was undone, and
// what needs a person.
//
// Input (payload): one saga, or an array of them
//   steps  the steps in the order they run:
//          { name, undo }   undo is the name of the compensating step,
//                           or null when the step cannot be undone
//   log    what has happened so far, in order:
//          { step, phase: "do" | "undo", outcome: "ok" | "failed" | "unknown" }
//          "failed"   the other side refused; nothing was changed
//          "unknown"  no answer (a timeout); it may or may not have happened
//
// Output: { state, safeToRetry, next, undone, needsAttention, warnings }
//   state is one of:
//     "completed"        every step is done
//     "in-progress"      nothing has failed yet
//     "undo-pending"     a step failed; next lists the undo steps to run, in order
//     "rolled-back"      a step failed and everything done before it is undone
//     "needs-attention"  something could not be undone

fun lastOf(items: Array) = if (isEmpty(items)) null else items[-1]
fun reversed(items: Array): Array = if (isEmpty(items)) [] else items[-1 to 0]

fun read(s: Object): Object = do {
    var steps = (s.steps default []) as Array
    var log = (s.log default []) as Array
    fun did(name: String) = lastOf(log filter ($.step == name and $.phase == "do"))
    fun undos(name: String): Array = log filter ($.step == name and $.phase == "undo")
    var attempted = steps filter (did($.name) != null)
    var broke = attempted filter (did($.name).outcome != "ok")
    var failed = !isEmpty(broke)
    // What may have left a change behind: every step that answered ok, and
    // every step that gave no answer. A timeout is not a "no".
    var touched = attempted filter (did($.name).outcome != "failed")
    var work = if (!failed) [] else reversed(touched map ((st) -> do {
        var u = undos(st.name)
        var doneOk = !isEmpty(u filter ($.outcome == "ok"))
        ---
        {
            step: st.name,
            (undo: st.undo) if (st.undo != null),
            (checkFirst: true) if (did(st.name).outcome == "unknown"),
            status: if (st.undo == null) "cannot-undo"
                    else if (doneOk) "undone"
                    else if (isEmpty(u)) "pending"
                    else "undo-failed",
            undoAttempts: sizeOf(u)
        }
    }))
    var pending = work filter ($.status == "pending")
    var stuck = work filter ($.status == "undo-failed" or $.status == "cannot-undo")
    // Design-time check: a step that cannot be undone has to be the last one,
    // or a later failure leaves it in place.
    var misplaced = (steps filter ((st, i) -> st.undo == null and i < sizeOf(steps) - 1)) map $.name
    var twice = (work filter (sizeOf(undos($.step) filter ($.outcome == "ok")) > 1)) map $.step
    var state =
        if (!failed and sizeOf(attempted) == sizeOf(steps)) "completed"
        else if (!failed) "in-progress"
        else if (!isEmpty(stuck)) "needs-attention"
        else if (!isEmpty(pending)) "undo-pending"
        else "rolled-back"
    ---
    {
        (name: s.name) if (s.name != null),
        state: state,
        // Only a clean rollback is safe to send again as a whole.
        safeToRetry: state == "rolled-back",
        (failedAt: broke[0].name) if (failed),
        next: pending map ((w) -> { run: w.undo, "for": w.step, (checkFirst: true) if (w.checkFirst default false) }),
        undone: (work filter ($.status == "undone")) map $.step,
        needsAttention: stuck map ((w) -> {
            step: w.step,
            why: if (w.status == "cannot-undo") "this step has no undo"
                 else "undo " ++ (w.undo default "") ++ " did not succeed after " ++ w.undoAttempts ++ " attempt(s)"
        }),
        warnings:
            (misplaced map ($ ++ " cannot be undone and is not the last step"))
            ++ (twice map ("undo for " ++ $ ++ " succeeded more than once"))
    }
}
---
if (payload is Array) (payload map read($)) else read(payload)
