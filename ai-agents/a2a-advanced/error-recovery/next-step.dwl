%dw 2.0
output application/json
// Decides what a calling agent does after one step of a multi-agent case ends.
//
// In:  payload = { rules:   { maxRetries },
//                  step:    { agent, attempt, taskId, messageIdKept, someoneCanAnswer },
//                  result:  { kind: "task" | "error" | "no_answer", state, retryable, error },
//                  earlier: [ { agent, effect, undo } ] }     steps already completed
// Out: { next, why, undo: [...], needsPerson, notes: [...] }
//
// The task states and error names are A2A 1.0. Everything else is this recipe's
// rule: A2A says what state a task is in, not what the caller should do next.

var rules = payload.rules default {}
var step = payload.step default {}
var r = payload.result default {}
var earlier = payload.earlier default []
var maxRetries = rules.maxRetries default 2
fun blank(v) = v == null or (v is String and trim(v) == "")

// earlier steps that changed something, newest first
var effects = (earlier filter ((e) -> e.effect default false))[-1 to 0] default []
var undoable = effects filter ((e) -> not blank(e.undo))
var notUndoable = effects filter ((e) -> blank(e.undo))
var undoList = undoable map ((e) -> "$(e.agent): $(e.undo)")
var stuck = notUndoable map ((e) -> "$(e.agent) changed something and has no undo")

fun unwind(why) = {
    next: if (isEmpty(undoable)) "person" else "compensate",
    why: why,
    undo: undoList,
    needsPerson: true,
    notes: stuck
}

var decision =
    if (r.kind == "no_answer")
        if (not blank(step.taskId)) { next: "get-task", why: "no answer is not a failure: ask what state the task is in", undo: [], needsPerson: false, notes: [] }
        else if (step.messageIdKept default false) { next: "resend-same-message", why: "no task id to ask about; the same messageId lets an agent that dedupes return the first task", undo: [], needsPerson: false,
               notes: ["a resend is only safe if the agent dedupes on messageId; A2A does not require it"] }
        else { next: "person", why: "no answer, no task id and no messageId to resend: the work may or may not have been done", undo: [], needsPerson: true, notes: [] }
    else if (r.kind == "error")
        if (r.error == "TaskNotCancelableError") { next: "compensate", why: "the task already ended; cancel cannot undo it", undo: undoList, needsPerson: false, notes: stuck }
        else unwind("the agent answered with $(r.error default 'an error')")
    else if (r.state == "TASK_STATE_COMPLETED") { next: "go-on", why: "completed", undo: [], needsPerson: false, notes: [] }
    else if (["TASK_STATE_SUBMITTED", "TASK_STATE_WORKING"] contains r.state) { next: "wait-then-cancel", why: "still in progress: poll to the deadline, then CancelTask", undo: [], needsPerson: false, notes: [] }
    else if (r.state == "TASK_STATE_FAILED")
        if ((r.retryable default false) and (step.attempt default 1) <= maxRetries) { next: "retry", why: "failed and marked retryable, attempt $(step.attempt default 1) of $(maxRetries + 1)", undo: [], needsPerson: false, notes: [] }
        else unwind(if (r.retryable default false) "failed after $(step.attempt default 1) attempts" else "failed and not marked retryable")
    else if (r.state == "TASK_STATE_REJECTED") unwind("rejected: the same request would be rejected again")
    else if (r.state == "TASK_STATE_CANCELED") unwind("canceled")
    else if (["TASK_STATE_INPUT_REQUIRED", "TASK_STATE_AUTH_REQUIRED"] contains r.state)
        if (step.someoneCanAnswer default false) { next: "answer", why: "the agent is waiting for input on the same task", undo: [], needsPerson: false, notes: [] }
        else { next: "person", why: "the agent is waiting and nobody in this run can answer", undo: [], needsPerson: true, notes: ["the task stays open: cancel it if no one answers by the deadline"] }
    else unwind("state $(r.state default 'missing') is not one this recipe knows")
---
{ agent: step.agent } ++ decision
