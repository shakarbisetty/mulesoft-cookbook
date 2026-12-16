%dw 2.0
output application/json

// Checks that renaming an error type does not change what the caller is told.
//
// Run status-map.dwl twice (see the README): once on the source types, once on
// the target types. This script takes the two results and the mapping table.
//
//   payload   the mapping table: [{ source, target }]
//   before    status-map.dwl output for { errorType: source } for every row
//   after     status-map.dwl output for { errorType: target } for every row
//
// A row passes when status, retry and kind are the same on both sides.
// Output: { rows, passed, failed, problems: [...] }

fun same(a: Object, b: Object): Boolean =
    a.status == b.status and a.retry == b.retry and a.kind == b.kind

var rows = payload map ((t, i) -> do {
    var a = before[i]
    var b = after[i]
    ---
    {
        source: t.source,
        target: t.target,
        ok: same(a, b),
        (problem: "caller was told " ++ a.status ++ "/" ++ a.retry ++ "/" ++ a.kind
                  ++ " for the source type, " ++ b.status ++ "/" ++ b.retry ++ "/" ++ b.kind
                  ++ " for the target type") if (!same(a, b))
    }
})
---
{
    rows: sizeOf(rows),
    passed: sizeOf(rows filter $.ok),
    failed: sizeOf(rows filter !$.ok),
    problems: rows filter !$.ok
}
