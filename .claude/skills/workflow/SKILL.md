---
name: workflow
description: How engineering work gets planned, checked and reviewed in this repository, independent of the feature — running the local checks and a local review before a push, triaging every review comment on a pull request into legit / BS / already-fixed / partly-fixed / incorrectly-fixed by checking each claim against current code, splitting a large pull request for CLI review, the merge protocol for stacked pull requests built by agents, the defect classes review keeps finding in an ORM (SQL assembled outside the dialect, unbound values, writes without a predicate, types guessed from values, tests that assert only strings, generated-code compatibility breaks), and choosing which model tier and effort runs which part of a multi-agent effort. Use when the user says "triage the PR comments", "are these review comments legit", "run a review round", "is this ready to land", or when planning a fleet of subagents or choosing a model for a task.
---

# Workflow

This is the index for cross-cutting process: how a pull request is checked, reviewed and landed, and how a multi-agent effort is staffed. It was ported on 2026-12-02 from the workflow skill of the consumer's mobile application repository (itself adapted from the consumer's web repository) and rewritten for a pure-Dart package. Where this repository has no equivalent of a step there, the reference says so.

| Reference | Purpose | Read it when |
| --- | --- | --- |
| `references/pr-comment-triage.md` | Local checks and a local review before a push, then triage of every review comment against current code, fixes for the legit ones, validation, a pause for the owner, and resolving threads without replying. | Asked to triage comments, address review feedback or run a review round. |
| `references/large-pr-cli-review.md` | Splitting a pull request of more than 150 files into batches for CLI review without false "missing symbol" findings. | A pull request is over the hosted review's file limit. |
| `references/merge-protocol.md` | Rules for landing pull requests built by agents: READY TO LAND with a matching commit, who verifies, stacked pull requests land bottom-up, when an issue may be closed by hand. | Landing a pull request built by another agent, or closing issues after a train. |
| `references/review-defect-classes.md` | The defect classes to hunt for in an ORM, each with the pattern, where it bites in this repository and a concrete way to look for it in a diff. | Reviewing or self-checking a pull request that touches the runtime, the generator or the schema front end. |
| `references/model-orchestration.md` | The advisor, teacher and student split, the effort table, session-budget rules, and the rules for running several agents on one machine. | Planning a fleet of subagents, choosing a model tier, or a session keeps hitting usage limits. |

## Non-negotiables

- Every reviewer claim is checked against the code as it stands today. It is neither accepted nor dismissed on the strength of the comment alone.
- A thread that asks to change what generated code looks like to callers, what SQL a query produces, or a recorded decision (`doc/decisions/`), on a pull request that is not about that, is reported as needs-decision and never changed unilaterally.
- A fleet runs its executors on a cheaper tier than the orchestrator that dispatches them.
- Every long-running agent prompt carries the finish-and-limit clause from `references/model-orchestration.md`, so a dying agent leaves a resumable worktree.
- No agent publishes, tags, or connects to a remote database (root `AGENTS.md` rules 2.1 to 2.3). Database behaviour is validated by the GitHub Actions jobs that run against a `postgres:17` service container.

## Shared-machine lock

Parallel agents share one machine, so heavy commands are taken in turn through a `mkdir` lock.

```bash
bash -c 'until mkdir /tmp/pfc-heavy.lock 2>/dev/null; do sleep 15; done; trap "rmdir /tmp/pfc-heavy.lock" EXIT; <command>'
```

`/tmp/pfc-heavy.lock` wraps `dart analyze`, `dart test`, `dart format` over the whole tree, the generator (`dart run bin/pfc_generate.dart`, `dart run prisma_flutter_connector:generate`) and `npm ci`.

Put the whole command in one `bash -c` so the trap always releases the lock. After a crash or reboot, check that the directory is not left behind before resuming agents.

## What the local checks prove, and what they do not

The commands are in section 4 of the root `AGENTS.md`. They run without a database. They prove that the code analyses clean, that the unit tests pass, and (on the version 2 branches) that the generator's output equals the checked-in client and analyses clean under strict casts, strict inference and strict raw types.

They do not prove anything PostgreSQL decides: whether the SQL is accepted, how a value round-trips, whether a constraint fires, whether a transaction isolates. Those are proven only by the integration and end-to-end jobs on GitHub Actions, on the pushed head. A pull request that changes SQL, codecs, relations or transactions lists "database jobs on head `<sha>`: <result>" under "How it was verified", or lists the behaviour under "Not verified".

## CI cost

Every push to a pull request runs workflows. Batch commits into coherent pushes when a job is slow, and give a new workflow path filters so that documentation changes do not start database jobs. The version 2 workflows have no branch filter on `pull_request`, because version 2 is delivered as stacked pull requests whose base is not `main`; the 1.x workflows run only on pull requests into `main` or `develop`, so a stacked pull request does not get them until it is retargeted.
