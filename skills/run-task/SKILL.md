---
name: run-task
description: Procedure for one plan task in a fresh context — what to read, do, verify, mark and log, then stop. Preloaded into the worker agent; usable directly as /run-task <PLAN.md> <T##> for a single task.
argument-hint: <PLAN.md path> <T##>
---

# run-task

This context exists for one task: `<plan path> <T##>`, or a whole child task given as `<task dir>` (a part of a split task, run in its own worktree). Everything else belongs to other contexts.

For `<task dir>`: the task's `task.txt` is the plan — its `+` lines are the work, its `[fast]` VERIFY items are the verify commands, its WRITE-SET is the only code you may change. Commit in the worktree you were started in, run `python3 tasks/scope_check.py <task dir>`, set `status:done` in its `labels.txt` only when every `[fast]` item passed, and end the two return lines with `branch: <current branch name>`.

## Read (and only this)

1. The plan: `## Goal`, `## Decisions`, `## Assumptions`, `## Out of scope`, the last 10 lines of `## Log`, and the line of `<T##>`.
2. If the plan sits in `tasks/<phase>/<NN>-<slug>/`: that task's `task.txt` (CONTEXT paths are the files to open first) and `tasks/PROTOCOL.md` if present.
3. `docs/PROJECT.md` §5 (unattended policy) and §6 (gate checks and the row `Test coverage level`; no row or no file means `critical`).
Do not read other tasks' details unless `<T##>` names them as a dependency.

## Do

- `(needs confirmation)` on the line, or an action from PROJECT.md's "must become BLOCKED" column → mark `- [!] BLOCKED: needs confirmation`, Log line, stop.
- Otherwise do the task by the `/run` rules: `scout`/`test-runner`/`researcher` for noise, no questions, no scope creep, `/diagnose` after the first non-trivial failure — never an unchanged retry.
- Run the task's verify command. Only when the task changed logic: also the unit tests of the touched module — the narrowest selection the runner offers (a file, a package, a name filter; the row `Unit tests of one module` in `docs/PROJECT.md` §6) — and the declared linters and type checks on the changed files; a change to copy, labels, styles, templates or docs stops at the verify command. Nothing wider runs before a mark: not the whole suite, not integration, not end-to-end, not the coverage ratchet. The gate set of §6 belongs to the close of the plan, where each command runs once through `cc-pertask record --plan <plan> -- <command>`; a task does not run it. The one exception is a task that pushes or deploys: `cc-pertask status --plan <plan>` lists every gate command that has not run on the tree as it is now, `cc-pertask record --plan <plan> -- <command>` runs one, and a red one stops the push.
  - Pass → `- [x]`, append `- <time> <T##> done: <one line>` to `## Log`, commit when the repo is git: stage by path (`git add <files you changed> <plan file>`), never `git add -A`/`-u` — a repository with submodules would otherwise commit a moved submodule pointer, and an untracked marker file (like `E2E.RED`) would be swept in. Message in the repository's convention (`tasks/PROTOCOL.md` if present, else `<T##>: <summary>`). If a pre-commit hook rejects the commit, that is a rule of the repository: read its message, fix the cause (branch, message language, staged path), do not bypass with `--no-verify`.
  - In a task tree, after the commit: `python3 tasks/scope_check.py <task dir>` (a tree without it: `python3 ~/.claude/project-template/tasks/scope_check.py <task dir>`) compares the commit with the task's WRITE-SET (CONTEXT for legacy tasks). A file outside it is either moved out into a new task, or — when the task cannot be done without it — added to WRITE-SET with one line in `NOTES.md` saying why. A silent edit outside the write set is never closed.
  - Before `[x]`: `python3 ~/.claude/hooks/integrity-check.py --base <T00 commit> --plan <plan>` — an added suppression (`noqa`, `//nolint`, `#[allow]`, `|| true`, `ignore_errors`, a skipped test), a changed linter/test/type config, a deleted test or a lowered coverage floor is either undone or declared under `## Assumptions` with its path and reason. `stop-guard` runs the same check and will not let a running plan stop over an undeclared one.
  - After any commit that touches a dependency manifest: `python3 tasks/tech_check.py` (or `~/.claude/project-template/tasks/tech_check.py` without a task tree). A new direct dependency needs `docs/tech/<name>@<version>.md` before the task closes; a version bump does not.
  - Fail → `/diagnose`. Still failing → leave `- [ ]`, append `- <time> <T##> open: <root cause or best hypothesis, with evidence>` so the next context starts from evidence, not zero.
- The task line says whether the task has a test, and nothing reopens it. A named test is written first and seen failing before the change; `extends <test>` means the named existing test gets the new case, and no second test is written beside it. `no test (critical level: <reason>)` means none is written. When the code proves to be critical while you do the task — money, access rights, data that can be lost or corrupted, non-trivial logic of the project's own — no unplanned test is written: record `uncovered critical code: <path>` under `## Assumptions` and go on; never ask. A task that fixes a bug gets its regression test at every level: an existing test that can catch the defect is extended, a new one is written only when none can.
- A task that computes over bulk data (the contract's rule: no per-element interpreted loop, a compiled kernel for a path-dependent loop, batches or a stream when the input may not fit): before `[x]`, run it once on an input of the size the plan declares (generated, never committed; a scaled input only when the line says so, with the scale) and append time and peak memory to the `done:` line in `## Log`. A vectorised rewrite of a loop is tested against the plain loop on a small input, the first rows and a batch border included, at every test level.
- A task that writes a consumer of a queue or a log, or a retried external write (the contract's rule: a unique idempotency key, generated once per business operation and enforced by the consumer before the effect is applied): its test feeds the same message delivered twice, through the consumer's entry point, and asserts that the state changed once. Seen red before the enforcement exists — a consumer that passes it without a key check has not been tested. This is critical code at every coverage level.
- Whatever the task creates that is not product source — a one-off script, a download, generated data, a virtual environment, a saved output — goes under `.claude/scratch/<plan slug>/`. What has to live elsewhere (a dataset the product reads, a worktree, a cache outside the repository, a container, a volume) gets its line in the plan's `## Leftovers` in the same step that creates it: `- <path> — delete|keep|evidence[: note]`, path from the repository root. Data kept for later is written compressed and read back before its raw copy is removed; a raw copy is never left beside a `keep` entry. A scratch file an acceptance criterion reads stays where the criterion names it.
- A decision made alone → one line under `## Assumptions`.

## Stop

Stop as soon as `<T##>` is `[x]` or `[!]`, or an `open:` line with evidence is recorded. Do not take another task.
