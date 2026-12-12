# The harness: how it is built

215 files, three floors. `BEHAVIOR.md` walks through the behaviour step by step; this file is about the construction. Every setting below was verified in the Claude Code 2.1.272 binary or in the official documentation — nothing from memory — and re-checked against the 2.1.316 binary, changelog and live probes (`docs/upgrade-2.1.316.md`).

## 1. Three floors

```
~/.claude/                          THE "ME" FLOOR — how I work, the same in every project
├── CLAUDE.md                       behavioural contract (60 lines)
├── settings.json                   model, effort, cache, ceilings, hooks
├── statusline.sh                   status line: limits and cache
├── hooks/ (10)                     deterministic guards outside the model's context
├── skills/ (14)                    /intake /task /plan /run /run-task /test /verify-task /diagnose /graphify /attack /test-audit /pgsql-slow-queries /bulk-data-check /prod-check
├── agents/ (13)                    Plan Explore scout test-runner researcher reviewer verifier worker attacker test-auditor pg-checker bulk-checker prod-checker
├── night.sh                        the overnight run, one long session
├── install.sh selftest.sh uninstall.sh   backup → install → checks → rollback (INSTALL.md)
├── graph-setup.sh                   builds a code graph, refuses to wire one that would answer wrongly
├── advisor-check.sh                 is the advisor actually enabled in this install, and if not, why
└── advisor-stats.sh                 how often the Opus advisor fired, and on how much context

<project>/                          THE "PROJECT" FLOOR — facts about the repository
├── AGENTS.md  +  CLAUDE.md=@AGENTS.md    one contract for every agent
├── docs/PROJECT.md                 capability ledger, "decided by the agent", gate checks, night policy
├── .claude/rules/<area>.md         rules with paths: — loaded when matching files are touched
└── tasks/                          THE "WORK" FLOOR — the ledger of work
    ├── README PROTOCOL GOAL ROLES DECISIONS check.py
    └── NN-phase/NN-task/{task.txt, labels.txt, PLAN.md, NOTES.md, VERIFY.md, BLOCKED.md}
```

The separation: **behaviour** lives with the user and never enters a repository; **facts** live in the repository and are visible to every agent; **work** lives in the task tree, which the model, the hooks and the human all read. Claude Code already separates the first two floors through user and project settings — this just keeps apart what the platform put apart.

## 2. The path of one task

```
/intake  (once per repository)       →  docs/PROJECT.md
   ↓
/task <phase> <what it produces>     →  tasks/…/task.txt + labels.txt      (all questions happen here)
   ↓
/plan tasks/…/NN-slug                →  PLAN.md: T00 baseline, T01…Tn each with its verify command
   ↓  /clear                           (free; the plan is on disk, the SessionStart hook brings it back)
/run  or  cc-night tasks/…/NN-slug   →  one task at a time, [x] only after the check, a commit per task
   ↓                                    the Stop hook refuses to stop while a "- [ ] " remains
   ↓                                    retry-guard catches the second identical failure → /diagnose
   ↓                                    does the OUTCOME artefact exist? → status:done, else in_progress + NOTES
/verify-task tasks/…/NN-slug              →  another context: VERIFY.md, verify:passed|failed
```

Questions are asked at two points — `/intake` and `/task`/`/plan` — and nowhere else. Everything after that runs on the contract "a fork → pick what agrees with the plan → record it under Assumptions → continue".

## 3. File by file

### `CLAUDE.md` — the contract (loaded into every session, ~700 tokens)

Nine sections: questions only before the work starts; scope decided by the capability ledger; the task tree as the ledger of work; finish the plan; git and workspace; speaking outside the repository; diagnosis instead of retries; code; cost hygiene. This is the only place where behaviour is set in prose. Everything that could be made deterministic was moved into a hook — prose can be forgotten after compaction, a hook cannot.

### `settings.json` — what and why

| Key | Value | Why |
|---|---|---|
| `model` | `sonnet[1m]` | Sonnet covers the bulk of development; Opus burns its own weekly window (`seven_day_opus`). The `[1m]` suffix asks for the 1M-context variant, which is what makes one session per plan possible; drop it to `sonnet` if 1M is not enabled for your account (`CLAUDE_CODE_DISABLE_1M_CONTEXT` also turns it off). Architecture is Opus: `skills/plan` sets `model: opus` for its turn (the session model returns with the next prompt), `agents/Plan.md` is Opus |
| `enabledPlugins` / `extraKnownMarketplaces` | `catnap@lippinc` from `LippInc/catnap` | compaction at a clean break with a handoff instead of a summary cut mid-task; `install.sh` runs `claude plugin install catnap@lippinc -y` when it is missing (`CC_SKIP_PLUGINS=1` skips, a trial target never installs) |
| `advisorModel` | `opus` | Sonnet calls Opus itself at decision points: split evidence, an architectural fork. Cheaper than a whole day on Opus — but every call forwards the entire conversation to Opus and bills to the weekly Opus window, so a call late in a long session costs the whole session. `advisor-stats.sh` measures it; `CLAUDE_CODE_DISABLE_ADVISOR_TOOL=1` switches it off |
| advisor in subagents | no switch | there is no per-agent switch: the agent frontmatter schema has no `env`, and the advisor is appended to the request after the tool filter, so `disallowedTools` misses it. The only levers are context size (`maxTurns`, `omitClaudeMd`, narrow tools) and the agent's own prompt: `worker` and `verifier` are told to report a fork upward instead of buying an Opus review of their whole context |
| `CLAUDE_CODE_ENABLE_EXPERIMENTAL_ADVISOR_TOOL` (env) | `1` | **`advisorModel` alone does not enable anything.** The binary gates the tool: first-party API (a subscription is first-party), experimental betas not disabled, and then either this variable or the server-side flag `tengu_sage_compass2`. That flag arrives through GrowthBook, which does not run when telemetry is opted out — so `DISABLE_TELEMETRY` silently leaves the advisor off, and this variable is what turns it back on. Without it the tool is simply absent from the session and the model — correctly — reports it has no advisor. `claude --debug` prints `[AdvisorTool] Server-side tool enabled …` or `[AdvisorTool] Skipping advisor - …` |
| `effortLevel` | `medium` | a persistent default for routine work |
| `maxEffortLevel` | `high` | a ceiling: `xhigh`/`max` cannot be selected even by accident; `max` is officially "prone to overthinking" |
| `autoCompactWindow` | unset | catnap sets the auto-compact line itself (`CLAUDE_AUTOCOMPACT_PCT_OVERRIDE`, 500K on a 1M window) and asks for a handoff earlier, at a clean break; Claude Code's auto-compact is only the backstop |
| `autoContinueAtUsageLimit` | `true` | an overnight run that hits the limit waits for the reset and continues by itself. Switch it off for the day through `--settings` |
| `promptCacheTtl` / `subagentPromptCacheTtl` | `1h` | on a subscription the main conversation already gets an hour, but subagents, forks and compaction get **5 minutes**; raising them to an hour hits `cache_miss` directly |
| `workflowKeywordTriggerEnabled` | `false` | the word "ultracode" in a prompt no longer fans out a swarm of agents by itself |
| `workflowSizeGuideline` | `small` | if a workflow does start, up to 5 agents |
| `ultracode` | `false` | no xhigh plus permanent orchestration |

`env`:

| Variable | Value | Claude Code default | Why |
|---|---|---|---|
| `CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS` | 5 | **20** | the concurrency ceiling — the main protection for the rate-limit pool |
| `CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH` | 2 | 3 | a subagent may spawn one child, not a tree |
| `CLAUDE_CODE_MAX_WEB_SEARCHES_PER_SESSION` | 300 | 200 (the bucket; since 2.1.290 an interactive session gets 100 back per hour, `CLAUDE_CODE_WEB_SEARCH_REFILLS_PER_HOUR`) | above the default on purpose: researching a technology before it is used (docs for the pinned version, issues, known pitfalls) takes more searches than the default allows |
| `CLAUDE_CODE_SUBAGENT_MODEL` | sonnet | = main model | a subagent without an explicit model does not inherit Opus |
| `CLAUDE_CODE_SUBAGENT_EFFORT` | medium | unset | a subagent without `effort:` (Explore, scout, built-ins) does not run at the session's level; also the effort ceiling `guard-subagent` applies when the definition names none (2.1.316) |
| `CLAUDE_CODE_WORKFLOW_SUBAGENT_MODEL` | sonnet | per script | Workflow agents are not Agent/Task calls, so `guard-subagent` never sees them; this pins their model (2.1.296) |
| `MAX_MCP_OUTPUT_TOKENS` | 8000 | — | an MCP server's answer cannot flood the window |
| `CC_*` | — | — | thresholds for the hooks below |
| `CLAUDE_CODE_STOP_HOOK_BLOCK_CAP` | 400 | **8** | one finished task is one more consecutive block; the default would override the Stop hook at task nine |

What is deliberately **not** set: `permissions.blockWritesOutsideWorkingDirectories` (2.1.314). It would hold in every permission mode, but harness agents write outside their cwd by design: `verifier` keeps reverse-control mutations in a scratch copy under `/tmp` or `~/.cache`, and a `worker` in a worktree writes `VERIFY.md` and `.claude/scratch/` into the main checkout (a 2026-11-02 transcript scan counted 111 such writes). Nor `bashOutputMaxChars` — the default (30k characters, then a file plus a preview) already saves; raising it only drives logs into the conversation.

### `hooks/` — ten guards

Hooks run as processes outside the model's window: they cost no tokens, they are not forgotten after compaction, and they are not up for discussion.

| Hook | Event | What it does | Which failure it removes |
|---|---|---|---|
| `stop-guard.sh` | `Stop` | while a `PLAN.md` with `status: running` still has an open task line (`- [ ] T…`), answers `{"decision":"block","reason":"next task…"}` — Claude Code sends the model back to work; releases the turn once the open-task count stops changing (3 blocks) | "did two tasks out of a hundred and stopped". Exits: `NEED_HUMAN`, `.claude/plan-pause`, a catnap compaction queued for this session (`<state>/catnap/<session>.json` with `pending: true`, under 15 min old, or a `mcp__catnap__compact_now` call that is the latest tool call after the last compaction boundary in the transcript, before catnap has written that flag), a background agent of this session still working (`subagents/agent-*.meta.json` with `requestShape: background`, not `finished`, its transcript changed within `CC_STOP_GUARD_AGENT_IDLE` minutes, 15), a background command of this session still running (its start in a tool result, no `<task-notification>` with `<status>` for its id, its output file held open per `lsof`), a `Monitor` still armed (no such notification, inside its `expires in` window; event notifications carry no `<status>` and do not end it), 300 continuations, or a plan that is not advancing. Claude Code caps *consecutive* blocks at 8 by default, which would end a plan at task nine: `CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=400` moves that ceiling above ours |
| `retry-guard.sh` | `PostToolUse(Bash)`, `PostToolUseFailure` | counts identical failed commands; on the second it injects a demand to run `/diagnose`, on the third it forbids the next call until `ROOT CAUSE:` + `EVIDENCE:` are written | the "tried, failed, try again" loop |
| `session-start.sh` | `SessionStart` (startup/resume/clear/compact/fork) | injects the active plan, the open tasks and the last Log entries | losing the thread after auto-compaction or a `/clear` at night |
| `compress-output.sh` | `PostToolUse(Bash)` | strips ANSI, collapses repeats into `(x30)`, saves long output to `.claude/scratch/`, gives the model head and tail through `updatedToolOutput` | 4000 lines of log living in the window on every later turn |
| `read-guard.sh` | `PreToolUse(Read)` | a file over 500 lines without `offset/limit` is refused: "Grep first, then Read a window" | reading a whole file for one function — the most common window leak |
| `bash-read-guard.py` | `PreToolUse(Bash)`, Monitor commands included | the same limit for the shell, parsed with `shlex`: `cat`/`less`/`nl` and an explicit `head -n 900` on a large file are refused; a pipe, a redirect, a substitution and a real window (`tail -5`, `head -n 20`) pass; each `;`/`&&` segment is judged on its own | the obvious way around `read-guard` — `cat` in Bash |
| `guard-subagent.sh` | `PreToolUse(Agent\|Task)` | a per-session ceiling on subagent spawns (240); an explicit `model` above the agent's own (its `model:`, else `CLAUDE_CODE_SUBAGENT_MODEL`) is dropped from the call, so the agent runs on its definition; an `effort` above its `effort:` (else `CLAUDE_CODE_SUBAGENT_EFFORT`) is dropped the same way (2.1.292 added the parameter) | unattended fan-out; an Opus session handing its own model to a Sonnet or Haiku agent |
| `turn-guard.sh` | `SubagentStart`, `PreToolUse`, `PostToolUse` (empty matcher; leaves at once when the payload has no `agent_id`) | for a subagent whose definition has `maxTurns`: counts the model responses of the current run in the subagent's transcript (distinct `message.id`, one read, only the tail since the last call), names the limit at the start, warns after turn `maxTurns-2`, and on turns `maxTurns-1` and `maxTurns` refuses every tool call except `SubagentHandback` with `TURN LIMIT`; marks the agent so that `subagent-evidence` lets the forced report through. Never answers `allow`, carries no `onFailure`. `agent-def.sh` is the definition lookup shared with `guard-subagent.sh` | a subagent cut at its turn limit hands back nothing: "It was still calling tools and had produced no report" |
| `git-guard.py` | `PreToolUse(Bash)`, Monitor commands included | destructive git and the project's ` ```deny ` prefixes, parsed per segment; a commit, tag or `gh pr`/`issue` whose message carries tool attribution | `git stash` / `reset --hard` / force push to "make progress"; a prefix deny rule alone misses `git -C . stash` |
| `fullrun/engine.py` (`cc-fullrun`) | from `night.sh`, by hand | budgets with process-group timeouts, a memory budget on the sampled peak of the group, postconditions, a canary shard before the fan-out, a census of every test, leftovers counted | sixteen shards burning fifty minutes each on a cause already fixed; a suite run 16×16×3 times |
| `pertask/cli.py` (`cc-pertask`) | `/plan` at `T00`, `/run` at the close, before a push; by hand | the ledger of the gate set: `record` runs a gate command and stores its result with a fingerprint of the tracked tree; `status` exits non-zero while a command has not run on the tree as it is now; a green run on an unchanged tree prints `FRESH` and is not repeated. Before a mark nothing of the gate set runs — only the task's verify command and the unit tests of the touched module. `run` is kept for plans that already carry it | a three-minute suite before every `[x]`: in nine measured projects running checks cost 2–40× the writing of the code |
| `sessiontime/cli.py` (`cc-sessiontime`) | from `/run` when a plan closes, by hand | reads the session transcripts and agent transcripts of the plan's window (the first to the last commit of the plan file, or `--from`/`--to`) and prints where the time went: product code, test code, runs, records, docs, reading, by the main session and by agents; runs per task; the unclassified share with its longest commands; one `timing:` line for `## Log`. A background run counts as a run. Cannot measure: the line says why, exit 0 | seven per-project timing scripts that diverged and disagreed; a share of runs nobody can compare between projects |
| `cleanup/cli.py` (`cc-cleanup`) | from `/run` when a plan closes, from `night.sh`, by hand | `--plan`: deletes the plan's scratch directory and the `delete` entries of its `## Leftovers`, keeps what the acceptance criteria name and the `keep` and `evidence` entries, refuses anything tracked, outside the repository, behind a symlink, or a worktree that is dirty or unmerged. `--report`: sizes of scratch, worktrees, untracked and ignored paths, and untracked files over `CC_CLEANUP_MIN_MB`=50 that a `zlib` sample shrinks to under half; it deletes nothing and exits 0 | downloads, virtual environments, trial installs and raw datasets left behind by finished plans until the disk is full, and nobody knowing which of them is safe to delete |
| `plan-pick.sh` | from `stop-guard.sh` and `session-start.sh` | the plan both act on: the first running plan with an open task line, else a running plan with no open task touched within `CC_STOP_GUARD_FRESH` minutes (120) | a plan finished a week ago and left `running` taking every stop of the session, and an open HUMAN acceptance line counted as work |
| `integrity-check.py` | from `stop-guard.sh` | shortcuts in the diff since the plan started: suppressions, weakened configs, deleted tests, constant assertions added to tests, a lowered floor; binary files skipped, the scan stops after `CC_INTEGRITY_SECONDS` (15) without blocking | "all green" bought by switching the checks off; a Stop hook busy for minutes on the assets of a game repository |
| `subagent-evidence.sh` | `SubagentStop` | reads the subagent's transcript and counts real tool calls by name; "found it in src/x.py:12" with no Grep/Read, "12 passed" with no Bash and no `COMMAND:`, "NOT FOUND" with no search → `decision: block` and the agent goes back to work; one retry, then it steps aside | "I did it" with zero tool calls — a subagent's lie is caught by its transcript, not by its wording |
| `guard-model-switch.sh` | `PreModelSwitch` | asks for confirmation when the context is over 40k tokens | `/model` mid-session means rebuilding the whole prompt cache |
| `notify.sh` | `Notification`, and from stop-guard | desktop notification | you learn when the model is genuinely stuck or genuinely finished |

`worktree-gc.py` (`SessionStart`: startup/resume/clear, in the background): removes worktrees that are clean, idle for `CC_GC_MIN_IDLE_HOURS`=6, unlocked, not the current directory, and whose HEAD is an ancestor of the base branch, then drops their merged branch; deletes `.claude/scratch/` entries untouched for `CC_GC_SCRATCH_DAYS`=7. Never uses `--force`. `python3 ~/.claude/hooks/worktree-gc.py [--dry-run] [--repo DIR]` runs it by hand and prints what was kept and why. Removes: worktrees and scratch piling up after delegate and `isolation: "worktree"` runs. It works by age; what a plan declared as its own is removed at the plan's close by `cc-cleanup --plan`, without waiting.

Why `PreToolUse` and not `SubagentStart` for the spawn ceiling: `SubagentStart` output only supports `additionalContext`, it cannot deny a spawn. Why stop-guard is a command and not a prompt hook: prompt hooks on `Stop` exist (2.1.274, 2.1.294), but a command costs zero tokens and zero latency and decides the same way every time. Why the four PreToolUse guards carry `onFailure: "block"` (2.1.295) and the Stop, SubagentStop and SessionStart hooks do not: a guard that cannot start, times out or exits non-zero must refuse rather than wave the call through (checked live on 2.1.316: "failed; blocking because onFailure is \"block\""), while the same failure on a Stop or SessionStart hook would keep a session from stopping or starting.

Why `turn-guard` refuses the call in `PreToolUse` instead of rescuing the report in `SubagentStop` or only warning (checked 2026-11-12 on 2.1.322, evidence in `docs/tech/claude-code-subagent-turns@2.1.322.md`): at the limit the agent is cut with no wrap-up turn and `SubagentStop` does not fire (E2, E3), so after the cut there is no moment at which a hook could act. A `PostToolUse` note alone was refused by the agent as text that arrived inside a tool result (E7); a refusal of the call itself on turn `maxTurns-1` left it one move, and it used that move for the report (E8). The note is kept because an agent told at `SubagentStart` where `TURN LIMIT` messages come from obeyed it in five live runs of five (N15) and then reports a turn earlier; the refusal is what holds when it does not. Two turns are reserved because the refusal costs one: refused on turn `maxTurns-1`, the agent reports on turn `maxTurns`; an agent that ignores the refusal and repeats the call is still cut (N14). The hook has no `onFailure`: broken, it must not stop every tool call of every subagent, and the worst case is the behaviour before it existed. The limit is per run: a resume gives the same number of turns again (E1) and `SubagentStart` marks the new run (E6), but its `additionalContext` does not reach a resumed agent (N16), so the note and the refusal themselves say that a later message from the caller starts a new run. An agent with no definition, with no `maxTurns`, or with `maxTurns` of 2 or less is left alone.

### `skills/` — nine procedures

Only their descriptions live in context (under 1536 characters all together); the body loads on call.

| Skill | Called by | What it guarantees |
|---|---|---|
| `/intake` | you, once per repository | `docs/PROJECT.md`: the capability ledger (`included/available/absent/removed`; no row means `absent`, dormant code is not a requirement), the "decided by the agent" list, gate checks and the command for the unit tests of one module, the row `Test coverage level` (`critical` by default: tests for critical code and fixed bugs only; `standard`; `release`) that the contract, `/plan`, `/run-task`, `/run`, `/test`, `/task`, `/verify-task` and the task-tree validator read, what may run unattended |
| `/task` | you / the model | a task directory in the tree's format, vocabulary and language taken from `tasks/README.md`, questions asked once, `check.py` at zero problems |
| `/plan` | you / the model | `task.txt` → `PLAN.md`: VERIFY → acceptance criteria, `+` → tasks, `−` → boundaries, DEPENDS → a dependency check; `T00` is the baseline and measures each gate command; every task carries its verify command — for a logic task its own test or the unit tests of the touched module, never a gate command; a plan of changes without logic gets no heavy-suite task; it ends with `/clear` + `/run` |
| `/run` | you / a hook | one task at a time, `[x]` only after the check, a commit per task, before a mark only the verify command and the unit tests of the touched module, the gate set once when the plan closes (`cc-pertask record`, then `cc-pertask status`), the `timing:` line of `cc-sessiontime` goes into `## Log`, `done` only when the artefact exists in the repository, `BLOCKED.md` instead of a stub, `verify:` never touched |
| `/run-task` | `worker`, or you for a single task | what one task reads, does, verifies, marks and logs — then stops |
| `/test` | you, before a release or when coverage is missing; a plan task that names what to cover | by hand: reads the code and the existing tests, proposes what to cover by risk and whether to raise the level, writes after agreement; every test seen red before it passes, a mutation proving each guard can fail, `scripts/coverage_gate.py` wired at `standard` and `release` so the floor can only rise, and a one-off `mutmut`/`stryker` audit (by hand, never a gate) whose surviving mutants become tasks; `/test prune <TEST-AUDIT.md>` executes a removal list the owner agreed to |
| `/verify-task` | you, on a finished task (`disable-model-invocation`: the model cannot start it; `/run` lists what is ready) | a fresh context (`verifier`): `VERIFY.md` stating what this context did *not* do, reproduction from a clean state, reverse control by mutation, "what was not checked" |
| `/graphify` | you, once per repository | a local AST graph built with zero model tokens, refused outright when it would answer wrongly (submodules, empty extraction, under 20 nodes, over 25% `INFERRED`, under 30% file coverage), and only then wired into `.mcp.json` with a post-commit rebuild |
| `/diagnose` | the model after a failure / you | freeze → versions off the machine → the levels (environment, dependencies, logs, trace, state, measurements, debugger) → three hypotheses → documentation for the pinned version → third-party workarounds only in scratch → the advisor on split evidence → one fix plus a regression test |

Why `/verify-task` and not `/verify`: Claude Code 2.1.316 ships a built-in `verify` skill ("Run before committing nontrivial changes; bootstraps this repo's project verify skill if none exists yet"; 2.1.286: a project or user skill named `verify` is run right before committing). A user skill named `verify` shadows it: the session lists one `verify`. Observed on 2.1.316 with the old name installed (`disable-model-invocation: true`): a product-source change committed through `claude -p` called no `Skill`, and no `.claude/skills/verify/` appeared. Repeated after the rename, with the built-in `verify` now listed beside `verify-task`: the same commit made two `git` calls, no `Skill` call, no `.claude/skills/verify/`. No deny rule is needed. The rename keeps the independent check out of the commit path either way and leaves the name to the built-in, which never touches `verify:`.

### `agents/` — seven roles

| Agent | Model | Context | For what |
|---|---|---|---|
| `Plan` | opus, high | with CLAUDE.md | architecture: step-by-step design, critical files, trade-offs; read-only; overrides the built-in one |
| `Explore` | haiku | without CLAUDE.md | overrides the built-in one: since 2.1.198 the built-in Explore inherits the session's model (Opus ceiling), and since 2.1.284 it inherits it even for an unrecognised model id |
| `scout` | haiku | without CLAUDE.md | "where the code lives" — paths and lines, changes nothing; carries the four `mcp__graphify__*` tools, which resolve to nothing where no graph was built |
| `test-runner` | sonnet, low | without CLAUDE.md | runs tests, returns only the reasons for failures. Not Haiku: an invented "12 passed" does not self-correct, unlike an invented path |
| `researcher` | sonnet, medium | without CLAUDE.md | an unfamiliar subsystem, documentation for the pinned version, links instead of paraphrase |
| `reviewer` | opus, high | with CLAUDE.md | adversarial review of significant changes, `FILE:LINE → what breaks` |
| `verifier` | sonnet, high | with CLAUDE.md | independent acceptance through `VERIFY.md`, the only one that sets `verify:` |
| `worker` | sonnet, high | with CLAUDE.md | one plan task in a fresh context, two lines back; only in delegate mode |

Every agent ends with a line like `TOOLS USED: Grep:3 Read:2`; a hook compares it against the transcript. Haiku is kept only where a lie self-corrects on the next step: a path from scout is read immediately by the main session, so an invented path fails at the first Read.

There is deliberately no `builder` agent: implementation is done by the main session, which has a warm cache and the whole context. A subagent exists to isolate noise, not to write code.

### `statusline.sh`

`alpha  Sonnet 5/medium  ctx 43%  5h 62%/38m  7d 88%  cache cold:ttl_expired_5m 84k  hit 91%`

Reads the status-line JSON: `rate_limits.five_hour/seven_day`, `prompt_cache.warm/ttl/hit_ratio/last_miss_cause/recache_tokens_if_cold`, `context_window.used_percentage`. All of it first-hand, from Claude Code itself. `cache cold:<cause>` comes from the closed set `system_prompt_changed | tools_changed | model_changed | messages_rewritten | ttl_expired_5m | ttl_expired_1h`.

### `night.sh`

`cc-night tasks/10-x/03-y` (a task directory resolves to its `PLAN.md`) or `cc-night docs/plans/<slug>.md` → the plan goes `running`, the pause file is cleared, then `claude --dangerously-skip-permissions --effort high --settings '{"autoContinueAtUsageLimit":true}' "/run …"`. Sandbox without production credentials only — your choice, your responsibility.

It refuses before starting, and says which of these it is: the file has no front matter (a document *about* the work is not a plan *for* it); `status:` is `paused` — a previous run ended with `NEED_HUMAN`, so read `## Log` and `BLOCKED.md` and settle that first; `status:` is `done`; there are no `- [ ] T## … — verify:` lines, only prose bullets; or every task is already `[x]`/`[!]`. Each refusal is exit 1, before a single token is spent.

Why that matters more than it looks: `/run` and the Stop hook count `- [ ] ` lines. Hand them a checklist with no verify commands and the hook has nothing that can ever be closed — it would block the turn until the ceiling, on a file that was never meant to be executed.

### the standalone scripts

| Script | When | What it does |
|---|---|---|
| `install.sh` | by hand | backup → copy → merge `settings.json` (your `permissions`, `env` and other people's hooks survive; the harness's own keys win, and the diff is printed) → syntax checks. Repeatable: a second run does not duplicate a hook. `CC_BIN_DIR` decides where `cc-night` lands — set it to a directory that is actually in your `PATH`. |
| `uninstall.sh` | by hand | removes only the files this checkout owns and restores the backup, checked against `MANIFEST.txt` |
| `selftest.sh` | by hand | ~290 checks on a checkout (more against an installed copy); writes nothing outside a temporary directory |
| `graph-setup.sh` | `/graphify`, or by hand | builds the code graph and decides whether it is fit to expose; `--stats <graph.json> [code-files]` prints the verdict for an existing graph without touching anything |
| `advisor-check.sh` | after installing | one `ping` through `--debug-file`, then `ENABLED — claude-opus-5` or the ordered list of reasons it is off |
| `advisor-stats.sh` | by hand | how often the advisor fired and how much context each call forwarded, from `~/.claude/projects/*.jsonl` |

### speaking outside the repository

A pull request, an issue, a review reply and a commit message strangers will read are all places where the user's name is on the text. The contract draws one line there and `docs/PROJECT.md` §8 holds the fact behind it:

- **Never in his voice.** The session drafts; the user sends. It does not post, comment or reply on his behalf, so it is never a party to that conversation.
- **Neither announces nor denies.** Nothing about the tooling goes into a commit, a body or a comment unprompted — and there is nothing to strip: `attribution` sets the commit trailer and the PR line to empty and `sessionUrl` to `false` (`includeCoAuthoredBy: false` alone left the session trailer of cloud and Remote Control sessions on), and `git-guard` refuses a commit or PR whose text still carries one. Asked directly, the session answers nothing and hands the question to the user with its draft. Silence that nobody notices is one thing; an answer engineered to mislead is another, and the harness does not write the second.
- **Never claims his understanding.** "I reviewed this", "my reasoning was" are his sentences. Where a reason exists in `PLAN.md`, `## Log`, `DECISIONS.md` or `VERIFY.md` it is quoted with its source; where none exists the session says so, which marks exactly the places he has to read the diff before sending anything.
- **§8 is quoted, not invented.** It records what the receiving repository's own `CONTRIBUTING.md`/`AGENTS.md` demands: `none`, or a wording inserted verbatim. `_unanswered_` on an external target stops a pull request being opened at all — the safe failure.

### `project-template/`

Copied into a new repository: `AGENTS.md` (40 lines, for every agent) + `CLAUDE.md` = `@AGENTS.md`; `docs/PROJECT.md`; an example `.claude/rules/*.md` with `paths:`; `scripts/project_check.py`; and `tasks/` with README/PROTOCOL/GOAL/ROLES/DECISIONS plus a generic `check.py` (vocabulary from README/ROLES/GOAL, bilingual markers, `path:line` reference checking).

## 3a. How a plan is executed — one long session

The decision: `/run` works in one session for the whole plan, with no `/clear` and no manual `/compact` between tasks, and no restart per task. The model's context (up to 1M) is the memory of *why*: a decision made in T03 is known in T17 directly, not through a paraphrase in the Log. The second mode, `/run … delegate` (a coordinator plus one `worker` per task), is only switched on by the word "delegate".

| Mode | What holds state between tasks | What grows | Price |
|---|---|---|---|
| one session (default) | the session's context + `PLAN.md` | the history: up to the model's limit, then compaction | more cache resent with every task; an attention grey zone in a very long context |
| `delegate` | `PLAN.md`; the coordinator keeps one line per task | the coordinator's context, slowly (~100–300 tokens per task) | every worker is a cold start of 10–20k tokens of cache write with zero memory of earlier tasks |

The honest arithmetic. A hundred tasks in one session grow the context to hundreds of thousands of tokens, and every turn resends all of it as a cache read. A hundred cold starts cost 1–2M tokens of cache write, but not one task remembers the previous one. The first is more expensive in read tokens, the second in lost *why* and in repeated mistakes that memory would have prevented. This harness chooses memory and then makes it as cheap as possible:

- noise never enters the context: search goes to `scout`, tests and builds to `test-runner`, documentation to `researcher`; the main session keeps the summary and the `TOOLS USED` line;
- `compress-output` collapses repeats and cuts long output (the full text goes to `.claude/scratch/`), `read-guard` refuses whole-file reads;
- `promptCacheTtl: 1h` — a pause of up to an hour between turns does not drop the cache; switching model or effort mid-run is forbidden by the contract, because that does drop it;
- `autoCompactWindow` is unset, so compaction does not arrive before the model's limit; when it does, `session-start` (`source: compact`) brings back the plan, the counters and the tail of the Log;
- the plan itself is the single source of truth: `## Decisions`, `## Assumptions`, `## Log`, the task's `NOTES.md`, `docs/PROJECT.md`. Even after compaction the *why* is recovered from files, not from memory.

## 4. How this addresses the three complaints it was built against

**"Questions in the middle of a task."** The mechanism: `/intake` and `/task`/`/plan` collect everything through `AskUserQuestion` in batches of up to 4; the contract forbids asking once a plan is `running`; a fork becomes a choice plus a line under `## Assumptions`; the only exit is `NEED_HUMAN`, and only when every remaining task is blocked. Sections 4 ("decided by the agent") and 5 ("what may run unattended") of `docs/PROJECT.md` answer most future questions in advance.

**"It did two tasks and stopped."** Three layers: the contract; `stop-guard` (deterministic, the documented Stop-hook `decision: block`); and `/goal` — built in, typed by you before you leave, internally also a Stop hook but with retries on API failures (1/5/15 min) and waiting out a usage-limit reset. `autoContinueAtUsageLimit` plus `session-start` cover the limit and compaction. The `T00` baseline separates its own failures from pre-existing ones — otherwise the model spends the night "fixing" what was already red.

**"Tried, failed, try again."** `retry-guard` catches the second identical failed command — exactly the moment of "edited the file, the same command failed again"; `/diagnose` is a protocol with a mandatory `ROOT CAUSE:` + `EVIDENCE:` before any edit, versions read off the machine, documentation for the pinned version, and workarounds reproduced in scratch first; `/advisor` (Opus) when the evidence is split. The task tree adds reverse control: a check that was never red does not count.

**Fewer mistakes in general.** From the task tree: `done` means the artefact exists; an OUTCOME outside the repository is not closed by the executor; `verify:` is set by another context that records what it did not do; a `−` line in SCOPE is a boundary; `BLOCKED.md` instead of a stub; every number carries a source. Plus: a capability ledger (so nothing extra is built out of dormant code), a ban on `stash/reset/clean`, and architecture expressed as a check (`import-linter`) rather than a paragraph.

## 5. Where the tokens are saved

The cost model: **context is rent, paid on every turn.** Whatever entered the window is resent with every later request until `/clear`. So the levers are at the entrance to the window and at session boundaries, not on the model's output.

| Lever | Mechanism | What it buys |
|---|---|---|
| The cache stays warm | one model and one effort per session; `guard-model-switch`; `/output-style` instead of editing CLAUDE.md mid-session; `tools_changed` closed in 2.1.267 by deferred tool descriptions | a cache miss means the whole history uncached. The miss cause is visible in the status line |
| 1-hour TTL for subagents | `subagentPromptCacheTtl` | by default subagents, forks and compaction get 5 minutes, so every relaunch paid for the cache write again |
| Session boundaries | `/clear` between unrelated jobs (0 requests), `/compact` before leaving (while it is still warm), `/rewind` instead of arguing; the plan on disk survives all of it | `long_context` and `cache_miss` are two of the five cost behaviours `/usage` can show |
| Memory instead of a compaction threshold | `autoCompactWindow` unset; one session per plan | in tokens, a turn at 900k costs three times a turn at 300k even from cache — but losing the thread after compaction costs more, in rework. The context is kept small not by a threshold but by noise going to subagents and hooks trimming output |
| What gets into the window at all | `read-guard` (a window, not a whole file), `compress-output` (logs collapsed, long output to a file), `MAX_MCP_OUTPUT_TOKENS`, subagents with `omitClaudeMd` for noise | every line of output lives in the window until `/clear` |
| Cheap models where they suffice | `Explore`/`scout` on Haiku; `test-runner` and `researcher` on Sonnet; `SUBAGENT_MODEL=sonnet` | since 2.1.198 the built-in Explore would otherwise run on the session's model |
| Fan-out under control | `MAX_CONCURRENT_SUBAGENTS=5` (was 20), depth 2, `guard-subagent` at 240/session, workflows `small`, ultracode off, keyword trigger off | `subagent_heavy` and `high_parallel` are two more of the five |
| A reasoning ceiling | `maxEffortLevel: high`, `effortLevel: medium` | "Higher effort … uses your limits faster" — Claude Code's own wording |
| Not Opus by default | Sonnet plus an Opus advisor | the separate weekly Opus window is not burned on routine |
| Observability | the status line, `/usage` (five behaviours with a 10 % threshold, top subagents/skills/MCP, and the weekly Opus window the status line cannot show), `/cost`, `/skill-doctor`, `/insights`, `advisor-stats.sh` | measure first, then tune. Without this, tuning is guessing |

What this harness does **not** do, stated plainly: it does not compress the model's output tokens (caveman styles are a net loss for a profile where the spend is in cache and input); it does not count dollars (meaningless on a subscription); and it promises no percentages — your own `/usage` will show them after a week.

## 6. What you do by hand

- Once per repository: `/intake`, and copy `project-template/`.
- New work: `/task`, answer the questions; `/plan`, answer; `/clear`; then `/run` or `cc-night`.
- Before leaving for the night: `/goal all tasks in <PLAN.md> are [x] or [!]` — belt over braces.
- In the morning: `## Log`, `## Assumptions`, `BLOCKED.md`; `/verify-task` on what was closed; `python3 tasks/check.py`.
- Once a day: `/usage` — which of the five behaviours is above 10 %; once a week: `/skill-doctor`, `/insights`.
- When your own habits change: edit `~/.claude/CLAUDE.md`, not the project's `CLAUDE.md`.

## 7. Limits

- `retry-guard` only sees an identical command; "edited it and a different one failed" is caught by the contract alone.
- `stop-guard` checks the fact of `[x]`, not its quality: if the model marks `[x]` without the check passing, the hook will not notice — `/verify-task` and the morning `## Log` will.
- `read-guard` and `bash-read-guard` cover Read and the plain shell read; a file can still arrive through a language runtime (`python -c 'print(open(...).read())'`), and then `compress-output` is what trims it. There is no full impermeability and there will not be — hooks lower the frequency, they do not eliminate.
- The overnight `--dangerously-skip-permissions` is not a harness without a sandbox; it is a risk.
- Everything was measured on 2.1.272 and re-checked on 2.1.316 (`docs/upgrade-2.1.316.md`). Later releases change hooks and caching every week (2.1.257–2.1.271 carried more than twenty cache changes); after an upgrade, run `/skill-doctor` and `/doctor prompt-audit` (2.1.283: stale prompting patterns in CLAUDE.md, skills and agents), check hook status in `/hooks`, and read the changelog range the way `docs/upgrade-2.1.316.md` did.

## Deny rules and the git guard (checked 2026-10-05, Claude Code 2.1.289)

| Question | Answer | Evidence |
|---|---|---|
| Do `permissions.deny` rules hold under `--dangerously-skip-permissions`? | yes | `claude -p "… git stash list" --dangerously-skip-permissions --settings '{"permissions":{"deny":["Bash(git stash:*)"]}}'` → "Permission to use Bash with command git stash list has been denied." |
| Is a prefix rule enough? | no | the same run with `git -C . stash list` was allowed: the rule matches the start of the command |
| What closes the gap | `hooks/git-guard.py` (`PreToolUse(Bash)`) | parses every segment of the command, skips `-C`/`-c` and other global options, env assignments and wrappers; refuses stash, `reset --hard`, `clean` (but `-n`), `checkout -- …`/`restore .`, force pushes (`-f`, `--force*`, `+ref`), `--no-verify`/`commit -n`, `core.hooksPath`; plus the prefixes a project lists in a ```` ```deny ```` block of `docs/PROJECT.md` §5 |
| Do the guards and deny rules cover the Monitor tool? (checked 2026-11-02, 2.1.316) | yes, both | a `Bash`-matcher PreToolUse hook receives Monitor's shell command with `tool_name: "Bash"` (probe payload `{"tool_name":"Bash","cmd":"git stash list"}`), so `git-guard` refused it; with `disableAllHooks` the deny rule refused it as "Permission to use Bash with command git stash list has been denied." The guards also accept `tool_name: "Monitor"` in case a later release stops relabelling it. Hooks may refuse or ask on Monitor commands but not rewrite them (2.1.314), so `compress-output` stays Bash-only |

The deny list in `settings.json` stays as the first layer: it costs nothing and holds even when hooks are disabled. `install.sh` merges it into an existing `permissions.deny` (union), never replaces the owner's rules.
