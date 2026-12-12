# AGENTS.md

Shared instructions for every coding agent in this repository. `CLAUDE.md` imports this file (`@AGENTS.md`); do not duplicate rules there. The personal working contract in `~/.claude/CLAUDE.md` still applies on top.

<!-- BOOTSTRAP_ONLY_START -->
## New repository: run /intake first

`docs/PROJECT.md` is still the template. Run `/intake` before any `/task`, `/plan` or code; it fills the project facts and deletes this section with its markers. `scripts/project_check.py` fails while the intake is completed and this block is still here.
<!-- BOOTSTRAP_ONLY_END -->

## Source of truth

- `docs/PROJECT.md` owns scope, the capability ledger, decisions the agent makes alone, the unattended policy and the gate checks. Read it first. A capability with no ledger row is `absent`; dormant code or an old doc is not a requirement.
- `docs/plans/<slug>.md` owns the current task list. Work from it; update it; never delete tasks.
- Runbooks in `docs/` own setup and operations. Verify against code, scripts and runtime output rather than trusting a stale doc; update the doc when behavior, contracts, setup or operations change.

## Map

Read the owning guide before changing an area; read only the sections you need. `/intake` fills this table.

| Area | Path | Read first |
|---|---|---|
| _unanswered_ | _unanswered_ | _unanswered_ |

## Engineering

- Fix the owning cause, not a symptom in a caller. A cross-layer bug may have a one-file fix; verify affected callers.
- Smallest coherent change with clear ownership. Small duplication beats the wrong shared abstraction. Remove workarounds when their cause is fixed.
- Match investigation to the change: contracts need producer, consumer, serializer and read/write checks; auth and routing need enforcement, guards and state; async work needs retries, idempotency, ordering, cancellation and failure visibility.
- Architecture rules live in checks, not prose: put layering and import boundaries into a check that exits non-zero and reports `path:line [rule] message` — the tool the project already uses for it (an import contract, a dependency linter, a module-boundary rule of the build), or a short script — and list it under gate checks.
- Bulk data (rows, candles, events, series, files — anything whose size grows with the input) is never walked by a per-element loop in an interpreted language: vector and matrix operations of a compiled library first; a path-dependent loop (each step depends on the previous state) goes into a compiled kernel; with the size unknown or near the RAM budget, read in batches or stream and carry the state across batch borders. Money stays exact, in integer minor units. A vectorised rewrite of a loop gets an equivalence test against the plain loop on a small input. Measure time and peak memory at the declared size. Data kept for later and read rarely is stored compressed (Parquet with zstd; text, CSV and logs under zstd or gzip), and the raw copy goes only after the compressed one was read back. Python specifics: `bulk-data-check/reference.md` among the harness skills (`~/.claude/skills/`).
- State and messages: every store has a storage class chosen by the access pattern and recorded as a decision (relational database — source of truth; cache — recomputable, may be lost; queue — work handed over once; replayable log — consumers re-read). Every queue or log message and every retried external write carries an idempotency key, generated once per business operation and enforced by the consumer. A service with a production target (`docs/PROJECT.md` §11) also owes a connection budget, `/metrics`, a trust boundary and the minimum — monitoring, backups with a tested restore, migrations, a way to add a second instance. `/prod-check` checks it; specifics: `prod-check/reference.md` among the harness skills (`~/.claude/skills/`).
- Reproducible bug → failing regression test first, then the fix, then the original reproduction again.
- What owes a test is set by the row `Test coverage level` in `docs/PROJECT.md` §6 (`critical` without the row). At `critical`: a behaviour change in critical code — money, access rights, data that can be lost or corrupted, the project's own non-trivial logic — and every fixed bug. At `standard` and `release`: every behaviour change. The test is seen failing before the change. At `standard` and `release` coverage may not fall: the floor in `.coverage-gate.json` rises by itself and is lowered only as a recorded decision. A test that guards critical code is shown red once: break the code in a scratch copy and keep the red output.
- Few tests: one per behaviour, through the public entry point. Search the existing tests first and extend the one that already exercises the behaviour; a second test for it is a duplicate. No stub: a test that asserts only a mock's call, "did not raise" or a constant, or stays green when the code is broken. The plan's task line decides whether a task has a test.

## Validation

- A check passes only when the behavior is correct and the command exits 0. Report failed or unavailable checks plainly; a task with broken primary behavior is not done.
- Run the baseline once before the first edit to separate pre-existing failures from new ones; record it in the plan's `## Log`. Measure each gate command then: `cc-pertask record --plan <plan> -- <command>`.
- Narrowest stable check per change: before a task that changed logic is marked `[x]`, its verify command and the unit tests of the touched module (`docs/PROJECT.md` §6, the row `Unit tests of one module`), plus linters and type checks on the changed files — nothing wider. The gate set (the fast tier whole, integration included) runs at the baseline, when the plan closes and before a push or a deploy, through `cc-pertask record`; `cc-pertask status --plan <plan>` exits 0 only when each has run on the tree as it is. Broad regression beyond that only for cross-cutting changes or release.
- End-to-end tests only for the minimal product-critical path; assert outcomes (persisted data, navigation), never wording or layout.
- Tests that use an external stateful resource (a database, a queue, a bucket):
  - a shared "world" built once is reached by read-only tests through a read-only connection (PostgreSQL: `SET default_transaction_read_only = on`, or a role with `SELECT` only), so a test that starts writing fails at once instead of poisoning the tests after it;
  - a fast world builder that bypasses the product's service layer (one SQL function, a bulk `INSERT … RETURNING`) has an equivalence test in the full tier: the world built both ways, table snapshots compared; at least one test per entity still goes through the service layer;
  - a resource named after a process (`test_<pid>_…`) has a sweeper that drops the ones whose process is gone, and the full tier declares a `leftover=` count for it;
  - parallel workers each get their own resource, and the distribution keeps a module on one worker when the resource is per module (pytest-xdist: `--dist loadfile` or `loadscope`, not `load`);
  - fewer calls per test before more workers: build what read-only tests share once, batch independent calls; the number of workers comes from measured peak memory, not from the number of cores.

## Git and workspace

- Inspect `git status --short --branch` and `git remote -v` before any git operation. Work on the branch the plan names; never switch mid-run. Stage by path, never `git add -A` (submodule pointers, marker files).
- Never `git stash`, `reset --hard`, `clean`, or `checkout -- .` to make progress. If uncommitted user changes block you, stop that task with `[!] BLOCKED` and continue with others.
- Commit per finished task when `docs/PROJECT.md` says so; message `T##: <what changed>`. Never push unless asked.
- Leftovers: what a session creates that is not product source (one-off scripts, downloads, generated data, virtual environments, saved outputs) goes under `.claude/scratch/<plan slug>/`, never the repo root; what must live elsewhere gets a line in the plan's `## Leftovers` when it is created (`- <path> — delete|keep|evidence`). At the plan's close `cc-cleanup --plan <plan>` removes the scratch and the `delete` entries; what you did not create is reported (`cc-cleanup --report`), never deleted.
- Never stop or kill processes to free a port; use another port.
- Parallel copies of this repository (worktrees of parallel workers, a night run beside a day session) share nothing mutable. Derive every local resource from the copy's path: ports, Compose project names, test database names, temporary directories, local buckets. A test database name ends in `_test` and a test refuses to run against any other; tearing down a database another copy may be using is never done.
- Secrets, tokens, cookies, customer data and raw `.env` values never appear in logs, tests, fixtures or replies. Never weaken auth, validation, rate limits or auditability to pass a check.
- Generated files change through their generator (schema → migration), never by hand.

## Reporting

- What changed, why, which checks ran with their results, remaining risk or blocked items, suggested commit message. No headings for their own sake, no restating the task.
