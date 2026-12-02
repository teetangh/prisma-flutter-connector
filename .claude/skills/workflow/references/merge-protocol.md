---
name: merge-protocol
description: The merge rules for pull requests built by agents — when one may merge, who verifies it, how a stack of pull requests lands, when an issue may be closed by hand, and how pull requests are bucketed by theme. Use when landing pull requests built by another agent, closing issues after a train, or planning how many pull requests a sweep should produce.
---

# Merge protocol for pull requests built by agents

Ported on 2026-12-02 from the consumer's mobile application repository. The central rule is the same: **the owner merges; no agent merges** (root `AGENTS.md` rule 2.6). An agent's job ends at "verified and ready".

## Declaring a pull request ready

- The builder marks a pull request ready with a comment whose body begins with `READY TO LAND` and names the head commit as a full 40-character SHA in backticks. The comment counts only when it comes from the account that built the pull request or from the owner. Quoted text and unrelated mentions of the phrase do not count.
- Compare the named SHA with the live head before anything else: `gh pr view <n> --json headRefOid`. A different SHA voids the comment; the pull request waits for a fresh one.
- A builder posts that comment only when its brief says it may comment on the pull request. Otherwise it reports "ready, head `<sha>`" to the orchestrator.

## Stacked pull requests

Version 2 is delivered as a stack (#109 ← #110 ← #111 at the time of writing).

- A stack lands **bottom-up**, in the order the tracking issue lists. A later pull request is never recommended first, even if it is green.
- When the bottom pull request merges, the next one is retargeted to `main` and its branch is updated with a **merge** of `main` (never a rebase with a force-push). Only then do the 1.x workflows, which are filtered to pull requests into `main` and `develop`, run on it for the first time. Read their results before calling it ready.
- A fix that belongs to a lower pull request is committed on the top branch when the lower one is otherwise accepted, so nothing needs restacking; the description of the top pull request says so.
- `Fixes #n` closes an issue only when the pull request merges into the default branch. In a stacked pull request, GitHub will not close the issue on merge; say so in the description.

## What the verifying agent does

The verifying agent is never the agent that built the pull request. It does three things and then reports to the owner:

1. Checks the pull request's claims against the diff and the current code (counts, paths, "what was run", the CI run it cites and the head that run was on).
2. Runs a medium-depth review with `pr-comment-triage.md`, using `review-defect-classes.md` for runtime, generator and schema changes.
3. Confirms the pull request is inside its limits: at most 150 changed files, no `node_modules`, no real schema, no change outside its stated file scope.

## Releases

Publishing is the owner's act (root `AGENTS.md` rules 2.1 and 2.2). The existing release workflow publishes `prisma_flutter_connector` when a version tag is pushed. Version 2 has no release process yet: its packages are `publish_to: none`, and the names and the publish plan are open (issues #105 and #106, `doc/v2/packaging.md`).

## Closing issues

- Close an issue by hand only when it is a duplicate, superseded, not an issue, or a verify-and-close item whose fix already shipped.
- Every manual close carries a comment with the evidence: the duplicate's number, the superseding pull request or tracker, the code reference that shows there is no defect, or the commit and command that prove the fix.
- Otherwise leave the issue to the merged pull request's `Fixes #<n>`.
- Only the orchestrator or the owner closes, edits or comments on issues. A builder does not, unless its brief says so.

## Bucketing

- Group findings into one pull request per theme. Do not open one pull request per finding.
- Name the issues a bucket covers in its body as `Part of #<n>`, so the tracking issue stays the index.
- Keep each pull request to at most 150 changed files; split by theme, not by directory.

## Verify

```bash
gh pr view <n> --json headRefOid,isDraft,state,baseRefName
gh pr checks <n>
gh pr view <n> --json headRefOid,author,comments \
  --jq '.headRefOid as $h | .author.login as $pr | .comments[] | select(.body | startswith("READY TO LAND")) | {commentAuthor: .author.login, prAuthor: $pr, createdAt: .createdAt, matchesHead: ([.body | scan("`([0-9a-f]{40})`") | .[0]] | first == $h)}'
```

This listing only narrows the candidates. Accept a comment only when `matchesHead` is true, the comment is newer than the head commit, and `commentAuthor` is `prAuthor` or the owner's account. Report which of the two it was.
