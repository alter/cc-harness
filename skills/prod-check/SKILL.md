---
name: prod-check
description: Read-only readiness check of a service — a queue or log message or a retried write without an enforced idempotency key, a connection budget that does not fit the database's limit, missing or public metrics, secrets and authorisation on the client's side of the trust boundary, no backups, migrations or way to add an instance. A check, not a fix. Use before a production deploy task, from the review loop when a diff touches messaging or deployment settings, in the night run, or on request.
argument-hint: [diff | <path> | project]
---

# /prod-check

A check, not active work. It reports; the developer, or the agent that knows this project, fixes. It never moves the project onto a preferred server, broker, cache or platform, and it builds nothing: no endpoint, pool, pooler, cache, backup job or migration is written by it.

Scope from `$ARGUMENTS`: `diff` (default: the change since `T00`, or `HEAD~1`), a path, or `project` (the whole repository — the deploy task and the night run use it). The check reads code, build and deployment configuration, the plan's decisions and `docs/PROJECT.md` §11; it contacts no host and does not run the project's code.

Delegate to the `prod-checker` subagent (Sonnet, high effort, read-only) with the scope. It answers the five questions in its own instructions and cites `reference.md` (next to this file) for every reason.

## What applies where

- The first question — the idempotency key and the storage class — is asked in any repository that produces or consumes a message on a queue or a log, or retries a write to an outside system. It does not wait for a production target.
- The other four — the connection budget, metrics, the trust boundary, the minimum — are asked only when `docs/PROJECT.md` §11 names a production target. With the row absent, `none`, `n/a` or `_unanswered_`, each of them is answered in one line, `not applicable: no production target declared`, and nothing is read for it. A command-line tool or a library is asked for nothing.
- Numbers decide the severity only where the project declared them: §11, a `D<n>` line of the plan, the deployment configuration. Without declared numbers a finding is PLAUSIBLE and its direction is to declare them in §11.

## What happens to the report

- **CONFIRMED** findings become tasks for the implementer in the current plan (the review loop in `/run`): the DIRECTION line is the starting point, the WHERE line is the evidence. For a consumer the regression test is the implementer's to write: the same message delivered twice changes the state once.
- **PLAUSIBLE** findings go to `NOTES.md`, or to `## Log` when the plan has no task directory.
- **BLOCK** has two cases and no others: a message path or a retried external write that changes money or persistent state with no enforced idempotency key; and a declared connection budget that does not fit — instances × workers × pool above the database's limit less its reserve, with no pooler in between. The task that introduced it does not close, and a production deploy task does not start, until it is fixed or the owner records why it stays (`## Assumptions`, with the path).
- A `/prod-check project` task placed before a production deploy passes only with no BLOCK finding and no `_unanswered_` cell in §11.

## When it runs

- Before a production deploy: `/plan` puts a `/prod-check project` task in front of the deploy task.
- From the review loop, when the reviewed diff touches a message producer or consumer (in any repository), or — when §11 names a production target — server, pool or database connection settings, deployment or network configuration, or configuration that is shipped to the client.
- At night with scope `project`, when §11 names a production target or the code imports a message-queue client (`CC_NIGHT_PROD=0` turns it off).
- On request.

Neighbours: `/attack` attacks — it sends the request that goes around the front, reads the client bundle for a secret and reproduces what it finds; this check reads the same configuration for readiness and reproduces nothing. A slow query or a transaction held open belongs to `/pgsql-slow-queries`; a load of bulk data that does not fit in memory to `/bulk-data-check`. One spot can be two findings, with two directions.
