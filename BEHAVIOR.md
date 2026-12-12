# Behaviour — from session start to the end of the night

In one sentence: this harness turns Claude Code into an executor that asks once before the work, runs to the end of the plan in a single session, and cures breakage with a diagnosis instead of a retry. Everything that can be checked mechanically is checked by a hook outside the model's context; everything that cannot is set by the contract in `CLAUDE.md` and by the procedures in the skills.

The layers, bottom to top: **settings** (what the model may do), **hooks** (what it will not be allowed to do, or will be forced to do), **the `CLAUDE.md` contract** (how it behaves), **skills** (the procedure for a specific situation), **subagents** (where the noise goes).

---

## 1. Session start

Every `claude` launch, and also `/resume`, `/clear`, `/fork` and the moment after context compaction:

1. `~/.claude/CLAUDE.md` (the contract, 60 lines) and `<project>/CLAUDE.md` = `@AGENTS.md` (the project's facts) are loaded. Rules in `.claude/rules/<area>.md` with `paths:` load only when the model touches a matching file.
2. The `session-start` hook looks for a plan with `status: running` in `docs/plans/*.md`, `tasks/*/PLAN.md`, `tasks/*/*/PLAN.md`. If it finds one with open tasks, it injects a single line into the context: where the session came from (`Context was just compacted` / `Session resumed` / `Fresh context` / …), the plan's path, how many tasks are open and blocked, the next three tasks, the last two `## Log` lines, and an instruction not to ask questions but to continue under `/run` semantics. If there is no such plan, or `.claude/plan-pause` exists, it stays silent.
3. The status line (`statusline.sh`) shows: the directory, model and effort, context used in %, the 5-hour window in % with minutes to reset, the 7-day window in %, cache state (`warm` / `cold:<cause>`, plus the re-caching cost), and the hit ratio.

The effect: after any interruption — compaction, a usage limit, a restart — the model knows where it is in the plan without asking anything.

## 2. Every turn — what the settings decide

| Setting | Value | Behaviour |
|---|---|---|
| `model` / `advisorModel` | `sonnet[1m]` / `opus` | the work runs on Sonnet; `/plan` and the `Plan` agent run on Opus; Opus joins by itself as an advisor at decision points (split evidence in `/diagnose`). The key needs `CLAUDE_CODE_ENABLE_EXPERIMENTAL_ADVISOR_TOOL=1` beside it: without the variable an account-level gate keeps the tool out of the session entirely |
| `effortLevel` / `maxEffortLevel` | `medium` / `high` | medium reasoning depth by default; the ceiling is `high` for every model, the advisor included, so `xhigh` is unavailable even if the model asks for it |
| `autoCompactEnabled`, no `autoCompactWindow` | `true`, unset | compaction only at the model's limit (~1M), not earlier. The owner's decision: one session per plan, the memory of *why* is worth more than the price of a turn |
| `autoContinueAtUsageLimit` | `true` | on hitting the limit the session waits for the reset and continues by itself (switch off for daytime with `--settings '{"autoContinueAtUsageLimit":false}'`) |
| `promptCacheTtl`, `subagentPromptCacheTtl` | `1h` | a pause of up to an hour between turns (subagents included) does not drop the prompt prefix from cache |
| `workflowKeywordTriggerEnabled`, `ultracode`, `workflowSizeGuideline` | `false`, `false`, `small` | multi-agent workflows are not triggered by a keyword in a prompt; agent teams (~7× tokens) are off |
| `includeCoAuthoredBy` | `false` | commits without a co-author line |
| `CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS` | `5` | no more than five subagents at once |
| `CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH` | `2` | a subagent may spawn a subagent, but no deeper |
| `CLAUDE_CODE_SUBAGENT_MODEL` | `sonnet` | a subagent without an explicit model runs on Sonnet, it does not inherit Opus |
| `CLAUDE_CODE_SUBAGENT_EFFORT` | `medium` | a subagent whose definition names no `effort` (Explore, scout, the built-ins) runs at medium; `guard-subagent` also uses it as the ceiling for an `effort` the call asks for |
| `CLAUDE_CODE_WORKFLOW_SUBAGENT_MODEL` | `sonnet` | workflow agents bypass `guard-subagent` (they are not Agent/Task calls), so their model is pinned here |
| `CLAUDE_CODE_MAX_WEB_SEARCHES_PER_SESSION` | `300` | the search budget a session starts with; since 2.1.290 an interactive session refills it at 100 per hour, so it is a burst limit rather than a session total |
| `MAX_MCP_OUTPUT_TOKENS` | `8000` | an MCP tool's answer is cut at 8k tokens |
| `CC_*` | see §6 | thresholds for the hooks |

## 3. A new project — `/intake` (once)

1. Look first, ask second: language and framework versions, package manager, lockfile, tests, linter, CI, Docker, an existing `AGENTS.md`/`README.md`/`docs/`. If `docs/PROJECT.md` already exists, read it and ask only about the `_unanswered_` cells.
2. The interview goes through AskUserQuestion, up to 4 questions per call, calls back to back, and never again afterwards: the name and who else touches this code; the goal and the first end-to-end journey (and what the first version must NOT do); which capabilities are needed (accounts, storage, payments, background work, scheduling…); which irreversible actions may run unattended and which never may; environments and network; the exact "done" commands (tests, linter, types, architecture check) and whether a red baseline is accepted; the delivery order; of a deployed service, the production section (§11: the target first and nothing more after `none`, otherwise the connection budget, the storage classes and the idempotency key, metrics, what is public, backups, migrations, a second instance).
3. It does not ask about file layout, naming, library choice when the repo already has one, formatting, or anything listed under "decided by the agent".
4. It writes `docs/PROJECT.md`: the **capability ledger** (`included` / `available` / `absent` / `removed`; no row means `absent`; dead code and an old migration are not a request), **"decided by the agent"** (classes of decision that are never asked about), **gate checks** (the commands verbatim and the command that runs the unit tests of one module; `/plan` records the gate set at `T00` and puts the module tests, never a gate command, into the verify line of a task that changes logic), **the unattended policy** and what must become `[!] BLOCKED`.
5. If there is no `AGENTS.md`, it creates one from the template and makes `CLAUDE.md` contain only `@AGENTS.md`. It suggests `.claude/rules/*.md` with `paths:`. It runs `scripts/project_check.py`.

The result is a five-line summary and a path. After that there are no more questions about the project.

## 4. New work — `/task`, then `/plan`

### `/task`

- Reads the tree's own rules first: `tasks/README.md` (which outranks the skill), `PROTOCOL.md`, `GOAL.md` (a task names the gate it serves, or says it serves none), `DECISIONS.md` (never re-open a recorded `D<n>`), `check.py`. If there is no tree: `/task init` copies the template and interviews for `GOAL.md` (the promise, the gates, signs of progress and signs of self-deception, the stop condition), `ROLES.md` and the label vocabulary.
- Placement: a phase is `NN-<slug>` in steps of 10, numbered in dependency order; a task takes the next free number, never renumbering; the slug names the artefact, not the activity.
- One batch of questions, only what cannot be derived from the repository and `GOAL.md`: which artefact will exist and where (OUTCOME); what is explicitly out (the `−` lines) and who owns the excluded part; the role, and whether a person is required (then a separate `role:HUMAN` task or a VERIFY item marked HUMAN); priority and milestone; hard dependencies.
- Writes `task.txt` (TASK, GOAL, CONTEXT — 3–7 paths, SCOPE with `+`/`−`, OUTCOME as a path or a measurable value, VERIFY with numbered checks and a reverse control (at levels `standard` and `release` always, at `critical` for a task with critical code), ROLE, DEPENDS) and `labels.txt` (`status:todo`, `verify:pending`, …). In a Russian-language tree, without transliterated jargon.
- `python3 tasks/check.py` — zero problems, or the task is not created. Prints the path and the next step, `/plan <directory>`.

### `/plan`

**Phase 1, reconnaissance, no questions.** Read the task, the tree's rules, `docs/PROJECT.md` (gates, the night policy, the ledger, "decided by the agent" — already settled, never re-asked; if there is no `PROJECT.md` and the task spans modules, suggest `/intake`). Repository discovery is delegated to `scout`; the session does not read the repository itself. Stack versions are pinned. Every fork is first attacked with the repository, the docs and known preferences; only what survives becomes a question.

**Phase 2, the interview — all questions, once.** AskUserQuestion, up to 4 per call, calls back to back, and never again. A question is asked only if the answer changes the code; options are concrete, the recommended one first. Mandatory coverage: boundaries (what is out), acceptance criteria, irreversible actions, external systems, what to do when tests are already red, and priority if time runs out.

**Phase 3, the plan file.** `PLAN.md` in the task directory (built from `task.txt`: GOAL → Goal, VERIFY → acceptance criteria with commands, HUMAN items marked and not closable by `/run`; `+` → Tasks; `−` → Out of scope verbatim; DEPENDS → every dependency must be `status:done`, otherwise the first task is `[!] BLOCKED: depends on …`), otherwise `docs/plans/<slug>.md`. Sections: `status`, Goal, Acceptance criteria, Stack, Decisions, Assumptions, Out of scope, Tasks, Log. Task rules: `T00` is the baseline (gate checks before any edit, the pre-existing red recorded in the Log); every task is ≤ ~1 hour and ends in a verifiable state with its own command — for a logic task its test or the unit tests of the touched module, never a gate command; an architectural decision becomes a check (`import-linter`), not a paragraph; anything in the "must become BLOCKED" column of `PROJECT.md` is a separate task at the end marked `(needs confirmation)`; a task that adds a capability also updates its ledger row; a task that adds persistence, caching or messaging records the storage class as a `D<n>` line, a queue or log message and a retried external write carry an idempotency key and the test "the same message delivered twice changes the state once", and a production deploy task is preceded by a `/prod-check project` task; 20 small tasks beat 5 vague ones.

**Phase 4, hand-off.** One final question: "clean window" (recommended) → the plan stays `status: draft` (a `running` plan with open tasks makes `stop-guard` block the planning window itself), print the two lines `/clear` and `/run <plan>` and stop (the interview noise stays out of the execution context; `/run` sets `running` in the clean window); "start here, now" → `running` and straight into execution (sensible up to ~10 tasks); "I will edit it first" → stop.

## 5. Execution — `/run`

### The default mode: one session for the whole plan

Input: a plan path or a task directory; empty means the single `running` plan, or the single `draft` when none is running (it is set to `running`); a `draft` plan named by path is set to `running` the same way. The word `delegate` in the arguments switches on the fallback mode below.

The session does the tasks itself, one at a time, following the `run-task` procedure:

1. **Reads only**: the `T##` line, `## Goal`, `## Decisions`, `## Assumptions`, `## Out of scope`, the last 10 lines of `## Log`; in a tree, that task's `task.txt` (CONTEXT lists what to open first) and `PROTOCOL.md`; `docs/PROJECT.md` §5–6. Other tasks' details only if named as a dependency.
2. **Checks its authority**: `(needs confirmation)` on the line, or an action from the "must become BLOCKED" column → `- [!] BLOCKED: needs confirmation`, a Log line, next task.
3. **Does the work**, keeping noise out of the context: repository search → `scout`; tests, builds, linters, long commands → `test-runner`; documentation, changelogs, an unfamiliar subsystem → `researcher`; a review before a risky commit → `reviewer`. It reads only what it will edit, and only the window it needs (Grep first).
4. **Verifies**: the task's `verify:` command and, when the task changed logic, the unit tests of the touched module (the narrowest selection the runner offers: a file, a package, a name filter) plus the declared linters and type checks on the changed files. Nothing wider runs before a mark: the gate set waits for the plan's close, a push or a deploy. Pass → `- [x]`, a `- <time> T## done: …` line in the Log, `git add <the files it changed>` and a commit (never `git add -A`: submodule pointers and marker files). Fail → `/diagnose` (§7). Still red → the line stays `- [ ]` and the Log gets `- <time> T## open: <root cause or best hypothesis, with evidence>`, so the next attempt starts from evidence rather than zero.
5. **A decision made alone** → one line under `## Assumptions`. A question to the user: never.
6. Between tasks: nothing. No `/clear`, no manual `/compact`, no recap of what was done. The next task starts from the plan line. If the model catches itself re-reading the plan header, that is context bloat, not progress.

**Forbidden** during `/run`: asking; `git stash`, `reset --hard`, `clean`, switching branches (user changes in the way → `[!] BLOCKED`, move on); building anything the ledger marks `absent`/`removed`; ending a turn while tasks are open; repeating a failed command unchanged; expanding scope (extras go to `## Out of scope` or a new task at the end); touching anything under `## Out of scope`; switching model or effort mid-run (it drops the cache).

**Task-tree rules** (when the plan lives in `tasks/<phase>/<NN>-<slug>/`; the tree's `README.md` and `PROTOCOL.md` outrank the skill):
- `labels.txt` `status`: `in_progress` while running; `done` only when every OUTCOME artefact exists **in the repository** (`test -f`, `git cat-file -e HEAD:<path>`, the count matches) and the gates pass. An OUTCOME outside the repository (a machine at a provider, a phone, a signed build, a person's eyes) is never closed by this session: it stays `in_progress` and `NOTES.md` says what is missing and who can provide it.
- `verify:` is never touched. That belongs to `/verify-task`, in another context.
- Blocking: besides `[!] BLOCKED`, write `BLOCKED.md` in the task directory (date; exactly what is missing — a variable name, a task path, a question; what was done before stopping, with paths; what can be done without it) and set `status:blocked`. A stub instead of a secret, "hardcode it for now", "assume the provider is X" — that is a false `done` with delayed discovery, not a workaround.
- `NOTES.md` with a dated heading: rationale, measurements with sources, rejected alternatives, this session's assumptions. A number without a source is not written.
- Reverse control: VERIFY items that demand it are executed and the red output is kept in `NOTES.md`.
- Before closing: `python3 tasks/check.py` — zero problems. Commit messages follow `PROTOCOL.md`; submodules in its order.

**Finish.** No open tasks and all `[x]` → `status: done`; when some task changed logic, each gate command once through `cc-pertask record` (a green run on an unchanged tree prints `FRESH` and is not repeated) and the comparison with the `T00` baseline; then every acceptance criterion command, each one marked, except one that is itself a gate command; the `uncovered critical code` notes listed as candidates for `/test`; `cc-cleanup --plan <plan> --report` deletes the plan's scratch and the `delete` entries of `## Leftovers`, keeps the files the acceptance criteria name, and its report line goes into `## Log` (a refusal is corrected or declared, what the plan did not create is only listed); in a tree, the `labels.txt` rules above plus the list of directories ready for `/verify-task`, which the user starts; then a report: what changed, why, which checks ran with results, remaining risk, a suggested commit message. If any `[!]` remain → `status: paused`, a list of the blocked tasks with reasons, and the last word is `NEED_HUMAN`. Only that word releases the stop-guard.

At the start, `/run` says once: "to make this survive API hiccups, type `/goal all tasks in <plan> are [x] or [!]`" — and does not wait for an answer.

### The fallback: `/run <plan> delegate`

The session becomes a coordinator and edits nothing. The loop: `Grep -n '^- \[ \] '` → the first open task; spawn `worker` (a fresh context, not a fork) with `<plan> <T##>`; on return, Grep that line: `[x]`/`[!]` → next; still `- [ ]` with an `open:` Log line → a second `worker` with "second attempt: start from the open: evidence in Log"; still open → `- [!] BLOCKED: two attempts failed, see Log`. One worker at a time; several only when the tasks live in different task directories (different `task.txt`, the ownership boundary from `ROLES.md`). The coordinator reads no source files, no tool output and no transcripts; a worker's report is a claim, the plan file is the truth. The price: every worker is a cold start of 10–20k tokens of cache write with zero memory of earlier tasks. Use it for long plans of independent tasks.

## 6. The guards — hooks that fire by themselves

All of them are commands outside the model's context; their decisions cannot be argued with. Counters live in `~/.local/state/cc-*` and are cleaned after two days.

| Hook | Event | Condition | Action |
|---|---|---|---|
| `bash-read-guard` | `PreToolUse(Bash)`, Monitor commands included | a bare whole-file read in the shell: `cat`, `less`, `nl`, `view`, or `head`/`tail` with an explicit window above the limit, on a text file over `CC_READ_GUARD_LINES` lines; a pipe, a redirect or a substitution means the output is processed rather than read, and passes | **refuse**, naming the file and its length: Grep and a windowed Read, or pipe it through grep/sed |
| `read-guard` | `PreToolUse(Read)` | a text file over `CC_READ_GUARD_LINES`=500 lines, without `offset`/`limit`; exempt: `docs/plans/*`, `CLAUDE.md`, `.claude/*`, `*.json/toml/yaml/yml/lock/md`, binaries | **refuse**, with the text "Grep -n first, then Read a window; if you need the whole file, give it to `scout`/`researcher` and ask for a summary" |
| `compress-output` | `PostToolUse(Bash)` | output of at least `CC_COMPRESS_MIN_LINES`=40 lines | strips ANSI and trailing spaces, collapses identical consecutive lines into `(xN)`, squeezes blank lines; above 260 lines the full output goes to `.claude/scratch/bash-<ts>-stdout.log` and the model gets the first 120 and last 120 lines with a note saying how many were omitted and where the file is. It replaces the tool output (`updatedToolOutput`) |
| `retry-guard` | `PostToolUse(Bash)`, `PostToolUseFailure(Bash)` | the same command (after whitespace normalisation) exiting non-zero; a success resets the counter | 2nd failure in a row → into the context: "a third attempt is forbidden, switch to `/diagnose`: save the error to a file, pin the versions, read the trace bottom-up, three hypotheses, ROOT CAUSE with evidence before any edit"; 3rd and later → "you are in a trial-and-error loop; stop; write `ROOT CAUSE:` and `EVIDENCE:` before the next call; split evidence → the advisor; outside your control → `[!] BLOCKED`". This is an instruction into the context, not a mechanical ban: a mechanical ban here would break legitimate repeats, such as waiting for a port |
| `guard-subagent` | `PreToolUse(Agent\|Task)` | subagent spawns this session ≥ `CC_SUBAGENT_BUDGET`=240 | **refuse**: "do it in the main thread, or ask the user to raise the ceiling" |
| `guard-subagent` (model) | `PreToolUse(Agent\|Task)` | the call names a `model` above the agent's `model:` (no definition or `inherit`: above `CLAUDE_CODE_SUBAGENT_MODEL`); fable > opus > sonnet > haiku | **rewrites** the call without `model`; a cheaper model passes; forks are left alone (they always run on the session's model) |
| `guard-subagent` (effort) | `PreToolUse(Agent\|Task)` | the call names an `effort` above the agent's `effort:` (no definition or no `effort:`: above `CLAUDE_CODE_SUBAGENT_EFFORT`); max > xhigh > high > medium > low | **rewrites** the call without `effort`, in the same rewrite as `model`; forks are left alone |
| `turn-guard` | `SubagentStart`, `PreToolUse`, `PostToolUse` (every tool, subagents only) | a subagent whose definition has `maxTurns`: the turn of the current run, counted from its transcript, is `maxTurns-2` (after the call), `maxTurns-1` or `maxTurns` (before the call) | at the start: the limit is named in the agent's context; after turn `maxTurns-2`: a `TURN LIMIT` note, once; on the last two turns: **refuse** every tool call except `SubagentHandback` — "deliver your report now, `NOT CHECKED:` for the rest". A report forced this way is not sent back by `subagent-evidence` |
| `subagent-evidence` | `SubagentStop` | reads the subagent's transcript, counts `tool_use` entries by name, and compares them with the report (§10) | mismatch → **send the subagent back to work** with "EVIDENCE GUARD: … use the tools now and end with a `TOOLS USED:` line, or say `NOT DONE: <why>`". Once only: on `stop_hook_active` it steps aside so nothing loops |
| `guard-model-switch` | `PreModelSwitch` | context over `CC_SWITCH_CTX_LIMIT`=40,000 tokens | **ask the user**: "the switch will re-cache N tokens; use a subagent with an explicit model, or `/clear`" |
| `git-guard` | `PreToolUse(Bash)`, Monitor commands included | git stash, `reset --hard`, `clean` (not `-n`), checkout/restore over the working tree, force push, `--no-verify`, `core.hooksPath`; a prefix from `PROJECT.md` §5 ` ```deny ` | **refuse**: "never done to make progress; BLOCK the task or let the owner run it" |
| `git-guard` (attribution) | `PreToolUse(Bash)` | `git commit`/`tag`/`notes`/`merge` or `gh pr`/`issue`/`release` whose text or `-F`/`--body-file` file carries a session trailer, a Claude/Anthropic co-author, `noreply@anthropic.com`, "Generated with Claude Code" or a claude.ai session link | **refuse**: remove the line and run it again |
| `stop-guard` | `Stop` | a `running` plan with open `- [ ]`; no `.claude/plan-pause`; no `NEED_HUMAN` in the last message; no catnap compaction queued for this session; continuations this session below `CC_STOP_GUARD_CAP`=300; and the open-task count has moved within the last `CC_STOP_GUARD_STALL`=3 blocks | **refuses to let the turn end**: "the plan has N open tasks, next are …, continue; `[x]` only after the check passes; `[!] BLOCKED` only for irreversible actions, missing credentials or a missing dependency". Desktop notification on every exit: `NEED_HUMAN` ("Claude needs you"), zero open ("Plan finished"), ceiling reached ("Stop-guard cap reached"), nothing closed across three blocks ("Plan not advancing" — the plan is stale or everything left is waiting on something) |
| `stop-guard` (freeze) | `Stop` | a line of `## Acceptance criteria` or a task's `verify:` differs from the plan when it started running (checkboxes ignored, appended lines allowed) | **refuses**: restore the line; only the owner changes acceptance (deletes the freeze file) |
| `stop-guard` (integrity) | `Stop` | `integrity-check.py` against the commit the plan started from finds an undeclared shortcut | **refuses**, naming each file and why; undo it or declare it under `## Assumptions` |
| `notify` | `Notification` | `permission_prompt`, `idle_prompt`, `usage_limit`, `elicitation_dialog` | a notification through `osascript` (macOS) or `notify-send`, with the project directory and the first 200 characters of the text |
| `session-start` | `SessionStart` | an active plan with open tasks | see §1 |

What the hooks do **not** do: they never edit code, never commit, never touch the network, never call the model. Each runs within 20 seconds and steps aside silently on error (except refusals, which are always explicit).

## 6a. Tests — what stops a fix from breaking something else

The failure this exists for: the model fixes T07 and quietly trades away a behaviour that T03 relied on, and
nobody is awake to notice.

- How much is tested is the project's choice: the row `Test coverage level` in `docs/PROJECT.md` §6, asked by
  `/intake` with the smallest level first. `critical` (the default, and what a missing row or file means): a
  test for a behaviour change in critical code — money, access rights, data that can be lost or corrupted,
  the project's own non-trivial logic — and nothing for a call into a ready SDK, wiring or layout.
  `standard`: a test for every behaviour change. `release`: as `standard`, plus what `/test` covers by an
  agreed list.
- A test that is owed was **seen failing** before the change. `/plan` decides which tasks carry one and puts
  it in the task line — the test, or `no test (critical level: <reason>)`; the contract repeats it; a test
  that was green on its first run has proved nothing yet.
- Every fixed bug gets the test that would have caught it, in the same task, at every level.
- Before `[x]`: the task's verify command and the unit tests of the touched module — a file, a package, a
  name filter; the row `Unit tests of one module` in `docs/PROJECT.md` §6 — plus the declared linters and
  type checks on the changed files. Nothing wider. The gate set, the fast tier whole with its integration
  tests, runs three times in the life of a plan: at `T00` as the baseline, when the plan closes, and before
  a push or a deploy, each command through `cc-pertask record`. `cc-pertask status` exits non-zero while a
  gate command has not run on the tree as it is now; a green run on an unchanged tree prints `FRESH` and is
  not repeated. A plan made only of changes without logic carries no task that runs heavy suites. At the
  close the suite is compared with the `T00` baseline in `## Log` — a test green at `T00` and red now is a
  regression this run caused, and it is fixed or the plan ends `paused` naming it.
- Few tests, each earning its place: one per behaviour, through the public entry point; an existing test
  that already exercises the behaviour is extended, a second one is a duplicate; a stub — it asserts only
  that a mock was called, that nothing raised, or a constant — is not a test. The task line decides whether
  a task has a test; critical code met along the way is noted as `uncovered critical code: <path>`, not
  covered on the spot. `integrity-check` flags a constant assertion added to a test file, the reviewer
  reports a stub or a duplicate in a diff with a reproduction, `/test-audit` writes a `## Removal list` and
  `/test prune` executes the lines the owner agreed to.
- `scripts/coverage_gate.py` holds a floor in `.coverage-gate.json`: it rises when coverage grows, never
  falls by itself, and exits non-zero when coverage drops past the tolerance. It is off at `critical`, runs
  at `T00` and at the plan's close at `standard`, and with the gate set at `release`. Lowering
  the floor is a decision written into `docs/PROJECT.md` with a date and a reason.
- `/test` is how coverage is raised, on purpose: measure first, read the code and the existing tests, then
  **propose** — what to cover by risk (money and data, branchy code, every past defect, contracts, then
  stop), what stays uncovered and why, whether to raise the level — and write only after the owner agrees:
  red first, then the code broken in a scratch copy to prove each guard can go red, the same reverse
  control the task tree demands at `standard` and `release`. Inside a running plan it asks nothing and
  covers what the task line names. Wording, layout and log text are never asserted.
- The advisor is available inside subagents too, and cannot be switched off per agent (no `env` in the agent schema, and it bypasses `disallowedTools`). Measured on a real installation: 13 calls across 50 sessions, median 129k tokens forwarded, **911k on the largest** — all of them in long-running agent sessions. That is why `worker` and `verifier` are told to report a fork upward rather than resolve it, and why subagent contexts are kept small.
- What coverage cannot see: a test that runs a line without noticing it is wrong. `/test` §5a is a one-off
  mutation audit (`mutmut`, `stryker`) on a single module where a wrong value is worse than a crash; every
  surviving mutant becomes a task quoting the mutation. By hand, never a gate check, and the score is not a
  target — the survivors are.

## 7. Breakage — `/diagnose`

Triggered by the contract after the first non-trivial failure (a build, a test, a command, an integration), and by `retry-guard` after the second identical one. Rule zero: no code change until `ROOT CAUSE:` is written as one sentence with evidence attached.

1. **Freeze and capture**: reproduce once, deterministically; the command, exit code and full output go to `.claude/scratch/diag-<ts>.log` (a large run goes through `test-runner`); the primary error is the first exception / first non-zero exit / first failed assertion, not the last line; `git status`, `git diff`, `git log -15` — what changed since the last known-good state.
2. **Pin versions off the machine**, not from memory: the language, the failing library (`pip show`, the lockfile), the framework and any SDK, the OS and architecture if the failure smells native. All documentation and searches below are for those versions.
3. **Walk the levels**, one line each ("n/a" is an answer, "didn't check" is not): helicopter view (what the system is trying to do, which part fails, our code or below it); environment (variables, config files, paths, permissions, ports, DNS, time, locale); dependencies (version drift, conflicts, a lockfile that disagrees with what is installed); logs at a raised level (`--log-level DEBUG`, `-X dev`, `NODE_DEBUG`), the 50 lines before the error; the stack trace bottom-up to the first frame of ours, the full chain if async; state (does it fail on empty input too); measurements when it is flaky (three runs with timings); a debugger in scratch for logic errors.
4. **Hypotheses**: at least three, ranked by evidence; for the leading one, the single experiment that would refute it; run that experiment; refuted → next one. Nothing is "fixed" while experimenting.
5. **Official documentation for the pinned version** — through `researcher`: the docs of that version (not latest), the changelog and migration notes between versions, the reference for the exact failing call, issues for the exact error string in that version range. What comes back: quotes with URLs and a verdict — documented, deprecated, or a known bug.
6. **Unofficial workarounds**: search the exact error string; any workaround is first reproduced in scratch, explained through the root cause, and rejected if it only masks the symptom.
7. **Split evidence**: two hypotheses with equal support, or docs contradicting observation → one advisor call (Opus) with the evidence table. No coin flips.
8. **One fix**: `ROOT CAUSE:` and `EVIDENCE:` into the plan's `## Log`; one fix; the original reproduction again; a regression test where a suite exists. If it did not help, you are back at step 4 with new evidence, not at "try again".

## 8. Checking someone else's work — `/verify-task`

Independence is the whole point. If this session wrote the code or the tests, it does not verify: the whole job goes to `verifier` (a fresh context) and the result is relayed. `verify:passed` is never set on one's own work.

1. Read, do not trust: the tree's rules, `task.txt` (every VERIFY item, every `−` line, the OUTCOME); `NOTES.md`, an old `VERIFY.md`, commit messages — as claims to be tested.
2. Does the OUTCOME exist: `test -f`, `git cat-file -e HEAD:<path>` (on disk and in a commit are different facts), the count matches, the recorded run opens. An OUTCOME outside the repository is "cannot verify here", item by item, and does not pass.
3. Reproduce from a clean state: for every item, a command a third party can run with a fresh checkout and an empty environment, with nothing exported by hand; run by the verifier in `.claude/scratch/` or `/tmp`, without modifying the repository. A check that depends on the author's shell is a failure by definition.
4. Reverse control: at least one check is made red on purpose (in a copy) and the red output is recorded; a suite that stays green under mutation is a finding.
5. `VERIFY.md` in the tree's language: the verifier line (who, when, what they did NOT do, what they ran); a per-item verdict (pass / fail / cannot verify here — why); reproduction from a clean state with the expected output; reverse control; "what was not checked" — never empty; the verdict `verify:passed|failed` in one sentence.
6. Labels: only `verify:` in `labels.txt`. If `status:done` is set while the OUTCOME is missing, leave `status` alone and record the mismatch in `VERIFY.md`. Findings outside this task's SCOPE go into the owning task's `NOTES.md` or become a proposed new task — never a silent fix. `tasks/check.py` at zero.

## 9. The night, unattended

`cc-night <plan>` (`night.sh`): checks that `status` is `draft|running`, sets it to `running`, clears `.claude/plan-pause`, and starts `claude --dangerously-skip-permissions --effort high --name night:<slug> --settings '{"autoContinueAtUsageLimit":true}' "/run <plan>"`. Sandbox without production credentials only. The follow-up `/test-audit`, `/pgsql-slow-queries`, `/bulk-data-check`, `/prod-check` (when §11 names a production target or the code imports a message-queue client; `CC_NIGHT_PROD=0` turns it off; in the review loop `/prod-check diff` runs beside the reviewer when a diff touches a message producer or consumer) and `/attack` runs go through `claude -p`, where fork subagents (`subagent_type: "fork"`) are on by default since 2.1.302 (`CLAUDE_CODE_FORK_SUBAGENT=0` turns them off): a fork counts against `CC_SUBAGENT_BUDGET` but is not model- or effort-capped, because it is the parent itself. The night ends with `cc-cleanup --report` — what lies on disk, with sizes, nothing deleted (`CC_NIGHT_CLEANUP=0` turns it off).

Three layers keep it from stalling:
1. the contract and `/run` — do not end a turn while a `- [ ]` remains;
2. `stop-guard` — a deterministic return to work, up to 300 times per session;
3. `/goal all tasks in <plan> are [x] or [!]` — built into Claude Code, typed by you before you leave; it retries on API failures after 1, 5 and 15 minutes and waits out a usage-limit reset.

Plus `autoContinueAtUsageLimit` (hit the limit, wait, continue) and `session-start` (compaction, plan back in context).

To stop: `touch .claude/plan-pause` or `status: paused` in the plan file. In the morning: the plan's `## Log` says what was done and with what evidence; `BLOCKED.md` says what was missing; the notification already told you how it ended.

## 10. Subagents — where the noise goes and what is demanded of them

| Agent | Model / effort | Tools | For what | What `subagent-evidence` checks on return |
|---|---|---|---|---|
| `Plan` (built-in, overridden) | opus high | all but Agent, Edit, Write, NotebookEdit, ExitPlanMode | architecture: plan, critical files, trade-offs | at least one tool call behind a claim of "done" |
| `Explore` (built-in, overridden) | haiku, 10 turns, no CLAUDE.md | Read, Grep, Glob | read-only search | at least one Grep/Glob/Read call and a file path in the answer, or an explicit `NOT FOUND` after at least one call |
| `scout` | haiku, 10 turns, no CLAUDE.md | Read, Grep, Glob, four `mcp__graphify__*` | where the code, config or test lives — paths and lines, changes nothing | the same |
| `test-runner` | sonnet low, 12 turns, no CLAUDE.md | Bash, Read, Grep | runs the named command, short failure analysis | Bash was called; the answer contains `COMMAND:` and `PASS`/`FAIL` with counts |
| `researcher` | sonnet medium, 20 turns, no CLAUDE.md | Read, Grep, Glob, WebFetch, WebSearch | a map of an unfamiliar subsystem, docs for the pinned version | at least one call and an `EVIDENCE` section with path:line or a URL |
| `reviewer` | opus high, 40 turns | Read, Grep, Glob, Bash | refute the change: bugs, races, edges, contracts; every CONFIRMED finding reproduced and handed over as a directive (WHERE / FAILURE / WHY NOT CAUGHT / REPRODUCTION / FIX) | Read was called |
| `verifier` | sonnet high, 240 turns | Bash, Read, Grep, Glob, Write, Edit | independent verification, writes `VERIFY.md` | Bash and Write/Edit were called |
| `worker` | sonnet high, 250 turns, `run-task` preloaded | all | one plan task in delegate mode, or one part of a split task in its own worktree | Edit/Write/Bash was called; the report reads `T## done\|blocked\|open: …` |
| `attacker` | opus high, 250 turns | Read, Grep, Glob, Bash, Write, Edit | `/attack`: source → sink map, mandatory minimum, catalogs, reproduction with inert probes, `ATTACK.md` | Bash was called |
| `test-auditor` | opus high, 250 turns | Read, Grep, Glob, Bash, Write | `/test-audit`: timing, flakiness, census, order/parallel probes, `TEST-AUDIT.md` | Bash was called |
| `pg-checker` | sonnet high, 40 turns | Read, Grep, Glob, Bash | `/pgsql-slow-queries`: held transactions, missing indexes, read-only | Read or Grep was called |
| `bulk-checker` | sonnet high, 40 turns | Read, Grep, Glob, Bash | `/bulk-data-check`: per-element loops over bulk data, full loads over the memory budget, state lost at batch borders, read-only | Read or Grep was called |
| `prod-checker` | sonnet high, 40 turns | Read, Grep, Glob, Bash | `/prod-check`: messages and retried writes without an enforced idempotency key, a connection budget that does not fit, metrics, the trust boundary, backups, migrations and scaling, read-only | at least one tool call (the rule of the last row) |
| anything else | — | — | — | at least one tool call behind a claim of "done" |

The last two turns of every count above are reserved by `turn-guard` for the report: an agent with 10 turns works for 8, is told so at the start, and on turns 9 and 10 can only hand back what it has. A resume gives the same count again, not a longer one.

`scout` carries `get_node`, `get_neighbors`, `query_graph` and `shortest_path` in its `tools:` list at all times. Where `/graphify` has not been run, those names match no tool and are ignored by the binary — they only cost something if they were the *only* names, and `Read, Grep, Glob` are there too. The evidence hook counts a graph call as a search, but the answer must still name a `path:line`.

## 10a. The code graph — `/graphify`

`/graphify` builds an AST graph locally (`graphify extract . --code-only`: no API key, no model tokens) and then decides whether it is worth exposing at all. It refuses on submodules, on an empty extraction, under 20 nodes, over 25% `INFERRED` edges, or under 30% of code files reaching the graph — because a thin graph does not stay silent, it answers confidently and wrongly, which is worse than no graph. Only on a pass does it merge a `graphify` server into `.mcp.json`, ignore `graphify-out/`, and install a git post-commit hook so that every `/run-task` commit rebuilds the graph.

Two things the skill must say out loud rather than gloss over: the tools do not exist in the session that ran it (MCP servers start at session start, so a restart is required), and the post-commit rebuild is detached, so for a few seconds after a commit the graph still describes the previous one.

Common to all: the answer ends with `TOOLS USED: <name:count …>`; `NOT DONE: <why>` is always allowed and never checked. The main session's contract adds: a subagent's report is a claim, not a fact; a path from `scout` is Read before use; a test result without `COMMAND:` and an exit code is rerun; a `TOOLS USED` line that does not fit the answer means the answer is discarded.

## 10b. Anything that leaves the machine

A commit strangers will read, a pull-request body, an issue, a reply to a reviewer: the user's name is on all of it, so the session writes none of it as him.

- It drafts and hands over. It never posts, comments or replies on his behalf, which keeps it out of that conversation entirely.
- It volunteers nothing about the tooling, and there is nothing to strip: `attribution` turns off the commit trailer, the PR line and the session link, and `git-guard` refuses a message that still carries one. Asked directly — maintainer, reviewer or bot — it answers nothing and passes the question up verbatim with its draft. Not announcing is his to choose; denying is not something the harness will write for him.
- It never claims his understanding. "I reviewed this", "my reasoning was", "I chose X because" are his sentences. A reason that exists in `PLAN.md`, `## Log`, `DECISIONS.md` or `VERIFY.md` is quoted with its source; where none exists the session says so — and that list is exactly the set of places he has to read the diff himself before sending.
- `docs/PROJECT.md` §8 records what the receiving repository requires, copied from its own contributing rules rather than invented: `none`, or a wording used verbatim. An `_unanswered_` row on an external target blocks opening a pull request there.

The point is narrow. The harness helps him stay quiet where quiet is his to keep, and refuses to be the thing that answers a direct question falsely in his name.

## 11. The three complaints — exactly where each is closed

**Questions in the middle of the work.** `/intake`, `/task` and `/plan` ask everything in batches of up to 4 before the plan is written; after `status: running` the contract forbids asking: a fork becomes a choice consistent with `## Decisions`, recorded under `## Assumptions`, and the work continues; "decided by the agent" and the unattended policy in `PROJECT.md` answer most future questions in advance; the only exit is `NEED_HUMAN`, and only when everything remaining is blocked.

**It did two tasks and stopped.** The contract → `stop-guard` (a mechanism, `decision: block`) → `/goal` (retries on failures) → `autoContinueAtUsageLimit` (the limit) → `session-start` (compaction). The `T00` baseline separates its own failures from pre-existing ones; otherwise the model spends the night "fixing" red that was red before it arrived.

**Fixing in a loop.** The contract ("a second attempt without new evidence is forbidden") → `retry-guard` (counts identical failures, points at `/diagnose`) → `/diagnose` (versions off the machine, the levels, three hypotheses, docs for the pinned version, workarounds through scratch, the advisor on split evidence) → `ROOT CAUSE:`/`EVIDENCE:` in the Log as a trail for the next context.

## 12. What the harness does not do — honestly

- It does not mechanically forbid a third repeat of a command: `retry-guard` injects an instruction, not a refusal. A refusal would break legitimate repeats (waiting for a port, polling a state). If the model ignores the instruction three times, that is visible in the transcript and in the `## Log`; the fix is to tighten specific commands to `deny` if it ever becomes a real problem.
- It does not guarantee the quality of thought at 900k tokens of context: the attention grey zone in a long context is real. The harness keeps the context small not through a compaction threshold but by sending noise to subagents and trimming output in hooks. If `/usage` shows `long_context` above 10 %, revisit that decision rather than live with it.
- It does not replace `PROJECT.md` and the task tree: without a capability ledger and a `task.txt`, the model will guess the scope at night — and it will guess wider.
- It does not protect you from `--dangerously-skip-permissions` on a machine with production credentials. That is your decision and your perimeter.
- It does not check `verify:passed` twice: `/verify-task` is independent by context, not by model. A human's eyes remain in the `HUMAN` items.
- It does not keep the code graph honest for you. `/graphify` refuses to wire a graph whose numbers are bad, and the post-commit hook rebuilds after every commit — but a rebuild that fails leaves the old graph in place, answering about code that no longer exists. The only defence is the one the skill insists on: check one known symbol against `grep -n` before trusting a run of graph answers.
- It does not stop the advisor from firing inside a subagent. There is no per-agent switch: the frontmatter schema has no `env` field, and the advisor is appended to the request after the tool filter, so `disallowedTools` cannot reach it either. `worker` and `verifier` are told in their prompts to report a fork upward instead of buying an Opus opinion on their whole context; that is a rule, not a guard.
