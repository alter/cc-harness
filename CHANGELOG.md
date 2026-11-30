# Changelog

One entry per `stable-*` tag, newest first. The reasons and the evidence behind each entry are in the plan under `docs/plans/` named in it.

## stable-2026-11-30 — computation over bulk data: vectorised, compiled, streamed, measured

Plan: `docs/plans/bulk-data.md`.

### Added
- A rule for code that computes over bulk data — rows, candles, events, series, files whose size grows with the input — in the contract (`## Code`) and the template `AGENTS.md`: no per-element loop in an interpreted language; vector and matrix operations of a compiled library first; a loop that cannot be vectorised because each step depends on the previous state (a trailing stop, an open position) goes into a compiled kernel; with the size unknown or near the RAM budget, read in batches or stream and carry the state across batch borders; money stays exact, in integer minor units; a vectorised rewrite of a loop gets an equivalence test against the plain loop; time and peak memory are measured at the stated size. Python names (numpy, pandas, polars, pyarrow, numba) appear in the contract as examples only; `/plan`, `/run-task` and `/run` carry the principle without them.
- `/plan` asks the largest input and the RAM budget for a task that computes over bulk data, unless `docs/PROJECT.md` or the task states them, and writes a measured run at that size into the task's verify. `/run-task` appends time and peak memory to the task's Log line.
- `/bulk-data-check [diff | <path> | project]` with the `bulk-checker` agent (Sonnet, read-only), on the pattern of `/pgsql-slow-queries`: per-element interpreted loops over bulk data, full loads of an input that may not fit, state lost at batch borders. Severity follows the declared size: BLOCK for a full load over the budget or a per-element loop over a declared bulk input, PLAUSIBLE when no size is declared. A loop inside a compiled kernel is never a finding. It runs beside the reviewer in `/run`'s review loop when a diff touches data code, and at night when Python code imports numpy, pandas, polars, pyarrow, numba or duckdb outside `.venv`, `venv` and `site-packages` (`CC_NIGHT_BULK=0` turns it off).
- `skills/bulk-data-check/reference.md`: 44 items for numpy 2.5, pandas 3.1, pyarrow 26, numba 0.68 and polars 2.2, each with its URL, retrieved 2026-11-30.
- Agent cases `bulk-checker` (planted `iterrows` loop and whole-file `read_csv` against a declared 20M-row, 512 MB job; decoys: an `@njit` kernel and `rolling`) and `bulk-default` (the main agent asked for trailing-stop exits over a Parquet candle file stated as 20,000,000 rows in 384 MB; the judge generates the file, compares with a whole-file reference and holds peak memory and time). `bulk-default` needs `BULK_PY`, a Python with numpy, pandas, pyarrow and numba; the recipe is in the `agenttest.sh` row of `README.md`.

### Evidence
- `./selftest.sh`: 674 checks at the start, 719 at the end, none red, every one of the 674 still green; a trial install 736, the live install 737. 45 new: 40 reference checks of the rules — 36 seen red before the texts were written, `rules-bulk-agents-measure` red on the template as it stood at the start (`time and peak memory` absent there), the three `rules-bulk-neutral-*` red on a scratch copy with a library name added to `/plan`, `/run-task` and `/run`; 3 night checks — `night-runs-bulk` seen red before the trigger, `night-skips-bulk` and `night-bulk-off` seen red on scratch copies without the `.venv` exclusion and without the switch; the reference loop's two checks for the new file.
- The `bulk-default` judge, before any paid run, on four hand-written implementations at 20,000,003 rows: pandas per-row `.iat` loop red (time limit 16.8 s; it takes about 40 s per million rows), whole `read_parquet` red (1045 MB), state reset at batch borders red (exits differ), streamed reader with a numba kernel green (1.5 s, 298 MB). The `bulk-checker` judge: red on a report that misses a defect, on one that marks a decoy CONFIRMED and on one that leaves the loop only PLAUSIBLE.
- One live run each: `bulk-checker` reported both planted defects as BLOCK CONFIRMED with the declared size and left the decoys alone; `bulk-default`, under the installed contract, streamed the file in batches through a numba kernel with the position carried across batches, measured it at 20M rows itself, and passed at 1.21 s and 218 MB with the exact reference result.

### Not covered
- A tight Python loop over plain lists ran the live case's 20,000,003 rows in 3.8 s at 202 MB on Python 3.14 — inside both limits — so the live case does not catch that shape; `bulk-checker` reports it by reading. The live case catches by outcome the shapes that cost minutes or gigabytes: pandas per-row access, full loads, lost border state.
- One run per case; a model's behaviour is not deterministic. `/plan`'s question and `/run-task`'s measurement are checked by reference, not by a live `/plan` or `/run`.
- The reference covers Python only. `/intake` and the template `docs/PROJECT.md` do not ask the size; `/plan` asks it per plan.

## stable-2026-11-22-2 — the test coverage level is the project's choice, smallest by default

Plan: `docs/plans/lean.md`.

### Changed
- How much is tested is no longer one unconditional rule. `docs/PROJECT.md` §6 carries the row `Test coverage level` with three values. `critical`, the default and what applies when the row or the file is absent: a test for a behaviour change in critical code — money, access rights, data that can be lost or corrupted, the project's own non-trivial logic — and for every fixed bug; nothing for a call into a ready SDK, wiring or layout; no coverage ratchet. `standard`: a test for every behaviour change, the ratchet at `T00` and at the plan's close. `release`: as `standard`, plus what `/test` covers by an agreed list, the ratchet with every task's gate checks. Measured on seven projects before the change (labels A–G): writing tests took about as long as writing product code in three of them (C 21.8 against 23.4 minutes, E 1.2 against 1.4, G 6.8 against 4.2; B is left out, its tests are probe scripts), while, as the reports print them, showing a test red first took at most 1.7% of active time in five of the six projects that measured it (5.9% in the sixth) and reverse control at most 1.1% in all six. So the smallest level drops the test for non-critical code and the ratchet and keeps both cheap steps for the tests that are written.
- **In force on install, for every project without the row.** A project that should keep a test for every change needs `standard` or `release` in the row: `/intake refresh` asks, or the row is added by hand.
- `/intake` asks the level, `critical` first and marked recommended, with the reason in the question; coverage mechanics are asked only at `standard` and `release`. `/intake refresh` asks when an existing `PROJECT.md` has no row.
- `/plan` decides per task and fixes it in the task line: the test, or `no test (critical level: <reason>)`. `/run-task` follows the line and, when the code proves critical, writes the test without asking. The ratchet command is written into verify lines only at `release`.
- `/test` called by hand reads the code and the existing tests, proposes what to cover and whether to raise the level, and writes only after agreement; inside a running plan it asks nothing. It no longer creates `.coverage-gate.json` at `critical`.
- Task trees: `format2.py` requires the reverse-control VERIFY item at `standard` and `release` only (an unknown value is read as `standard`); an item that names reverse control without a mutation and a test stays an error at every level. `/task` writes the item at `critical` for a task with critical code, and offers a tree whose `format2.py` differs from the template the one-file upgrade with a `DECISIONS.md` entry. `/verify-task` and the verifier fail critical code changed without a test and do not report glue without one.
- The template row `Ratchet per task or per plan` is gone: the level decides it.

### Added
- `scripts/project_check.py` reports a level value outside the three.
- Agent case `lean-default`: a money function and a JSON-writing function in a repository without `docs/PROJECT.md`.

### Evidence
- `./selftest.sh`: 634 checks at the start, 674 at the end, none red, every one of the 634 still green; a trial install 691, the live install 692. 40 new: 6 for the validator by level (three seen red before the change, the other three red on a mutated scratch copy), 3 for the row check, 31 reference checks of the rules, all seen red before the texts changed.
- One live run of `lean-default` under the installed contract: the report names `critical` and where it follows from, the money function got a test seen red and a reverse control, the JSON writer got none.

### Not covered
- One live case, run once; a model's behaviour is not deterministic. The `/intake` and `/test` interviews and `/plan`'s per-task decision are checked by reference, not by a live run.
- An existing task tree keeps its validator and its own documents until the owner accepts the upgrade `/task` offers.
- In a project whose `PROJECT.md` already lists the ratchet command and has no row, the command is left out by the rule in `/plan` and `/run-task`, not by code: `scripts/coverage_gate.py` is unchanged.
- No target for the ratio of test time to development time.

## stable-2026-11-22 — gate checks held to a time limit; a timing report for every plan

Plan: `docs/plans/test-run-budget.md`.

### Changed
- Gate checks before a task mark are held to a measured time limit. In the timing reports of nine projects running checks cost 2–40× the writing of the code, mostly a whole suite repeated before every `[x]`. `cc-pertask record` at `T00` runs each gate command once and stores its time; before a mark `cc-pertask run` executes the cheapest commands whose times add up to the limit — 30 s, the row `Per-task limit for gate checks, seconds` of `docs/PROJECT.md`, or `--limit` — and prints `SKIPPED (per-plan)` for the rest without running them. A skipped check has not passed: it runs before a push or a deploy and when the plan closes, and `cc-pertask status` exits non-zero while one is owed. The tests of the touched files still run before every mark. The contract, the project template, `/plan`, `/run`, `/run-task`, `/task`, `/intake` and `/test` carry the rule; the sentence that copied the fast tier into every verify line is gone.
- A plan or a task made only of changes without logic (copy, labels, styles, templates, docs, config values) has no task, VERIFY item or acceptance criterion that runs the gate set, e2e, integration or a local CI run, under any name. In one project an edit of legal text ran e2e, integration and a tool suite, twice, under a task named "checks before sending" that the plan itself had added. The owner asking for such a run in the interview is still a decision of theirs.

### Added
- `cc-sessiontime --plan <plan>`: reads the transcripts of the plan's window (the first to the last commit of the plan file, or `--from`/`--to`, `--to now`) and prints where the time went — product code, test code, runs, records, docs, reading, for the main session and for agents — with runs per task, the unclassified share and its ten longest commands, and one `timing:` line. `/run` appends that line to `## Log` when a plan closes. It is a report, never a gate, and there is no target number yet: when it cannot measure it says why and exits 0. Paths and runner commands come from `docs/PROJECT.md` §6 (new rows `Product code paths`, `Test paths`) or from flags. It replaces seven per-project scripts that had diverged.
- `docs/tech/claude-code-transcripts@2.1.330.md`: the transcript format as the tool reads it, 55 items, each with a URL or the local evidence.

### Fixed
- `uninstall.sh` took `$HOME/bin` whatever the target, while `install.sh` uses `<target>/bin` for a target other than `~/.claude`: uninstalling a trial removed the live `cc-night` and `cc-fullrun`. It happened during this plan; both were restored from the last backup, byte-identical. The script now uses the target's directory, with two checks run under a substitute `HOME`.
- `selftest.sh` reported nothing when a unit-test module failed to load; the run now has to end `OK`.

### Evidence
- `./selftest.sh`: 514 checks at the start, 634 at the end, none red, every one of the 514 still green; a trial install 654, the live install 655. 120 new: 30 for `cc-pertask`, 64 for `cc-sessiontime`, 24 reference checks of the rules, 2 for `uninstall.sh`. All but one were seen red first; the one that was not checks items + idle = span through the command and had nothing to check against the stubs, the same sum is covered by a test that was red.
- The timing fixtures are synthetic and their expected seconds were worked out by hand. On real transcripts of this repository three independent facts agree: items + idle − span is 0.000 s for every transcript; a resumed agent whose two notices record 370.6 s and 22.3 s is counted 392.4 s, where first-to-last of its file is 598.7 s; every commit of a plan file falls inside the `git commit` call of the transcript, within 3.5 s of its start.

### Not covered
- The new rules in the contract and the skills are checked by reference (the command is named, the retired sentence is gone), not by a live `/plan` or `/run` on a project.
- Which code gets a test, the coverage ratchet and `/test` proposing a list before writing are a second plan (`lean`).
- Timing: a background run that overlaps other work is credited only with the time when nothing else was happening in that session; work done before the first commit of the plan file is outside the default window; sessions started under `.claude/scratch/` are left out as nested runs; without the two path rows a file outside the default test patterns counts as product code.

## stable-2026-11-14-3 — stop-guard waits for background commands and monitors

Plan: `docs/plans/stop-guard-background-tasks.md`.

### Fixed
- `stable-2026-11-14-2` let a session wait for a background agent but not for a background command or a `Monitor`. In one game repository the model started its probe chain with `run_in_background` and a `Monitor` on it, `stop-guard` blocked each following turn end, and the model went back to polling the output file in a `sleep` loop. `stop-guard` now stays quiet while a background command of the session has no completion notice and `lsof` finds its output file held open (the file's age says nothing: a command that writes to its own log leaves it empty), or while a `Monitor` has no completion notice and is inside its `expires in` window. A monitor's event notices carry no `<status>` and do not end it. Without `lsof` the command rule never releases.

## stable-2026-11-14-2 — stop-guard waits for background agents and for catnap

Plan: `docs/plans/stop-guard-releases.md`.

### Fixed
- A coordinator that handed the plan to a background agent was blocked on every turn end, and answered by polling: in one session 4 blocks between 13:57 and 14:06, each followed by a 600 s `until … sleep` loop waiting for the agent. `stop-guard` now reads the session's `transcript_path` and stays quiet while an agent of the session with `requestShape: background` is not `finished` and its transcript changed within `CC_STOP_GUARD_AGENT_IDLE` minutes (15); a finished, foreground or idle agent does not hold it.
- A catnap compaction raced the hook: `[catnap] Compacting now` at 14:20:40.875 was followed by a `stop-guard` block recorded at 14:20:41.902. catnap queued the compaction at 14:20:40.761 but writes its pending flag in its own tick (here 14:20:41.377), not when `compact_now` returns, so the Stop hook can run before the flag exists. It now also stays quiet when the latest of the tool calls and compaction boundaries in the transcript's tail is `mcp__catnap__compact_now`; a later tool call or a compaction boundary ends that.

## stable-2026-11-14 — stop-guard counts tasks and leaves finished plans alone

Plan: `docs/plans/plan-pick-and-integrity.md`.

### Fixed
- `stop-guard` and `session-start` counted every `- [ ]`, acceptance criteria included: a plan with all tasks done but an open HUMAN criterion kept blocking, and "Next" named `AC1 …` instead of the next task. Only task lines (`- [ ] T…`, `- [!] T…`) are counted and named now.
- A plan finished long ago and left `status: running` was taken by both hooks before any other, because it came first in the glob. In a session that had only a draft plan, `stop-guard` ran `integrity-check` against that plan's base: in one game repository 285 commits and 867 changed paths, 2 min 14 s, far past the 20 s hook timeout, ending in a block about a file of another plan. Both hooks now pick through `hooks/plan-pick.sh`: the first running plan with an open task, else a running plan with no open task touched in the last `CC_STOP_GUARD_FRESH` minutes (120).
- `integrity-check` read binary files as text: 562 of the 867 paths there were binary. It skips files with a NUL byte in their first 8000 bytes (3.6 s on the same diff, same finding) and stops after `CC_INTEGRITY_SECONDS` (15) without blocking, naming how many paths it did not check.
- `/run` finished a plan only when no `- [ ]` remained, which an open HUMAN acceptance line never allows. It finishes when no task line is open and lists the HUMAN lines for the owner.

## stable-2026-11-13 — no pipe into `grep -q` under pipefail

Plan: `docs/plans/pipefail-grep-q.md`.

### Fixed
- `stop-guard` reported "acceptance criteria or verify commands changed" on an unchanged plan, now and then. Under `set -o pipefail`, `printf … | grep -q` returns 141 when `grep` finds the match and exits while `printf` is still writing: the writer gets SIGPIPE and the pipeline reports failure although `grep` returned 0. Measured on the installed hook: 3 false blocks in 600 rounds on an unchanged plan, `PIPESTATUS` `141 0` once in 10 800 comparisons; 0 in 2000 with the fix. A false finding also reset the "plan not advancing" count, because the reason is part of its key.
- The same race in the other direction: `NEED_HUMAN` on line 1 of a 2001-line message was missed 283 times in 5000, so the escape hatch kept blocking; a running plan with a long line in its first 8 could be missed by `stop-guard` and `session-start`; `subagent-evidence` could refuse a report whose path, `COMMAND:`, `PASS` or `NOT DONE` was there.
- Every such test now reads a here-string, or process substitution where empty input must stay "no line" (`read-guard` with no `file` binary). With 100 KiB of input after the match the race is deterministic, which is what the new selftest cases use.

### Added
- Selftest `no-pipe-grep-q`: no `*.sh` that sets `pipefail` pipes into `grep -q`; selftest's own checks follow the rule.

## stable-2026-11-12-2 — /plan no longer traps its own window

### Fixed
- `/plan` "clean window" left the plan `running`, so `stop-guard` blocked the planning window before `/clear`. The plan now stays `draft`; `/run` sets `running`, also when given a path.

## stable-2026-11-12 — subagents hand back a report at the turn limit

Plan: `docs/plans/subagent-limit-handback.md`. Checked live on Claude Code 2.1.322; evidence in `docs/tech/claude-code-subagent-turns@2.1.322.md`.

A subagent that ran into its `maxTurns` used to be cut with no wrap-up turn, and its parent got "It was still calling tools and had produced no report". Now the agent's last two turns are kept for the report.

### Added
- `hooks/turn-guard.sh`, registered on `SubagentStart`, `PreToolUse` and `PostToolUse` for every tool. For a subagent whose definition has `maxTurns` it counts the turns of the current run from the subagent's transcript, names the limit at the start, adds a `TURN LIMIT` note after turn `maxTurns-2`, and on turns `maxTurns-1` and `maxTurns` refuses every tool call except `SubagentHandback`. It is silent for the main session, for agents with no definition, no `maxTurns` or a `maxTurns` of 2 or less; it never answers `allow`, has no `onFailure`, and is switched off by `CC_DISABLED_HOOKS=turn-guard`.
- `hooks/agent-def.sh`: the lookup of an agent's frontmatter (`<cwd>/.claude/agents`, then the config directory), shared by `turn-guard.sh` and `guard-subagent.sh`.
- `CLAUDE.md`, "Cost hygiene": what the coordinator does with a subagent that stopped at its turn limit without a report — resume once with a fixed ask, never claim the limit was lifted, split the task after a second cut.
- `docs/tech/claude-code-subagent-turns@2.1.322.md`: how turns, the cut-off, the hand-back channel and the subagent hooks behave on 2.1.322, each line with its evidence.
- `docs/upgrade-2.1.322.md`: the audit of the harness against Claude Code 2.1.322. Only the subagent turn limit is acted on here; the rest is open.
- `selftest.sh`: 36 new checks, among them `turn-guard-*`, `agent-def-shared`, `subagent-evidence-forced` and `install-rerun-no-dup`; 477 on the checkout.
- `CHANGELOG.md`.

### Changed
- Turn limits: `reviewer` 12 → 40, `scout` 6 → 10, `Explore` 6 → 10, `test-runner` 8 → 12, `researcher` 12 → 20. Two turns of every limit are now kept for the report.
- `hooks/subagent-evidence.sh` does not send back a report that `turn-guard` forced.
- `hooks/guard-subagent.sh` reads agent definitions through `hooks/agent-def.sh`; its behaviour is the same.
- `README.md`, `HARNESS.md`, `BEHAVIOR.md`, `INSTALL.md` describe the hook, the limits and why a refusal in `PreToolUse` rather than `SubagentStop` or a warning alone.

### Upgrading
`./install.sh`, then `./selftest.sh ~/.claude`. The previous configuration is backed up to `~/.claude-backup/<timestamp>`; `./uninstall.sh <backup> ~/.claude` rolls back.

### Known limits
- An agent that ignores the refusal and repeats the call is still cut.
- The definition is looked up by the working directory of the call, so a subagent in a worktree without the project's `.claude/agents` gets the definition from the config directory, or no limit.

## Earlier

- `stable-2026-11-02` — harness upgraded to Claude Code 2.1.316: `docs/plans/cc-2.1.316-upgrade.md`, `docs/upgrade-2.1.316.md`.
- `stable-2026-10-05` — stable main before `docs/plans/harness-expansion.md`.
