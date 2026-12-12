---
name: bulk-data-check
description: Read-only check of code that computes over bulk data — per-element interpreted loops over rows, candles or series, full loads of inputs that may not fit in memory, state lost at batch borders, bulk data written or kept uncompressed. A check, not a fix. Use from the review loop when a diff touches data code, in the night run, or on request.
argument-hint: [diff | <path> | project]
---

# /bulk-data-check

A check, not active work. It reports; the developer, or the agent that knows this project, fixes. It never rewrites the project onto a preferred library or style.

Scope from `$ARGUMENTS`: `diff` (default: the change since `T00`, or `HEAD~1`), a path, or `project` (the whole repository — the night run uses it). The check reads code, the plan's decisions and `docs/PROJECT.md`; it does not run the project's code.

Delegate to the `bulk-checker` subagent (Sonnet, high effort, read-only) with the scope. It answers the four questions in its own instructions and cites `reference.md` (next to this file) for every reason.

The size decides the severity. The largest input and the memory budget come from where the project declared them: a `D<n>` line of the running plan, the task's DATA block, `docs/PROJECT.md`. Without a declared size a finding is PLAUSIBLE: the checker says what size would make it real.

## What happens to the report

- **CONFIRMED** findings become tasks for the implementer in the current plan (the review loop in `/run`): the DIRECTION line is the starting point, the WHERE line is the evidence, the equivalence test against the plain loop and the measurement at the declared size are the implementer's to write.
- **PLAUSIBLE** findings go to `NOTES.md`.
- **Bulk data written or kept uncompressed** (the fourth question) is a cost in disk, not a wrong result: WARN at most, never BLOCK, and under the threshold — 50 MB unless the project declares another — not a finding. Its DIRECTION names the compressed form and the read-back before the raw copy goes; `cc-cleanup --report` lists the files already on disk.
- **BLOCK** — a full load of an input declared larger than the memory budget, or a per-element interpreted loop over an input of declared bulk size: the task that introduced it does not close until it is fixed or the owner records why it stays (`## Assumptions`, with the path).

## When it runs

- From the review loop, when the reviewed diff touches code that computes over bulk data (an import of an array or data-frame library, a reader of CSV, Parquet or another data file, a loop over rows).
- At night with scope `project`, after the full run (`CC_NIGHT_BULK=0` turns it off).
- On request.

Neighbours: a slow query inside the database belongs to `/pgsql-slow-queries`; an input an outsider can make huge on purpose belongs to `/attack`. One spot can be both: two findings, two directions.
