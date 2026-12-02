---
name: large-pr-cli-review
description: Split a pull request of more than 150 changed files into batches for a full local CLI review, when the hosted review skips it for size. Covers partitioning within the hourly review allowance, synthetic base and head commits built with git plumbing (GIT_INDEX_FILE and git commit-tree) so each batch sees the whole head tree and reports no false "missing symbol" findings, running batches in parallel worktrees outside the repository, and posting one consolidated comment.
---

# Large pull request CLI review

Ported on 2026-12-02 from the consumer's mobile application repository (which took it from the consumer's web repository). The source also covers a SonarQube export; this repository has no SonarQube project, so that part is not ported. The procedure was not run in this repository: the review CLI is not installed on the machine this file was written on.

**First choice: do not need this.** Pull requests here are capped at 150 changed files (root `AGENTS.md` rule 2.6) so that the hosted review can read them whole. Use this procedure only when the owner has accepted a larger pull request, for example a generator change that rewrites many checked-in generated files.

## 1. Limits this works around

The numbers are the ones the source file records for its plan. Limits depend on the plan and change; confirm them with `coderabbit review --help` and the vendor's documentation before planning.

| Surface | Limit the source recorded | Symptom | What to do |
| --- | --- | --- | --- |
| Hosted review | 150 files per pull request | A comment says the review was skipped for too many files | Review locally in batches of at most 150 files |
| CLI, one invocation | 300 files; five reviews per rolling hour | "Too many files", or the allowance is used up | At most four batches, leaving one review spare |
| CLI `--dir` | One directory per run | A large directory cannot be split; many directories need many runs | Build exact file lists with the synthetic commits below |
| Partial checkouts | Files outside the batch are missing | False "missing symbol" findings for code added elsewhere in the pull request | Keep the head tree whole; revert only the batch's files in the base |

## 2. Partition the changed files

```bash
coderabbit review --usage
git diff --name-only origin/main...HEAD | wc -l
```

Split `git diff --name-only origin/main...HEAD` into at most four batches of at most 150 files. Natural batches here: one per package (`packages/schema/`, `packages/runtime/`, `packages/generator/` without its checked-in client), the checked-in generated client (`packages/generator/test/golden/`), 1.x (`lib/`, `bin/`, `test/`), and everything else (documents, configuration, workflows). Record which files each batch covered.

## 3. Build synthetic base and head commits

For each batch, build a parent commit `C_base` in which only that batch's files are reverted to `origin/main`, and a child `C_head` whose tree is exactly `HEAD`'s. The diff between them is the batch, and every other file is present. Use a temporary index so the worktree's `HEAD` and `.git/index` are never touched.

```python
import os, subprocess, tempfile

def git(*args, **kw):
    return subprocess.check_output(["git", *args], text=True, **kw).strip()

head_sha = git("rev-parse", "HEAD")
head_tree = git("rev-parse", f"{head_sha}^{{tree}}")
base_sha = git("rev-parse", "origin/main")
all_files = git("diff", "--name-only", f"origin/main...{head_sha}").splitlines()

def pair(name, files):
    assert len(files) <= 150, f"{name}: {len(files)} files"
    fd, idx = tempfile.mkstemp(prefix="cr_idx_"); os.close(fd); os.remove(idx)
    env = {**os.environ, "GIT_INDEX_FILE": idx}
    subprocess.check_call(["git", "read-tree", head_tree], env=env)
    in_base = set(git("ls-tree", "--name-only", "-r", base_sha, "--", *files).splitlines())
    added = [f for f in files if f not in in_base]
    if added:
        subprocess.check_call(["git", "update-index", "--force-remove", "--", *added], env=env)
    if in_base:
        listing = git("ls-tree", "-r", base_sha, "--", *in_base)
        subprocess.run(["git", "update-index", "--index-info"], input=listing + "\n", text=True, check=True, env=env)
    base_tree = git("write-tree", env=env)
    if os.path.exists(idx):
        os.remove(idx)
    c_base = git("commit-tree", base_tree, "-p", base_sha, "-m", f"base for {name}")
    c_head = git("commit-tree", head_tree, "-p", c_base, "-m", f"head for {name}")
    assert sorted(git("diff", "--name-only", f"{c_base}..{c_head}").splitlines()) == sorted(files)
    return c_base, c_head
```

The final assertion is the proof that the batch is exactly the intended file list.

## 4. Run the batches in parallel, outside the repository

Each batch runs in its own temporary worktree so the runs do not share a working directory. Put the worktrees and logs under the scratch directory the orchestrator gave you, never inside a checkout.

```bash
for i in 1 2 3 4; do
  git worktree add -B "cr-tmp-batch$i" "$SCRATCH/cr-wt-$i" "${HEAD_COMMIT[$i]}"
  (cd "$SCRATCH/cr-wt-$i" && coderabbit review --base-commit "${BASE_COMMIT[$i]}" --committed --agent \
     -c .coderabbit.yaml AGENTS.md > "$SCRATCH/cr_batch$i.txt" 2>&1) &
done
wait

# Clean up immediately
for i in 1 2 3 4; do
  git worktree remove --force "$SCRATCH/cr-wt-$i"
  git branch -D "cr-tmp-batch$i"
done
```

The synthetic commits are unreferenced once the temporary branches are deleted; git's garbage collection removes them. Never push them.

Batched passes do not establish that the batches fit together. Review the interfaces between batches by hand: the generator and the runtime API its output calls are usually in different batches, as are the generator and the checked-in client it produced.

## 5. Post one consolidated comment

Only when the orchestrator's brief says to post. One comment on the pull request, under GitHub's 65,536-character limit:

- a batch table: batch, scope, files covered out of the total, findings by severity;
- every major and minor finding with a commit-pinned link (`https://github.com/<owner>/<repository>/blob/<HEAD_SHA>/<path>#L<start>-L<end>`); strip the temporary worktree prefix from paths first.

Then hand off to [pr-comment-triage.md](pr-comment-triage.md) to classify, fix, validate and resolve.
