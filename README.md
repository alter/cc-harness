# A personal Claude Code harness: ask once, finish the plan, diagnose instead of guessing

Not tied to any project. Everything lives in `~/.claude/`; a project only gets `docs/plans/`.
Every mechanism here was verified against the Claude Code 2.1.272 binary and re-checked on 2.1.316 (`docs/upgrade-2.1.316.md`).

## Install

```bash
./selftest.sh                       # ~490 checks on the checkout, installs nothing
./install.sh ~/.claude-harness-test # trial copy; CLAUDE_CONFIG_DIR=~/.claude-harness-test claude
./install.sh                        # into ~/.claude: backup → files → settings.json merge → checks
./selftest.sh ~/.claude             # the same checks against what is now installed
./uninstall.sh ~/.claude-backup/<stamp>   # rollback
```

`INSTALL.md` has the full procedure: backup, offline checks, a live run in a sandbox, and what can go wrong. Needs `jq`. Notifications go through `osascript` (macOS) or `notify-send`.

## Four requirements → four mechanisms

### 1. Every question before the work, none in the middle

`/plan <task>` is a skill with a fixed order:

1. Reconnaissance through the `scout` subagent; stack versions read off the machine.
2. **All** questions through `AskUserQuestion`, up to 4 per call, several calls back to back — but all of them now. Nothing that the repository can answer is ever asked.
3. Writes `docs/plans/<slug>.md`: goal, acceptance criteria with the commands that prove them, decisions from the interview, assumptions, boundaries, and hour-sized tasks each with its verify command.
4. One final question: "start now" / "I will edit the file first".

After that there are no questions, by the contract in `~/.claude/CLAUDE.md`: at a fork the model picks the option consistent with the plan's decisions, records it under `## Assumptions`, and moves on.

### 2. Do not stop until the plan is closed

Three layers, cheapest first:

- **The contract** (`CLAUDE.md` + the `/run` skill): never end a turn while a `- [ ]` remains; mark `[x]` only after the verify command passes; `[!] BLOCKED` is allowed in exactly three cases.
- **`hooks/stop-guard.sh`** (`Stop` event): while a plan with `status: running` still has an open task line (`- [ ] T…`), it answers `{"decision":"block","reason":"…next task…"}` and Claude Code sends the model back to work. That is the documented Stop-hook contract. Exits: the literal `NEED_HUMAN` in the last message, the file `.claude/plan-pause`, the `CC_STOP_GUARD_CAP` ceiling (300 continuations per session), and — the one that matters in practice — **a plan that stops advancing**: if the open-task count is unchanged across `CC_STOP_GUARD_STALL` blocks (3), the turn is released and a notification says the plan is not moving. Every exit notifies. Two more releases are silent, read from the session's `transcript_path`: a catnap compaction just asked for (the latest of the tool calls and compaction boundaries in the transcript's tail is `mcp__catnap__compact_now`, so the turn is not blocked before catnap writes its pending flag), and a background agent still working (an agent of this session with `requestShape: background`, not `finished`, whose transcript changed within `CC_STOP_GUARD_AGENT_IDLE` minutes, 15), a background command still running (started with `run_in_background` or moved to the background on timeout, no terminal `<task-notification>` for its id, and `lsof` finds its output file held open) or a `Monitor` still armed (no terminal notification, inside its `expires in` window) — the session is waiting for that task's notification, and blocking it only makes it poll. The plan is chosen by `hooks/plan-pick.sh`: the first running plan with an open task line (`- [ ] T…`; acceptance lines are not tasks), else a running plan with no open task that was touched in the last `CC_STOP_GUARD_FRESH` minutes (120); an older finished plan left `running` is ignored.
  Claude Code has its own ceiling on *consecutive* blocks, `CLAUDE_CODE_STOP_HOOK_BLOCK_CAP`, and its default is **8** — since every finished task is one more block, a plan longer than eight tasks would be cut off with "a hook blocked the turn from ending 9 consecutive times". This harness sets it to 400, above its own 300, so the harness's own limits are the ones that fire.
- **`/goal`** (built-in; you type it yourself before leaving): `/goal all tasks in docs/plans/x.md are [x] or [!]`. Internally it is also a Stop hook, but with retries on API failures (1, 5, 15 minutes) and it waits out a usage-limit reset. Belt over braces.

`autoContinueAtUsageLimit: true` — on hitting the limit the session waits for the reset and continues by itself. If that gets in the way during the day, start with `--settings '{"autoContinueAtUsageLimit":false}'`.

Overnight run: `cc-night docs/plans/<slug>.md` sets the plan to `running`, clears the pause file and starts `claude --dangerously-skip-permissions --effort high "/run …"`. That flag belongs in a sandbox only — **never** on a machine holding production credentials.

Stopping an overnight run: `touch .claude/plan-pause`, or `status: paused` in the plan file.

**Execution model: one long session for the whole plan.** The model is set to `sonnet[1m]` (Sonnet 5.5 since 2.1.284; `opus` is Opus 5.5 since 2.1.280, `haiku` Haiku 5.5 since 2.1.293) for exactly this reason — the `[1m]` suffix asks for the 1M-context variant; without it the window is 200k and a long plan compacts early. Drop the suffix if 1M is not enabled for your account. A deliberate choice — the model's context (up to 1M) holds the *why* of earlier tasks, so the next task does not start from a cold start. The price is a larger context resent on every turn; that is paid down by the hooks (`compress-output`, `read-guard`), by the rule "noise goes to a subagent" (`scout`, `test-runner`, `researcher`), and by a 1-hour prompt cache. Compaction is catnap's (`catnap@lippinc`, installed by `install.sh`): it asks for a handoff at a clean break instead of cutting mid-task, Claude Code's auto-compact stays on as its backstop, and `session-start` puts the plan back into context afterwards. `stop-guard` stays quiet while catnap has a compaction queued.

**Models by role.** Code is written on Sonnet (`model: sonnet[1m]`, workers, test-runner, verifier). Architecture is Opus: `/plan` carries `model: opus` for its turn, the `Plan` agent is Opus, and so are `reviewer`, `attacker` and `test-auditor`. The advisor is Opus (`advisorModel`). Recon (`scout`, `Explore`) is Haiku.

**Checks sized to the change.** A change to copy, labels, styles, templates or docs runs the narrow check for that file and nothing else. A task that changed logic runs, before its `[x]`, its verify command and the unit tests of the touched module, plus the linters and type checks on the changed files — nothing wider. The gate set (the fast tier whole, its integration tests included) runs at `T00`, when the plan closes and before a push or a deploy; `cc-pertask` is its ledger: a gate command is owed while the tree differs from the one it last ran on, and a green run on an unchanged tree is not repeated. Tests are few on purpose: one per behaviour, an existing test extended instead of a second one written, no stubs. A plan made only of changes without logic carries no task that runs heavy suites. The full suite runs only when a plan that changed logic closes or at a `gate:yes` milestone. The reason is a measurement of nine projects (2026-11-22): writing tests cost about as much as writing product code (0.1–1.6×), running checks cost 2–40× of it, and the cost followed the duration of what ran before each mark. `/verify-task` is yours: `/run` lists the finished tasks ready for it, and the skill cannot be invoked by the model (`disable-model-invocation`).

**Leftovers.** What a session creates that is not product source goes under `.claude/scratch/<plan slug>/`; what must live elsewhere gets a line in the plan's `## Leftovers` with its fate (`delete`, `keep`, `evidence`). When the plan closes, `/run` calls `cc-cleanup --plan <plan> --report`, which removes the scratch and the `delete` entries and leaves the evidence the acceptance criteria name; what nobody declared is reported with sizes and left to the owner. Data kept for later is stored compressed and read back before the raw copy goes; the report lists large files that are not. The age-based collector (`worktree-gc.py`) stays as the net under it.

Fallback: `/run <plan> delegate` — the main session is a coordinator: it hands tasks to the `worker` subagent, runs each task's `verify:` itself (a worker's "done" is a claim), and runs the parts of a split task in parallel git worktrees, merging them one by one. Every worker is a cold start (10–20k tokens of cache write) with no memory of earlier tasks.

Measured 2026-10-05, Sonnet 5.5, one run each, `claude -p --output-format json`:

| Plan | One session | Delegate |
|---|---|---|
| 3 small coupled tasks (one module) | $0.22, 39 s | $0.59, 104 s (sequential workers) |
| a split task: contract, 2 parallel parts in one file, assembly | $0.14, 30 s | $0.63, 71 s (parallel worktrees) |

On small work the cold starts dominate even when parts run in parallel, so one session stays the default. Delegate earns its price where the plan outgrows one context, or where the parts are large enough that running them side by side saves more than the cold starts cost.

### 3. Tests: the only thing that notices a fix breaking something else

An agent edits all night; nobody is watching which of yesterday's behaviours it traded away for today's
fix. Prose cannot catch that. Three mechanisms do:

- **A test where it pays, seen red first.** How much is tested is the project's choice, the row
  `Test coverage level` in `docs/PROJECT.md` §6, and `/intake` offers the smallest level first. `critical`,
  the default: a test for a behaviour change in critical code — money, access rights, data that can be lost
  or corrupted, the project's own non-trivial logic — and none for a call into a ready SDK or for glue.
  `standard`: a test for every behaviour change. `release`: as `standard`, plus what `/test` covers by an
  agreed list. `/plan` decides per task and writes it into the task line; a test that was green the first
  time it ran has proved nothing yet. A fixed bug gets the test that would have caught it, in the same
  task, at every level.
- **`scripts/coverage_gate.py` — a floor that rises and never falls by itself.** It reads the project's
  coverage report (`coverage-py`, `json-summary`, `cobertura`, `lcov`, `go`), compares it with the floor in
  `.coverage-gate.json`, raises the floor when coverage grows, and exits non-zero when it drops by more
  than the tolerance. At `release` it is in the gate set and a plan cannot close while
  coverage is falling; at `standard` it runs at `T00` and when the plan closes; at `critical` it is off.
  Lowering the floor is a decision recorded in `docs/PROJECT.md`, with a date and a reason.
- **`T00` and the finish, compared.** `T00` records which tests were already red and what coverage was,
  before any edit. At the plan's finish the full suite runs again: a test that was green at `T00` and is red
  now is a regression this run caused, and the plan does not close over it.

Why the smallest level is the default. Measured on seven projects before the level existed (labels A–G):
writing tests took about as long as writing product code in three of them (C 21.8 against 23.4 minutes,
E 1.2 against 1.4, G 6.8 against 4.2; project B is left out, its tests are probe scripts), while, as the
reports print them, showing a test red first took at most 1.7% of active time in five of the six projects that measured it and 5.9% in
the sixth, and reverse control at most 1.1% in all six. So `critical` drops the test for non-critical code
and the ratchet, and keeps both cheap steps for the tests that are written. A first version changes fast,
and a test of a ready SDK call guards code that many applications already exercise.

`/test` is how coverage is raised later, on purpose — before a release or by hand: measure first, read the
code and the existing tests, then propose what to cover by risk (money and data, then branchy code, then
every past defect, then contracts, then nothing) and whether to raise the level, and write only after the
owner agrees: red first, then each guard proved by breaking the code in a scratch copy — the reverse
control the task tree demands at `standard` and `release`. It never asserts wording, layout or log text:
those tests fail on honest changes and teach the agent to edit tests instead of code.

The one thing coverage cannot see is a test that executes a line without noticing it is wrong —
`assert fee(100) is not None` covers the line and survives `0.1` becoming `0.2`. A model raising coverage
writes exactly those, because they are the cheapest tests the ratchet accepts. `/test` therefore carries a
**one-off mutation audit** (`mutmut`, `stryker`): run by hand on one module where a silently wrong value is
worse than a crash, it reports which broken versions of the code the suite failed to catch, and each
survivor becomes a task naming the mutation. It is deliberately not a gate check — a full run costs hours —
and the mutation score is never a target: the survivors are the output.

### 4. Diagnosis instead of "let me try again"

- **`hooks/retry-guard.sh`** (`PostToolUse` + `PostToolUseFailure`, matcher `Bash`): counts identical commands that exit non-zero, per session. On the second failure in a row it injects an instruction to switch to `/diagnose`; on the third it forbids the next tool call until `ROOT CAUSE:` and `EVIDENCE:` are written. A success resets the counter.
- **`/diagnose`** — the protocol: reproduce once and save the output to a file → pin versions off the machine → walk the levels (helicopter view, environment, dependencies, logs at a raised level, stack trace bottom-up, state, measurements, a debugger in scratch) → three hypotheses with a refuting experiment → official documentation **for the pinned version**, through `researcher` → unofficial workarounds only after reproducing them in scratch → one advisor call (`/advisor`, Opus) when the evidence is split → one fix, the original reproduction again, a regression test.
- **The advisor**: `advisorModel: "opus"` plus `CLAUDE_CODE_ENABLE_EXPERIMENTAL_ADVISOR_TOOL=1`. The key alone is **not** enough: the binary gates the tool behind the first-party API (a subscription counts), experimental betas, and a server-side flag delivered by GrowthBook — which does not run when telemetry is opted out, so `DISABLE_TELEMETRY` alone is enough to leave the advisor silently off. Without the variable the tool never appears and the model truthfully says it has none. `claude --debug` settles it in one line: `[AdvisorTool] Server-side tool enabled …` or `[AdvisorTool] Skipping advisor - …`. The advisor must also be at least as capable as the main model. It is a server-side tool the main model calls itself, and Claude Code's own prompt tells it to call before substantive work, when stuck, when changing approach, and before declaring the task done. Every call forwards **the whole conversation** to Opus and bills to the separate weekly Opus window, so in one long session the price of a call grows with the session. `advisor-stats.sh` counts the calls and the context they forwarded, from the transcripts; `/usage` shows the Opus window. `CLAUDE_CODE_DISABLE_ADVISOR_TOOL=1` turns it off for a run.

## The plan file

```
---
status: draft | running | paused | done
created: 2026-09-15
---
# Title
## Goal
## Acceptance criteria
- [ ] AC1 … — `command`
## Stack
## Decisions
## Assumptions
## Out of scope
## Tasks
- [ ] T01 … — verify: `command`
- [x] T02 …
- [!] T03 … BLOCKED: reason
## Log
```

The three task states are the only thing the hooks read. Tasks are never deleted, only split.

## What is where

| File | Event / call | Purpose |
|---|---|---|
| `CLAUDE.md` | every session | the working contract: questions, autonomy, debugging, code, cost hygiene |
| `BEHAVIOR.md` | reading | the whole behaviour step by step: startup, interview, plan, execution, guards, diagnosis, overnight |
| `INSTALL.md`, `install.sh`, `selftest.sh`, `uninstall.sh` | by hand | backup, install with a settings merge, ~490 checks, rollback |
| `CHANGELOG.md` | reading | what changed, one entry per `stable-*` tag |
| `skills/intake` | `/intake` | one project-level interview → `docs/PROJECT.md`: capability ledger, "decided by the agent", gate checks, what may run unattended |
| `skills/task` | `/task` | a new task in the `tasks/<phase>/<NN>-<slug>/` tree: `task.txt` (TASK/GOAL/CONTEXT/SCOPE/OUTCOME/VERIFY/ROLE/DEPENDS) + `labels.txt`; `/task init` starts a new tree |
| `skills/plan` | `/plan` | interview → plan; for a task directory, a `PLAN.md` inside it built from `task.txt`; `T00` is the baseline |
| `skills/verify-task` + `agents/verifier.md` | `/verify-task` | independent verification by another context: `VERIFY.md` (verifier line / reproduce from a clean state / reverse control / what was not checked), then `verify:passed\|failed` |
| `skills/run` | `/run` | execution to the end without questions, in one session; `/run … delegate` makes the session a coordinator: `worker` per task, parallel worktrees for split parts, the coordinator re-runs every verify |
| `skills/run-task` | `/run-task <plan> <T##>`, preloaded into `worker` | the procedure for one task: what to read, do, verify, mark and log |
| `skills/test` | `/test` | reads the code and the tests, proposes what to cover by risk, writes after agreement: red first, reverse control by mutation, the ratchet at `standard` and `release`; `prune <TEST-AUDIT.md>` executes a removal list the owner agreed to |
| `skills/diagnose` | `/diagnose` | engineering diagnosis |
| `skills/attack` + `agents/attacker.md` | `/attack <scope> [catalog]` | authorized attack review of the project's own code against OWASP Top 10:2025, LLM Top 10 2025 and ASVS 5.0 (`catalogs.md`, sourced and dated) plus a mandatory minimum; every finding reproduced with inert probes; `ATTACK.md`, `attack:passed\|failed` |
| `skills/bulk-data-check` + `agents/bulk-checker.md` | `/bulk-data-check [scope]` | read-only check of code over bulk data: per-element interpreted loops over rows or series, full loads of an input larger than the memory budget (BLOCK at a declared size), state lost at batch borders; `reference.md` cites numpy 2.5, pandas 3.1, pyarrow 26, numba 0.68 and polars 2.2 docs for every reason |
| `skills/prod-check` + `agents/prod-checker.md` | `/prod-check [scope]` | read-only readiness check, five questions: a state-changing message or a retried external write without an idempotency key the consumer enforces (BLOCK, asked in any repository), a connection budget that does not fit the declared database limit (BLOCK), `/metrics`, the trust boundary between client and backend, and the minimum — backups, migrations, a second instance; the last four are answered "not applicable" unless `docs/PROJECT.md` §11 names a production target; `reference.md` cites the documentation of the servers, the database, the pooler, the caches, the brokers and the metrics format for every reason |
| `skills/pgsql-slow-queries` + `agents/pg-checker.md` | `/pgsql-slow-queries [scope] [--live]` | read-only check: transactions held open across an API, disk or network wait (BLOCK), queries on columns without an index; `reference.md` cites PostgreSQL 17 docs for every reason |
| `skills/graphify` + `graph-setup.sh` | `/graphify` | builds a local code graph, judges whether it is worth trusting, and only then wires it into `.mcp.json` as a tool for `scout` |
| `hooks/stop-guard.sh` | `Stop` | refuses to stop while tasks are open — unless a background agent, background command or `Monitor` of the session is still working (`CC_STOP_GUARD_AGENT_IDLE` for agents) or a catnap compaction was just asked for — while a frozen acceptance criterion or `verify:` line was changed, or while `integrity-check.py` reports an undeclared shortcut |
| `hooks/plan-pick.sh` | from stop-guard and session-start | picks the plan both hooks act on and counts its open and blocked task lines |
| `hooks/git-guard.py` | `PreToolUse(Bash)` | refuses stash, `reset --hard`, `clean`, discarding checkouts, force pushes, `--no-verify` and `core.hooksPath` spelled directly or through `git -C …`, env prefixes, wrappers, `bash -c` / `sh -c` and `eval` (a command assembled in a variable is not parsed), plus the prefixes in `PROJECT.md` §5 ` ```deny `; a commit or `gh pr`/`issue` message carrying tool attribution (session trailer, Claude co-author, "Generated with Claude Code") |
| `hooks/integrity-check.py` | from stop-guard and `run-task` | added suppressions (`noqa`, `//nolint`, `#[allow]`, `\|\| true`, `ignore_errors`, skipped tests…), changed lint/test/type configs, deleted tests, a constant assertion added to a test, a lowered coverage floor, a new check not declared in `PROJECT.md` — each undone or declared under `## Assumptions`; binary files are skipped, and the scan stops after `CC_INTEGRITY_SECONDS` (15) without blocking |
| `hooks/retry-guard.sh` | `PostToolUse(Bash)`, `PostToolUseFailure(Bash)` | catches the same failed command being repeated |
| `hooks/notify.sh` | `Notification`, and from stop-guard | desktop notification |
| `hooks/session-start.sh` | `SessionStart` (startup/resume/clear/compact/fork) | re-injects the active plan after compaction, `/clear`, `/resume` |
| `hooks/compress-output.sh` | `PostToolUse(Bash)` | strips ANSI, collapses repeats into `(xN)`, saves long output to `.claude/scratch/`, gives the model head and tail (`updatedToolOutput`) |
| `hooks/read-guard.sh` | `PreToolUse(Read)` | a file over 500 lines without offset/limit is refused: Grep first, then Read a window |
| `hooks/bash-read-guard.py` | `PreToolUse(Bash)` | the same rule for the shell: `cat`/`less`/`head -n 900` on a large file is refused, while a pipe, a redirect or a real window (`tail -5`) passes; reading `.env`, ssh keys or credentials through the shell is refused (templates like `.env.example` pass) |
| `hooks/subagent-evidence.sh` | `SubagentStop` | checks a subagent's report against its transcript: zero tool calls behind "done" sends it back to work |
| `hooks/guard-model-switch.sh` | `PreModelSwitch` | asks before a model switch on a large context |
| `hooks/guard-subagent.sh` | `PreToolUse(Agent\|Task)` | a per-session ceiling on subagent spawns; drops an explicit `model` above the agent's own |
| `hooks/turn-guard.sh` | `SubagentStart`, `PreToolUse`, `PostToolUse` (every tool, subagents only) | counts a subagent's turns in the current run; on the last two of its `maxTurns` refuses every tool call except `SubagentHandback`, so the agent hands back a report instead of being cut with none; names the limit at the start and warns two turns before the end. `hooks/agent-def.sh` is the definition lookup it shares with `guard-subagent`. The limits it works against: reviewer 40, scout and Explore 10, test-runner 12, researcher 20, two of each kept for the report; why a refusal and not a warning alone is in `HARNESS.md` |
| `agents/*` | Agent tool | Plan (Opus, overrides the built-in), Explore and scout on Haiku, test-runner (Sonnet), researcher, reviewer (Opus, directives with reproductions), verifier, worker, attacker (Opus), pg-checker, bulk-checker and prod-checker (Sonnet, read-only) |
| `night.sh` | by hand | the overnight run; refuses a file that is not a plan, a `paused` one, or one with no `- [ ] T##` lines; after `/run`: the full tier (`fullrun.sh`), `/pgsql-slow-queries project` when PostgreSQL is used, `/bulk-data-check project` when Python code imports a data library, `/prod-check project` when `docs/PROJECT.md` names a production target or the code imports a message-queue client, `/attack milestone`, and last the leftovers report (`cleanup.sh --report`) |
| `fullrun.sh` (`cc-fullrun`) + `fullrun/{engine,census,timing}.py` | from night.sh, or by hand | every command of the full tier in `PROJECT.md` §6, never stopping at a failure. Per command (a `#:` line above it): `budget` (stopped with its children → `timeout`), `expect` (exit 0 with nothing to show → `empty`), `shards`/`parallel` (shard 1 alone first; the rest start only after it passed; two failures with one cause stop the rest), `report`/`list` (census: each test exactly once, every listed test ran, shards disjoint → otherwise `dup`), `repeat`+`reason`, `mem` (peak memory of the process group sampled every half second — PSS on Linux, RSS elsewhere; over the budget the command is stopped and reported `mem`, which holds a milestone; the 75%-of-RAM default stops only where PSS is exact, on RSS it is a finding; the machine's lowest available memory during the command is reported too, under 10% is a finding — that is the only view of memory outside the group, such as a database service), `leftover` (a count of databases, temp dirs or containers before and after; growth is a finding). `FULLRUN-<stamp>.md` next to the plan: new red / still red / fixed, census, time against the whole-tier budget and the fast tier at `T00`; `--stop` stops a run whose cause is already fixed |
| `pertask.sh` (`cc-pertask`) + `pertask/{budget,cli,tree}.py` | `T00`, the plan's close, before a push; or by hand | `record` runs a gate command and stores its time, its exit code and a fingerprint of the tracked tree (the plan file, scratch and every `--ignore <path>` left out); on the tree of the command's last green run it prints `FRESH` and does not run (`--force` runs anyway); `status` exits non-zero while a recorded command has not run on the tree as it is now. A failing command's exit code is passed through. `run`, the old per-task limit, is kept for plans already running with it in their frozen verify lines; new plans do not name it. State in `.claude/scratch/pertask/` |
| `sessiontime.sh` (`cc-sessiontime`) + `sessiontime/{journal,intervals,rules,tasks,report,cli}.py` | `/run` when a plan closes, or by hand | `--plan <plan>` reads the transcripts of the plan's window and prints a table of where the time went (product code, test code, runs and the rest; main session and agents), runs per task, the unclassified share with its ten longest commands and one `timing:` line for `## Log`. Paths and runner commands come from `PROJECT.md` §6 or from `--product`, `--tests`, `--runs`. A report, never a gate: when it cannot measure it says why and exits 0 |
| `cleanup.sh` (`cc-cleanup`) + `cleanup/{plan,report,cli}.py` | `/run` when a plan closes, from night.sh, or by hand | `--plan <plan>` deletes what the plan declared as its own: `.claude/scratch/<plan slug>/` and the `delete` entries of the plan's `## Leftovers` (a merged, clean worktree goes through `git worktree remove`); it keeps the scratch files the acceptance criteria name and the `keep` and `evidence` entries, and refuses — with the reason and a non-zero exit — a tracked file, a path outside the repository or reached through a symlink, the repository root, a dirty or unmerged worktree. `--report` deletes nothing: the size of scratch, of every worktree, of the ten largest untracked and ignored paths outside scratch, and the untracked files above `CC_CLEANUP_MIN_MB` that a sample compresses to under half. `--dry-run` shows what `--plan` would delete |
| `skills/test-audit` + `agents/test-auditor.md` | `/test-audit`, every 7 nights, at a milestone, when the run grew | measured review of the suite: why it is slow, what is not needed, how to speed up what stays, what can run in parallel (order and parallel probes from §6); for tests on a database or another stateful resource also isolation between workers, calls per test, world building and a worker count from measured memory; `TEST-AUDIT.md` with a `## Removal list` (test, `delete` or `merge into`, the evidence) for the owner; the audit itself deletes nothing |
| `agenttest.sh` | by hand (costs tokens) | runs an agent or a skill on a fixture repository with a planted defect and judges the report and the repository state; `--self-check` (free) runs in selftest; `bulk-default` needs `BULK_PY`, a Python with the data libraries: `uv venv --python 3.14 .claude/scratch/bulk-data/venv && VIRTUAL_ENV=.claude/scratch/bulk-data/venv uv pip install numpy==2.5.5 pandas==3.1.1 pyarrow==26.0.1 numba==0.68.1`, then `export BULK_PY="$PWD/.claude/scratch/bulk-data/venv/bin/python"` |
| `project-template/tasks/{check,format2,scope_check,tech_check}.py` | `/task`, `/run`, `run-task` | the task tree validator and format 2 (ids, WRITE-SET, DATA, SECURITY sinks, test tiers, splitting), the write-set check of a commit, new dependencies without a `docs/tech/<name>@<version>.md` |
| `project-template/scripts/{project_check,lint_changed}.py` | `/intake`, `/plan`, gate checks | PROJECT.md shape, tiers, fingerprint drift, AGENTS.md budget, `@AGENTS.md` import, dead links; a linter run on changed files only |
| `CLAUDE.md` → "Speaking outside the repository" + `docs/PROJECT.md` §8 | anything leaving the machine | the session drafts, you send; it volunteers nothing about the tooling and denies nothing either — a direct question goes to you |
| `project-template/` | copy into a new repository | `AGENTS.md` (one contract for every agent), `CLAUDE.md` = `@AGENTS.md`, `docs/PROJECT.md`, an example `.claude/rules/*.md` with `paths:`, `scripts/project_check.py`, `scripts/coverage_gate.py` |
| `project-template/tasks/` | `/task init` | the task-tree skeleton: `README.md` (the format), `PROTOCOL.md`, `GOAL.md`, `ROLES.md`, `DECISIONS.md`, and `check.py` — a validator that takes its vocabulary from the tree's own README/ROLES/GOAL and also checks `path:line` references |
| `statusline.sh` | status line | 5h / 7d limits, context, cache (the weekly Opus window is not in the status payload — `/usage` shows it) |
| `advisor-check.sh` | after installing | one `ping` request, then a verdict: `ENABLED — claude-opus-5`, or the exact reason it is off |
| `advisor-stats.sh` | by hand | how often the advisor fired and how much context each call forwarded, read from `~/.claude/projects/*.jsonl` |

## Tuning (environment variables under `settings.json` → `env`)

```
CC_STOP_GUARD_CAP=300     continuations per session, then a notification and a stop
CC_STOP_GUARD_STALL=3     blocks with an unchanged open-task count before the turn is released
CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=400  Claude Code's own consecutive-block ceiling (its default 8 is too low for a plan)
CC_SUBAGENT_BUDGET=240    subagent spawns per session (more at night than by day)
CC_SWITCH_CTX_LIMIT=40000 context size above which /model asks for confirmation
CC_READ_GUARD_LINES=500   file size above which whole-file reads are refused, through Read and through the shell alike
CC_COMPRESS_MIN_LINES=40  output size above which Bash output is compressed
CC_NIGHT_TEST_AUDIT=1     cc-night runs /test-audit when the last TEST-AUDIT.md is 7+ days old or the full run reports fast_doubled/full_over_budget; 0 turns it off
CC_NIGHT_PGSQL=1          cc-night runs /pgsql-slow-queries project when the repository uses PostgreSQL; 0 turns it off
CC_NIGHT_BULK=1           cc-night runs /bulk-data-check project when Python code imports numpy, pandas, polars, pyarrow, numba or duckdb (outside .venv, venv, site-packages); 0 turns it off
CC_NIGHT_PROD=1           cc-night runs /prod-check project when docs/PROJECT.md §11 names a production target or the code imports a message-queue client; 0 turns it off
CC_NIGHT_ATTACK=1         cc-night runs /attack milestone after the full run; 0 turns it off
CC_NIGHT_CLEANUP=1        cc-night ends with cc-cleanup --report: sizes of scratch, worktrees, untracked and ignored paths, compressible files; 0 turns it off
CC_CLEANUP_MIN_MB=50      size above which cc-cleanup --report samples an untracked file and lists it when it would compress to under half
CC_DISABLED_HOOKS=        comma-separated hook ids to switch off for a run, e.g. retry-guard,read-guard (id = script name without extension)
```

## Deliberately absent

- **No hook that "fixes" an error by itself.** A hook hands the model an instruction, never a solution — otherwise it is the same trial-and-error loop, only automated.
- **No built-in Task tools.** On Sonnet 5 / Opus 5 / Fable they are off by default (`CLAUDE_CODE_ENABLE_TODO_TOOLS=1` turns them on) and they live inside the session's context. A plan file on disk survives `/clear`, compaction and a restart — and hooks can read it.
- **No prompt hook on `Stop`.** Claude Code does support prompt hooks on `Stop` and `SubagentStop` (fixed in 2.1.274, judged better since 2.1.294), but each block costs a model call and its verdict is a judgement, not a check. stop-guard stays a deterministic command: zero tokens, zero latency, the same answer every time.
- **Retry-guard only counts identical commands.** The loop "edited the file, ran the same command, failed again" is caught (same command). The loop "edited, a different command failed" is not; the contract in `CLAUDE.md` catches that one.

## Manual moves that no hook covers

- `/compact <what to keep>` — `/compact` takes an argument that steers the summary: `/compact keep plan path, open tasks, decisions, current ROOT CAUSE`.
- `claude -p "<task>"` — for a dozen identical independent chores (fix lint in N files) a batch of one-shot calls is cheaper than one long session, because context does not accumulate. On a subscription, `-p` gets the same 1-hour cache TTL as the main conversation.
- `/rename` before `/clear`, then `/resume` — to come back to the right session by name.

## The task tree

The format is one directory per task, two required files and a validator (`tasks/check.py`). The harness knows it:

- `/task <phase> <what it produces>` — reads `tasks/README.md` (vocabulary, language), asks once for only what the repository cannot answer, writes `task.txt` and `labels.txt`, runs `tasks/check.py`.
- `/plan tasks/<phase>/<NN>-<slug>` — turns `task.txt` into a `PLAN.md` inside the task directory: VERIFY → acceptance criteria, `+` lines → tasks, `−` lines → boundaries, DEPENDS → a check that every dependency is `status:done`.
- `/run` — executes `PLAN.md`; `status:done` only if the OUTCOME artefact exists in the repository, otherwise `in_progress` + `NOTES.md`. Blocking writes `BLOCKED.md` in the tree's format and sets `status:blocked`. It never touches `verify:`.
- `/verify-task <directory>` — another context (`verifier`) writes `VERIFY.md` and sets `verify:`.
- The `stop-guard` and `session-start` hooks see `tasks/**/PLAN.md` exactly as they see `docs/plans/*.md`.

The bundled `tasks/check.py` is generic: phases come from the `phase:` block in `tasks/README.md`, roles from the table in `ROLES.md`, milestones and gates from `GOAL.md`; `VERIFY.md` and `BLOCKED.md` markers are recognised in two languages. On a real tree it finds real discrepancies: a SCOPE with no `−` lines, a `phase:` outside the vocabulary, `status:blocked` without `BLOCKED.md`, `verify:passed` without `VERIFY.md`, a missing DEPENDS section, DEPENDS prose disagreeing with the label, and `path:line` references that drifted after edits.

## Optional: a code graph as a scout tool — `/graphify`

`scout` and `Explore` resolve a symbol with Grep, which searches text. On a large codebase a
symbol whose name is an ordinary English word costs a fortune in tokens and answers badly:
measured on a 600k-line repository, `grep -w Cluster` returned 2,827 lines (~73k tokens) and
`grep assemble` 114 lines (~3.5k tokens) of mostly prose.

A code graph answers the same two questions — *which definition is this* and *who calls it* —
from an AST index. [graphify](https://github.com/Graphify-Labs/graphify) builds one locally with
tree-sitter in seconds and spends no model tokens, and serves it over MCP. On the same repository
the two answers above cost 82 and 39 tokens, with exact `path:line` for every caller and callee.

```bash
pip install graphifyy      # once
/graphify                  # in the project, once
```

`/graphify` runs `graph-setup.sh`, which builds the graph with `graphify extract . --code-only`
and then **judges it before wiring anything**:

| Refusal | Why |
|---|---|
| the repository has submodules | an umbrella repository resolves nearly every cross-repository edge wrongly — measured: 559 of 566 cross-repository edges were false `INFERRED` guesses |
| extraction produced nothing | the parser does not read these languages |
| fewer than 20 nodes | nothing here that a grep cannot answer |
| over 25% `INFERRED` edges | the graph is mostly guessing |
| under 30% of code files reached the graph | the grammar does not really cover this language |

Only on a pass does it add a `graphify` server to `.mcp.json` (merging, never replacing),
add `graphify-out/` to `.gitignore`, and install a git post-commit hook that rebuilds the graph
after every commit — which matters, because `/run-task` commits after each task. Thresholds:
`CC_GRAPH_MIN_NODES`, `CC_GRAPH_MAX_INFERRED`, `CC_GRAPH_MIN_COVERAGE`.

MCP servers start at session start, so the tools do not exist in the session that ran `/graphify`.
Restart `claude`, then check one symbol you already know against `grep -n` before trusting the
rest. `scout` already carries the four graph tools in its `tools:` list; where no graph exists,
those names resolve to nothing and it falls back to Grep. `subagent-evidence` accepts a
`mcp__…graph…__*` call as search evidence, so a scout that answered from the graph is not sent
back for a Grep it did not need.

Do **not** run `graphify install`: it appends to your `CLAUDE.md` and registers its own
`PreToolUse` hooks that inject "MANDATORY: run graphify query" into every Read, Glob, Grep and
Bash call — a per-call tax on a long session, and an instruction `scout` cannot follow, because
`scout` has no Bash. As a tool the model calls it when it helps and ignores it when it does not.

What the graph is not: it answers symbol questions, not "how does this flow work" — keyword
seeding picks the wrong entry points for those. `INFERRED` edges are guesses, and they are the
ones that look most interesting; cross-file guesses like SQLAlchemy's `select()` pointing at an
unrelated local `select()` are normal. Prefer `EXTRACTED`, and treat the rest as a lead. The
post-commit rebuild is detached, so for a few seconds after a commit the graph still describes
the previous one.

## A new repository

```bash
cp -r ~/.claude/project-template/{AGENTS.md,CLAUDE.md,docs,scripts,.claude} .
claude   # -> /intake
```

`/intake` fills in `docs/PROJECT.md`. From then on every `/plan` reads it and stops re-asking about the environment, the checks and the boundaries. The ledger rule: a capability with no row is `absent`; dormant code is not a requirement. A direct request is full authorization — it is recorded in the ledger and never asked about again.

## A repository you are already working in

Nothing has to be migrated. Installing the harness changes how a session behaves; it does not change the
repository until you ask it to.

1. **`/intake`, once.** It reads the repository first and asks only what it could not find out. The result is
   `docs/PROJECT.md`: the capability ledger, what the agent decides on its own, the commands that gate every
   task, and what may run unattended. Every later `/plan` reads it instead of asking you again.
2. **An existing `CLAUDE.md` stays where it is.** The harness never edits a project's own contract. Where the
   two disagree, the more specific file wins — that is, the project's — so a line like "ask before every step"
   will quietly cancel the harness's autonomy. Either fix that line or move the file's content into
   `AGENTS.md` and leave `CLAUDE.md` as `@AGENTS.md`, the way `project-template/` does.
3. **Your existing plans, issues and TODOs are not converted.** Start the next piece of work through `/task`
   and `/plan`; the old ones stay as they are. There is no importer and there should not be one.
4. **Optionally `/graphify`**, if the repository is one component and not an umbrella of submodules.

### What the working day looks like afterwards

The familiar loop — *describe what you want, have a strong model cut it into tasks, let agents run it to the
end while you stay out of it* — is unchanged in shape. What changed is where you spend attention:

| | before | with the harness |
|---|---|---|
| you describe the work | in the chat, once | `/task` — the questions all arrive together, at the start |
| tasks appear | the model invents them mid-run | `/plan` writes them to disk with a verify command each, and `T00` measures the baseline first |
| you review | by reading the run | by reading one file, `PLAN.md`, before anything runs |
| execution | agents, until they decide they are finished | one session to the end; the Stop hook refuses to finish while a `- [ ]` remains |
| a failure | "let me try again" | the second identical failure is caught and turned into `/diagnose` |
| the end | a summary you have to trust | the artefact exists in the repository, or the task is `blocked` with `BLOCKED.md` |

The two places you are still needed are `/intake` and `/task`/`/plan`. After `/run` starts, being asked a
question is a defect, not a feature — send the transcript.

## The first run

0. Once per repository: `/intake`.
1. In the project: `claude` → `/plan <tonight's task>`. Answer the questions. Pick "I will edit the file first" (or "clean window" → `/clear`, `/run`).
2. Read `docs/plans/<slug>.md`. Add, remove, reorder.
3. `cc-night docs/plans/<slug>.md`, then in the session type `/goal all tasks in docs/plans/<slug>.md are [x] or [!]`.
4. In the morning: `## Log`, `## Assumptions`, the `[!]` tasks. Then `/usage` — look at `cron` and `subagent_heavy`.

## License

MIT — see `LICENSE`. Take it, change it to fit, no need to ask. `CLAUDE.md` is one engineer's contract: the rules about Python 3, `# filename.ext` and modular code are the first things to rewrite for your own habits.
