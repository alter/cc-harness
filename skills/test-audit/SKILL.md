---
name: test-audit
description: Periodic review of an existing test suite — why it is slow, which tests are redundant or pointless, how to speed up the ones that must stay, and which tests can safely run in parallel. Measured, not guessed — timing from JUnit, flakiness from run history, order and parallel probes. Writes TEST-AUDIT.md with a removal list for the owner; findings become tasks, the audit itself deletes nothing. Runs at every milestone, every 7 nights, and when the fast tier doubled or the full tier went over budget.
argument-hint: [report dir, default: next to the running plan]
---

# /test-audit

This is a review of the tests, not of the code. It does not delete, skip or rewrite a test. It produces evidence, findings and a `## Removal list` the owner can agree to line by line; the review loop of `/run` turns the CONFIRMED findings into tasks, and `/test prune` executes the agreed list.

Delegate the whole job to the `test-auditor` subagent (Opus, fresh context) with the report directory: the place where `FULLRUN-*` reports live (next to the plan or the milestone task).

## Data, measured first

Measure in a throwaway copy, never in the working tree: `git worktree add <tmp dir> HEAD`, run the full tier and the probes there with `--out <report dir as an absolute path>`, then `git worktree remove --force <tmp dir>`. Test runs write files (reports, state, caches); in the copy they disappear with it. The copy holds the last commit: uncommitted changes are not measured — say so in the report when `git status` is not clean.


- **No full run yet?** Run the full tier once (`cc-fullrun --out <report dir>`, or `python3 <harness>/fullrun/engine.py`) before anything else; an audit without a measured run is opinion.
- **Full run history**: `FULLRUN-*.tsv` (status and seconds per command), `FULLRUN-*.md` (census, time), `FULLRUN-*.tests.json` (outcome per test).
- **Time per test**: `python3 ~/.claude/fullrun/timing.py slowest --report '<report glob from §6>' --top 30`.
- **Flaky tests**: `python3 ~/.claude/fullrun/timing.py flaky --dir <report dir> --runs 10`.
- **Census**: the `## Census` lines of the latest full run — duplicates, overlap, missing tests.
- **Probes**, only when `docs/PROJECT.md` §6 declares them: "Audit: run in another order" and "Audit: run in parallel". Their per-test outcomes are compared with the normal run: a test that passes in order and fails reversed or in parallel depends on another test or on shared state.

## Tests that use an external stateful resource

When the suite talks to a database, a queue or a bucket, add this lens before the four questions:

- **Isolation**: run "Audit: isolation between parallel workers" from §6 when declared. A failure names the shared resource; parallelism waits until it is fixed. Not declared → read how each worker gets its resource and say it is unproven.
- **Calls per test**: run "Audit: calls to the external resource per test" when declared and rank the tests. A test with tens or hundreds of calls is the first speed-up candidate; batching independent calls and building a read-only world once beat adding workers.
- **World building**: the share of a test's time spent creating its data against the assertions themselves. A fast builder that bypasses the service layer needs the equivalence test the template asks for — its absence is a finding.
- **Workers from memory, not from cores**: the full-run report has the peak memory of each command's process group. Recommended workers = (RAM × 0.75 − the resource's own memory) / peak per worker, rounded down. A box without swap gets no rounding up.
- **Distribution**: a resource per module with a distribution that spreads a module's tests across workers (pytest-xdist `--dist load`) clones the resource once per worker per module — a finding; `loadfile`/`loadscope` keep a module on one worker.
- **Leftovers**: findings "leaves N resource(s) behind" in the full-run report point at a missing sweeper.

## The four questions, each answered with evidence

1. **Why is it slow?** The slowest tests and the share of total time they take; for each, the cause read in its code: a real `sleep` or timeout, real network, a database or container started per test instead of per module, a fixture rebuilt every time, a large input generated on every run, a whole suite repeated (`-count`, `--reruns`, loops, shards that each run everything — the census says so).
2. **What is not needed?** A test that checks what another already checks (same code path, same assertion — cite both `path:line`); a test that cannot fail for any real defect (asserts a constant, a mock's own return value, wording); a test whose job a cheaper check does better (a type check, a schema validation, a linter rule, a property test replacing twenty examples). With a mutation report that names the killing tests, a test that kills no mutant another test does not is CONFIRMED redundant. Without one it is PLAUSIBLE until shown by hand in the throwaway copy: a stub by a break of the code under test that leaves the test green; a duplicate by the earlier test (`path:line`) and one break that turns both red, while no break you tried turns only the later one red.
3. **How to make the needed ones faster?** Concrete changes with the expected gain: a fake clock instead of `sleep`, a shared fixture at module scope, a transaction rollback instead of re-creating the database, a smaller generated input, moving a heavy test to the full tier.
4. **What can run in parallel, and with what?** Groups of tests that share no mutable resource — database, files, ports, environment variables, global state, time — proven by the static scan and by the parallel/order probes. A pair that failed a probe is named with the resource it shares. "Run everything with -n 16" is not an answer; groups are.

## Output

`TEST-AUDIT.md` next to the full run reports:

```
Auditor: <context>, <date>; data: <report files>; probes run: <list or none>.

## 1. Why it is slow
## 2. What is not needed
## 3. How to speed up what stays
## 4. What can run in parallel
## Removal list
- <path::test> | delete | <evidence>
- <path::test> | merge into <path::test> | <evidence>
## What was not checked
```

`## Removal list` is question 2 in a form that can be executed: one line per test — its id, `delete` or `merge into <id>` (the surviving test takes the one case it lacks), and the evidence. Only CONFIRMED candidates go on it; a PLAUSIBLE one stays in section 2. The only test that guards a piece of critical code — money, access rights, data that can be lost or corrupted, the project's own non-trivial logic — is never on the list, however weak it looks: that is a finding to strengthen it. No candidate: the section says `none`. The list is a proposal: `/test prune <TEST-AUDIT.md>` executes the lines the owner agreed to.

Every finding: `path:line`, the measurement or probe that proves it, CONFIRMED or PLAUSIBLE, and the direction. Findings go into the review loop; the audit itself changes nothing in the repository but `TEST-AUDIT.md` and the run reports in the report directory.

## When it runs

- `cc-night`, when the latest `TEST-AUDIT.md` is 7 or more days old, or the latest full run reports `fast_doubled=1` or `full_over_budget=1`.
- `/run`, when it closes a milestone (a `gate:yes` task).
- On request.
