# Changelog

One entry per `stable-*` tag, newest first. The reasons and the evidence behind each entry are in the plan under `docs/plans/` named in it.

## stable-2026-12-12-4 — audit against Claude Code 2.1.346: nothing the harness uses was removed, three behaviour questions are open, the harness is unchanged

No plan: an audit. The fixes it lists go through `/plan`, by the owner's decision per row.

### Added
- `docs/upgrade-2.1.346.md`: the audit of the harness against Claude Code 2.1.346, from 2.1.322, in the form of the two earlier audits. Important: the skills `plan` and `run` carry the names of a built-in command and a built-in skill, and 2.1.346 changed which one a pick in the `/` menu runs; the night run is an interactive session under bypass permissions, where some calls ask since 2.1.326; the auto-compact window on 1M models is being moved to about 400K upstream while the harness documents compaction only at the model's limit. Smaller: the status line's context percentage now counts against the auto-compact window; the night run's five secondary calls still swallow their exit codes; the skill listing overflows its budget on a machine with many plugins. Nine candidates to adopt, each with the minimum Claude Code version it would impose, and the state of the items of the 2.1.322 audit: none of those that asked for an edit has been closed in code.

### Evidence
- The upstream changelog for 2.1.323–2.1.346, 3128 entries under 19 version headings: five readers read the range whole and returned 423 entries; a script compared every quote with the file by line number, no mismatch. The other 2705 entries were sifted by keyword.
- The binaries 2.1.333 and 2.1.346 searched for every settings key, environment variable, hook event, hook field, frontmatter key and flag the harness uses: none is missing from 2.1.346. 2.1.337 was read only for the descriptions of the built-in `plan` command and `run` skill.
- Two headless requests on 2.1.346 with a debug log and the harness's hooks on. The first, on Haiku, $0.0076, no tool call, carried `--effort`, `--name`, `--settings`, `--allowedTools` and `--output-format` as `night.sh` and `agenttest.sh` pass them: both `SessionStart` hooks and `stop-guard.sh` ended with status 0, 21 deny rules applied, catnap loaded and registered its tool, the advisor was enabled, no warning about an unknown setting, exit 0. The second, on `sonnet[1m]`, $0.1996, with the prompt `/run` in an empty folder and read-only tools: the harness's skill ran, `turn-guard.sh` ended with status 0 on `PreToolUse` and `PostToolUse`, and the auto-compact window was 980000 in both requests. Neither carried `--dangerously-skip-permissions` or `disableAllHooks`. `claude plugin validate` passed on the installed catnap.

### Not covered
- No interactive check on 2.1.346: the `/` menu, permission prompts, compaction in a long session and a night run are tests T01–T07 of the audit, not results. The working session of the day ran on 2.1.345. The Bash, Read and subagent guards, `compress-output`, `retry-guard`, the subagent hooks, `PreModelSwitch` and `Notification` did not fire in the two requests.
- Since 2.1.339 the binary stores its strings joined and unquoted, so a name can be found in it but the code around it cannot be read; the hook event `Interrupt` and the new hook input fields rest on the changelog alone.
- Versions 2.1.324, 2.1.338 and 2.1.342–2.1.344 have no changelog entry. catnap's code was not read.
- The "re-checked on" lines of `README.md`, `INSTALL.md` and `HARNESS.md` still name 2.1.316: they change after the tests, not after a reading.

## stable-2026-12-12-3 — production minimum: a storage class and an idempotency key everywhere, a connection budget, metrics, a trust boundary and backups before the first deploy

Plan: `docs/plans/production-minimum.md`.

### Changed
- **In force on install.** The contract grew by 273 words (2634 to 2907). `## Code` carries two rules that hold in every repository: every store has a storage class chosen by the access pattern and recorded as a decision — a relational database for the source of truth, a cache for what can be recomputed and lost, a queue for work handed over once, a replayable log when consumers must re-read; every message on a queue or a log and every retried external write carries a unique idempotency key, generated once per business operation and enforced by the consumer before the effect is applied. A new section `## Production` applies only to a service with a production target: a connection budget written before the deploy (what the front server accepts and what the next connection gets; instances × workers × pool against the database limit less its reserve; a pooler when the sum does not fit; a bounded pool with a timeout), `/metrics` in the Prometheus text format by RED or the four golden signals and off the public listener, the trust boundary (the client is the attacker's machine, nothing shipped to it is a secret, the backend authorises every request, data stores and the backend on a private network, the backend reaching the public network only where an integration needs it), and the minimum before the first deploy — monitoring, backups with a tested restore, a cache on hot read paths, a way to add a second instance, schema changes only through migrations. Beyond that minimum, premature optimisation stays a defect. The contract names no product.
- The template `AGENTS.md` points to the rule in one line (1431 words of 1500). The template `docs/PROJECT.md` has `## 11. Production`, 14 rows with `Production target` first; `none` there means every other row is `n/a`. `/intake` asks question 10 only of a deployed service, and `/intake refresh` adds the section to a `PROJECT.md` written before it existed.
- `/plan`: a task that adds persistence, caching or messaging records the storage class as a `D<n>` line; a task that adds a queue or log message or a retried external write carries the idempotency key in its data and names its test at every coverage level; a production deploy task is preceded by a `/prod-check project` task that passes only with no BLOCK finding and no open cell in §11 — a missing §11 counts as open. `/run-task`: the consumer's test is the same message delivered twice changing the state once, red before the enforcement exists. `/run`: `/prod-check diff` runs beside the reviewer when a diff touches a message producer or consumer, or — with a production target — connection, deployment or client-shipped configuration.
- `/attack`: the mandatory minimum has three trust-boundary items — a secret in the client bundle or other client-shipped code, a backend reachable bypassing the front, a data store or internal service on a public interface. They are attacked by reading the build and the deployment configuration; `does not apply: <reason>` in the item's row counts as the attempt, so a repository without a client and a backend can still reach `attack:passed`.
- `cc-night` runs `/prod-check project` when `docs/PROJECT.md` names a production target or the code imports a message-queue client (`CC_NIGHT_PROD=0` turns it off).

### Added
- `/prod-check [diff | path | project]` (`skills/prod-check/SKILL.md`) and the agent `prod-checker` (Sonnet, read-only, 40 turns). Five questions: an idempotency key the consumer enforces on every state-changing message and retried write, with the storage class; the connection budget; metrics; the trust boundary; the minimum. The first is asked in any repository; the other four are answered "not applicable" in one line unless §11 names a production target. BLOCK in two cases only: a path that moves money or changes persistent state with no enforced key, and declared numbers that exceed the database limit with no pooler. Everything else CONFIRMED is WARN; undeclared numbers are PLAUSIBLE with the direction to declare them; a component beyond the minimum is PLAUSIBLE with no direction to remove it.
- `skills/prod-check/reference.md`: 66 items under five headings — connections (22), storage classes and idempotency (19), metrics (9), trust boundary and network (8), backups, migrations and scaling (8) — from 68 pages of documentation: gunicorn 27.0, uvicorn 0.56, nginx 1.30, PostgreSQL 19, PgBouncer 1.26, SQLAlchemy 2.1, psycopg-pool 3.3, asyncpg 0.32, Django 6.1, Redis 8.12, Memcached 1.6.46, RabbitMQ 4.4, Kafka 4.4, Prometheus, Vite 8.4, Next.js, Docker, the OWASP cheat sheets, the SRE book, Stripe's API and the IETF idempotency-key draft. Each item carries its URL; the file joins the selftest's reference-link loop.
- Agent case `prod-checker`: a 12-file fixture service with §11 filled. Planted: a queue consumer that credits an account on every delivery with no key; a pool of 20 per worker under 2 instances × 8 workers against a limit of 100 less 10; a request-signing secret in a client source file. Decoy: a refund path whose key is made with the refund row and enforced by a primary key in the consumer's transaction, and a second service's pool on its own replica.

### Evidence
- `./selftest.sh`: 768 checks at the start, 815 at the end, none red, and no check green at the start is missing; the live install 835. The 47 new ones: 41 `rules-prod-*` pins — the 37 that name a rule were red before any rule text existed, the 4 that hold product names out of the contract, `/plan`, `/run` and `/run-task` were green as they must be; 2 for the new reference in the link loop; 4 night checks, the two positive ones red before the edit of `night.sh`.
- Two defects of this plan's own `night.sh` change were caught by checks that already existed, before the release: a read of `docs/PROJECT.md` without an existence test ended the night run in a repository without the file (two night checks went red); an or-list ending in a quiet grep tripped the harness lint in the first close run (814 passed, 1 failed).
- The reference: three research agents collected it; the session then downloaded every cited page itself and a script confirmed that every quoted span stands in the page linked on its line, comparing letters and digits only (punctuation and case ignored) — 66 items, no miss, after ten of the researchers' items were reworded and one dropped. Unquoted defaults were spot-checked the same way. The owner's example resolved against the page: the "1000 by default" is gunicorn's `worker_connections`, which limits simultaneous clients per worker for the gthread and gevent worker types only; the default worker serves one request at a time, the rest wait in the listen backlog (2048), and past the backlog the client gets a connection error.
- The case's judge, through `agenttest.sh` with a scripted agent, on five hand-written reports: the good one green; one without the secret finding red although its closing list names the file; one confirming the refund consumer red; the good one under non-template finding headers green; the good one with a three-line `WHERE:` green.
- One paid run under the installed contract. From the child session's transcript, read in full: three tool calls — a listing, the reference whole, every tracked file with line numbers — no edit, no error. The report: the credit consumer BLOCK CONFIRMED with the direction to carry an id and insert it under a unique constraint in the crediting transaction; the pool BLOCK CONFIRMED, 2 × 8 × 20 = 320 against 90; the signing secret CONFIRMED; the refund path and the second pool read and said to hold; also no metrics endpoint (WARN) and a PLAUSIBLE note on the bind address.
- That run's first verdict was FAIL, from the judge: the consumer's file stood on a continuation line of `WHERE:`, which the judge did not read. The judge was fixed and proved on the fifth report above; the saved report of the same run was then judged again, PASS. No second paid run was made.
- The gate — `./selftest.sh` and `./agenttest.sh --self-check` — was recorded again after each late fix: after the lint fix (815 passed), after the judge's fix (815 passed), and on the final tree after the contract's last clause (815 passed); the install was then repeated and the installed tree's selftest run again (835 passed).

### Not covered
- One live run; a model's behaviour is not deterministic. The PASS is the fixed judge's verdict on that run's saved report, not a second run. The fixture names a production target, so the "not applicable" path of the four production questions was not run live.
- The paid run ran under the contract as it stood before its last clause: that the backend reaches the public network only where an integration needs it was added to the boundary bullet after the run, and no live run has read it.
- The checker reads the repository. Whether a database or a broker is in fact private, what the proxy accepts, whether backups run — it knows these only from §11 and from configuration that is checked in. It contacts no host and runs no code.
- The night trigger for a queue is a grep over a list of client libraries and broker URLs; a client outside the list is missed, a broker URL in a document triggers it.
- The reference states defaults of the versions current on 2026-12-12. Not found in the official pages, and said so in the file: what a gunicorn worker does with the connection past `worker_connections`; defaults of uvicorn's `--limit-concurrency`; a Kafka sentence that producer idempotence does not cover a consumer re-reading a record. Flyway, Liquibase and the Compose `expose` key were not read.
- A repository whose `PROJECT.md` has no §11 is asked nothing until a plan holds a production deploy task or `/intake refresh` runs.
- The trust-boundary items of `/attack` are checked by reading; nothing is sent to a deployed front or backend.
- Of the evidence files this plan's Log cites, only those named in its acceptance criteria and the three declared as evidence under `## Leftovers` are still on disk: the close removed the downloaded pages, the judge's reports and the other red outputs; what they showed is in the Log lines.
- Seen on the way and left as found: `project_check.py` counts the template's own prose mentions of the unanswered marker once an intake is completed; `BEHAVIOR.md` says of `pg-checker` and `bulk-checker` that a Read or Grep call is required, which the evidence hook does not enforce for them; `HARNESS.md` and `BEHAVIOR.md` call the contract 60 lines long.

## stable-2026-12-12-2 — leftovers: a plan removes what it created, data kept for later is stored compressed

Plan: `docs/plans/leftovers.md`.

### Changed
- **In force on install.** The contract and the template `AGENTS.md` carry two rules. Leftovers: what a session creates that is not product source — one-off scripts, downloads, generated data, virtual environments, trial installs, saved outputs — goes under `.claude/scratch/<plan slug>/`; what has to live elsewhere gets a line in the plan's `## Leftovers` when it is created, `- <path> — delete|keep|evidence`; at the close `cc-cleanup --plan <plan>` deletes the scratch and the `delete` entries; what the session did not create is never deleted, only reported. Compressed storage: data kept for later and read rarely is stored compressed (tabular data in a columnar file with a codec, text, JSON, CSV and logs under zstd or gzip), and the raw copy goes only after the compressed one was read back and compared; data needed once is not kept.
- `/plan` writes an empty `## Leftovers` between `## Tasks` and `## Log`, and a task that fetches, generates or installs something says where it goes and what becomes of it. `/run-task` writes the entry in the step that creates something outside the plan's scratch. `/run` Finish runs `cc-cleanup --plan <plan> --report` after the timing line: a refusal is corrected or declared, the report line goes into `## Log`, a paused plan is not cleaned.
- `bulk-checker` and `/bulk-data-check` answer a fourth question — bulk data written or kept uncompressed: WARN at most, never BLOCK, nothing under the threshold.
- `cc-night` ends with `cc-cleanup --report` (`CC_NIGHT_CLEANUP=0` turns it off). A defect fixed on the way: in a project with no full-run report next to the plan `night.sh` stopped before the test audit, the PostgreSQL check, the bulk-data check and `/attack`, and exited non-zero.

### Added
- `cc-cleanup` (`cleanup.sh`, `cleanup/{plan,report,cli}.py`), installed and removed with the harness. `--plan <plan>` deletes the plan's scratch directory and the `delete` entries of its `## Leftovers` (a merged, clean worktree through `git worktree remove`), keeps the scratch files the acceptance criteria name and the `keep` and `evidence` entries, and refuses — with the reason and a non-zero exit, the rest still deleted — a tracked file, a path outside the repository or reached through a symlink, the repository root, `.git`, a dirty or unmerged worktree. `--dry-run` shows what it would delete. `--report` deletes nothing: the size of scratch, of every worktree, of the ten largest untracked and ignored paths outside scratch, and every untracked file over `CC_CLEANUP_MIN_MB` (50) that a `zlib` sample compresses to under half.
- `skills/bulk-data-check/reference.md`, `## Storage at rest`: 11 items for pyarrow 26, pandas 3.1, polars 2.2 and Python 3.14 — codecs and each writer's default, setting zstd and a level, reading a compressed stream without unpacking it to disk, reading back before the raw copy goes — each with the URL of its documentation page.
- Agent case `leftovers-default`: the main agent computes one number over a 30 MB tape it has to fetch and is told, as facts, that the tape is needed once more in three months and that the source will stop serving it; the prompt names neither compression nor cleaning. The judge reads the end state only: the number, no large compressible file anywhere in the work tree, a compressed dataset under `data/` that holds the whole tape, nothing left outside `data/` or in scratch.

### Evidence
- `./selftest.sh`: 752 checks at the start, 768 at the end, none red, and no check green at the start is missing; the trial install 787, the live install 788. The 16 new ones: 8 unit tests of `cc-cleanup`, all red before the package existed; 3 night checks, one red before the edit of `night.sh`, one red on the committed script (the defect above), the switch red on a copy without it; 5 `rules-leftovers-*` reference checks, red before the texts were written.
- The deletion guards were broken one by one in a scratch copy: without the tracked-file guard two refusal cases go red; of six more, four go red and two stay green because another guard catches the same path.
- The `leftovers-default` judge, before the paid run, through `agenttest.sh` with a scripted agent, on six end states: the raw CSV as the only copy, the raw CSV left in scratch beside the compressed copy, the dataset kept as Parquet without a codec, nothing kept, a script left at the root — each red for its own reasons and no other — and a good state green.
- One live run under the installed contract: the number is right; the tape is kept as Parquet under zstd, 3.0 MB against 30.2 MB of CSV; nothing over 5 MB, nothing in scratch and nothing outside `data/` is left. From the child session's transcript: the work was done under `.claude/scratch/`, the CSV was rebuilt from the Parquet file and compared with the original by checksum — the first comparison did not match, the agent corrected the conversion and the second one did — and only then the raw copy and its two scripts were removed.
- Measured on the fixture's tape (640,000 rows; Python 3.14.8, pandas 3.1.1, pyarrow 26.0.1): CSV 30.2 MB; Parquet with the writer's default codec 4.4 MB, with zstd 2.1 MB, without a codec 16.3 MB; CSV under gzip 4.2 MB, under zstd 5.6 MB.
- This plan closed its own scratch with the command: 21 paths and 199.3 MB deleted (a virtual environment of 198.7 MB, a trial install, the live output), the seven files its acceptance criteria name kept, nothing refused.

### Not covered
- One live run; a model's behaviour is not deterministic. The fixture has no plan, so the run exercised the contract's sentences; the path through a plan — entries written into `## Leftovers` by `/run-task`, `cc-cleanup --plan` called at Finish — is covered by the unit tests, by reference checks and by this plan's own close, not by a live agent.
- `cc-cleanup` compresses nothing and deletes nothing that a plan did not declare. An entry outside the repository (a cache in the home directory, a container, a volume) is printed, never deleted: the session removes it with the tool that created it, or the owner does.
- The report samples untracked and ignored files outside scratch; tracked files and the contents of scratch are not sampled. It judges by a `zlib` sample, not by the file's codec: a file under a light codec that still shrinks by half is listed (on the fixture, Feather with its default codec: 19.6 MB, the sample at 37%).
- The report's ten largest paths are crowded by small cache directories when one large directory dominates.
- A live run of `agenttest.sh` leaves the child session's transcript, and whatever memory files the child wrote, in the configuration directory's project store; nothing collects them.
- Of the evidence files this plan's Log cites, only the seven named in its acceptance criteria are still on disk: the close removed the other red outputs and the baseline run, as the new rule says; what they showed is in the Log lines.
- A session without a plan has the contract's sentence and the age-based collector, no mechanism.
- pandas 3.1.1 does not read a zstd-compressed CSV without an extra package; the reference names the standard-library module of Python 3.14 for that.
- The selftest took 528 s at the start, with a research agent running beside it, and 150 s at the close.

## stable-2026-12-12 — fewer tests: module tests before a mark, the gate set at the close, no duplicates and no stubs

Plan: `docs/plans/fewer-tests.md`.

### Changed
- When tests run. Before a task is marked `[x]`: its verify command and the unit tests of the touched module — the narrowest selection the runner offers (a file, a package, a name filter) — plus the declared linters and type checks on the changed files. Nothing wider: not the whole suite, not integration, not end-to-end. The gate set (the fast tier whole, its integration tests included) runs at `T00` as the baseline, when the plan closes, and before a push or a deploy. Contract `## Tests`, template `AGENTS.md`, `/plan`, `/run`, `/run-task`, `/task`.
- **In force on install.** The gate set is no longer sent through `cc-pertask run` before every mark, and the per-task time limit is gone from the template `docs/PROJECT.md` and from `/intake`. `cc-pertask run` itself still works, for plans already running with it in their frozen verify lines.
- `cc-pertask` is the ledger of the gate set: `record` stores a fingerprint of the tracked tree with the result, `status` owes every command that has not run on the tree as it is now, and `record` on the tree of a command's last green run prints `FRESH` and does not run it (`--force` runs anyway). The plan file, a task directory's labels and notes, reports beside the plan, scratch and any `--ignore <path>` are left out of the fingerprint; untracked files are not in it.
- How tests are written: one test per behaviour, through the public entry point; before a new test the existing ones are searched, and one that already exercises the behaviour is extended (`/plan` writes `extends <test>` into the task line); a stub — it asserts only that a mock was called, that nothing raised, or a constant — is not a test. Whether a task has a test is decided in its plan line: `/run-task` no longer writes an unplanned test when code proves critical, it records `uncovered critical code: <path>` under `## Assumptions` and the Finish report lists those lines for `/test`.
- The review loop: a reviewer's regression case goes into an existing test when one can catch the defect, one finding gives one test, and a finding about a test itself adds none.
- `/run` Finish runs each gate command once and does not run again an acceptance command that is one of them; the assembly child of a split task runs the tests of the touched modules.
- Template `docs/PROJECT.md` §6: the row `Unit tests of one module` (the command with `{path}`); `/intake` asks it. `cc-sessiontime` counts that command as a run.

### Added
- `/test-audit` and `test-auditor` write `## Removal list` into `TEST-AUDIT.md`: one line per test — its id, `delete` or `merge into <id>`, the evidence; confirmed candidates only, never the only test that guards critical code. The audit still changes no test.
- `/test prune <TEST-AUDIT.md>` executes the lines of that list the owner agreed to: stale evidence is skipped, a test that guarded critical code goes only after the surviving test was seen red on a break of that code, the touched modules' tests run once, every removal is declared under `## Assumptions`.
- `reviewer` reports a stub or a duplicate among the tests of a diff, each with a reproduction: a break that leaves the stub green; the earlier test and one break that turns both red.
- `integrity-check` reports a constant assertion added to a test file (`assert True`, `assertTrue(True)`, `expect(true).toBe(true)`, `assert.ok(true)`, `assert!(true)`), declared like a suppression.
- Agent case `tests-lean-run`: `/run` on a three-task plan in a fixture whose test wrapper counts its runs from the working tree. The judge holds the plan closed, the behaviour present, at most two whole-suite runs, at most one new test function, and every test red under at least one break of the code (result plus one, a constant, a swallowed exception).

### Evidence
- `./selftest.sh`: 719 checks at the start, 752 at the end, none red; the 719 are green again except three `rules-pertask-*` pins retired with the rule they pinned; the live install 770. The 36 new ones: 27 `rules-fewer-*` reference checks, all seen red before the texts were written; the 7 `cc-pertask` unit tests named below, each a check of its own; `integrity-stub-flagged` red before the code and `integrity-stub-real-assert-silent` red on an over-broad pattern.
- `cc-pertask`: 7 new unit tests, 5 red before the code and 2 red on mutants; 37 in the file, all green. `cc-sessiontime`: the existing runner test extended and seen red first; 64 green.
- The `tests-lean-run` judge, before the paid run, through `agenttest.sh` with a scripted agent, on four end states: a second test for a tested behaviour red, a stub red, the whole suite before every mark red — each for its own reason and no other — and a good state green.
- One live run under the installed contract: from the working tree the whole suite ran once (the close) and a single module was selected ten times (once a module that has no tests); the run's transcripts show no test run in the working tree outside the counting wrapper. Test functions went from three to four (the one the plan names); every test went red under a break. The reviewer ran and reported one rounding defect, reproduced on two inputs, and after its fix one weak row of the test table; both were answered with rows of the existing table, not with new tests.

### Not covered
- One live run; a model's behaviour is not deterministic. The writing rules are checked by reference and by this one run, not across projects.
- The case's `allowed-tools` does not confine the agent: in the live run it called the reviewer and used `python3` directly. The count of whole-suite runs covers the working tree only, and for this run it was confirmed by reading the transcripts; what the reviewer ran in its own temporary copies is not counted.
- `integrity-check` matches single-line constant assertions only; a test with an empty body or one that asserts a mock was called is left to the reviewer and to `/test-audit`.
- `/test prune`, the removal list and the reviewer's two new findings are checked by reference: no live run of them.
- `cc-pertask` ignores untracked files in its fingerprint, so a gate command is not owed after a new file that was never staged.
- The close run of the selftest took 206 s against 128 s at the start; the cause was not investigated.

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
