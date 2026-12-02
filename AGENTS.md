# prisma_flutter_connector — Agent Rules

> Canonical instructions for every AI coding agent. `CLAUDE.md` is only `@AGENTS.md`; never put content in it.
> Process playbooks are skills under `.claude/skills/<name>/SKILL.md`, read on demand. **This file overrides any conflicting convention in `.claude/`.**
> Facts here were derived by commands at `main` commit `91d6da0` and at the heads of pull requests #109, #110 and #111 on 2026-12-02. Re-derive a number before repeating it elsewhere.

## 1. What this repository is

1. **A Prisma-style ORM for Dart, written in Dart.** It reads a Prisma schema, generates a typed client, and runs queries through a Dart database driver. It does not use Prisma's query engine.
2. **Two generations live side by side.**
   - **1.x** is the published package `prisma_flutter_connector` (version `1.0.0` in `pubspec.yaml`): `lib/`, `bin/generate.dart`, `test/`, `example/`. It is in maintenance: fixes only.
   - **Version 2** is a rebuild as three packages under `packages/`: `schema` (`pfc_schema`), `runtime` (`pfc_runtime`), `generator` (`pfc_generator`). **None of it is on `main` yet**: it is on the open pull requests #109 (schema), #110 (runtime, stacked on #109) and #111 (generator, stacked on #110). The package names are working names and every package has `publish_to: none`. `doc/v2/README.md` says what exists where and what does not exist yet.
3. **The consumer.** A Dart server reads a PostgreSQL database whose Prisma schema is owned by another repository. That schema is large (179 models, 165 enums when read on 2026-12-01), so "works on a real schema" is the bar, and the consumer's schema is never copied here (rule 2.4).
4. **The tracker** is issue #81; its child issues are #82 to #108.

## 2. Hard rules

1. **Never publish.** Never run `dart pub publish`, in any form. Only the owner publishes. The dry run that checks the package is the `Code Quality` workflow's job (`.github/workflows/lint.yml`); `.claude/settings.json` denies the command locally, dry run included, so that no spelling of it can publish.
2. **Never create or push a tag.** `.github/workflows/publish.yml` publishes to pub.dev when a tag matching `v[0-9]+.[0-9]+.[0-9]+*` is pushed. Never run `git tag` or `git push --tags`; `.claude/settings.json` denies both. To list tags, use `git for-each-ref refs/tags`.
3. **Never connect to a remote database.** Tests that need PostgreSQL run in GitHub Actions against a service container, or against a database on `localhost` that you started. Never export a `DATABASE_URL`, `PFC_TEST_DATABASE_URL` or Supabase variable that names another host, and never run `prisma db push`, a migration or a seed against one. The version 2 integration suites empty every table; they refuse a host that is not local, and that guard must stay. One workflow predates this rule: `.github/workflows/supabase-integration.yml` connects to a hosted project when the repository's secrets are present. It runs only in CI; never reproduce it from a developer or agent machine, and do not add another like it.
4. **A consumer's real schema is never committed here.** Not the file, not excerpts, not model or field lists copied from it. Fixtures are synthetic (`packages/schema/test/fixtures/` on #109). A real schema may be read from outside the repository as a test input, and only counts (models, enums, mismatches, timings) may be written down.
5. **Node tooling never leaves `node_modules` in the repository.** `tool/dmmf` (#109) and `tool/db` (#110) pin Prisma packages with a lockfile. Install them outside the checkout (`npm ci --prefix <dir outside the repository>` with a copy of the two files) or in CI. `node_modules/` is ignored by `.gitignore` on those branches; never `git add -f` it. Run `npm audit` after any change to a lockfile and report high and critical findings.
6. **Git.** Work in a branch and open a draft pull request. Never push to `main`, never force-push, never merge (the owner merges), never use `git stash`. A pull request changes at most 150 files.
7. **Pull request descriptions are factual.** Sections: Summary; Why (the defect, with `file:line`); What changed; Behaviour changes for users; How it was verified (exact commands and results); Not verified; Follow-ups. They do not name review tools or reviewers.
8. **Never read or print secrets.** Do not open `.env` files; the `*.example` files are the reference.
9. **1.x and version 2 do not import each other.** Nothing under `packages/` imports `package:prisma_flutter_connector`, and nothing under `lib/` imports a `pfc_*` package. `pfc_runtime` does not depend on `pfc_schema` (a server does not carry the parser).
10. **No speculative work.** No option, fallback path or abstraction that no caller needs today. Delete dead code.

## 3. Worktrees and shared-machine hygiene

1. **One worktree per branch**, with a stated file scope. Run `dart pub get` in each worktree; never copy `.dart_tool/` between them.
2. **One heavy command at a time.** `dart analyze`, `dart test`, `dart format` over the whole tree and the generator run behind the lock `/tmp/pfc-heavy.lock`; the command is in `.claude/skills/workflow/SKILL.md`.
3. **Scratch files live outside the repository**, in the directory the orchestrator names. That includes logs, generated output from a real schema, and Node installs.

## 4. Verification commands

Report the exact commands you ran, the pass and fail counts, and a "Not verified" list. Do not claim a check you did not run.

```bash
# 1.x (repository root) — what .github/workflows/lint.yml and unit-tests.yml run
dart pub get
dart format --output=none --set-exit-if-changed .
dart analyze --fatal-infos
dart test test/unit            # 496 passed, 1 skipped at 91d6da0
```

The version 2 packages are a pub workspace (the root `pubspec.yaml` lists them once #109 lands); `dart test` runs inside a package directory. These commands apply on the branches of #109, #110 and #111:

```bash
dart pub get                                                      # once, at the root
dart format --output=none --set-exit-if-changed packages

(cd packages/schema    && dart analyze --fatal-infos && dart test)   # #109
(cd packages/runtime   && dart analyze --fatal-infos && dart test)   # #110
(cd packages/generator && dart analyze --fatal-infos && dart test)   # #111

# After a generator change: refresh the checked-in client and the runtime tests' copy of its metadata (#111)
(cd packages/generator && dart run bin/pfc_generate.dart \
   --schema ../schema/test/fixtures/synthetic --output test/golden/synthetic)
cp packages/generator/test/golden/synthetic/metadata.dart \
   packages/runtime/test/support/fixture_metadata.dart
```

What the local commands do not cover: every database test. `packages/runtime/test/integration` and `packages/generator/test/e2e` are skipped unless `PFC_TEST_DATABASE_URL` names a local PostgreSQL prepared with `tool/db`; on GitHub Actions the workflows `v2-runtime.yml` and `v2-generator.yml` run them against `postgres:17`. The DMMF comparison with Prisma runs in `v2-schema.yml`. A change to SQL, codecs, relations or transactions is not verified until those jobs have run on the pushed head.

The `Makefile` and `scripts/` at the root predate 1.0: they call `flutter test` and name MySQL and MongoDB suites that do not exist under `test/integration/`. Use the commands above.

## 5. Engineering and review practices

1. **SQL text is written in one place.** In version 2 only the dialect (`packages/runtime/lib/src/sql/postgres_dialect.dart`) produces SQL text. Everything else builds the SQL tree. A string of SQL assembled anywhere else is a defect.
2. **Every value is a bound parameter**, typed from the schema's column type, never from the Dart value's shape. Identifiers are quoted by the dialect's one quoting function.
3. **An `UPDATE` or `DELETE` cannot be built without a predicate.** "All rows" is said explicitly. A unique-key operation accepts exactly one complete unique key.
4. **A test asserts behaviour.** Prefer the structure of the query or SQL tree, the bound parameters, or rows from a database, over a snapshot of SQL text. A claim about what PostgreSQL accepts needs a test that runs on PostgreSQL in CI.
5. **Generated code is an API.** Class, method and parameter names of generated clients are compared with 1.x in `doc/v2/migration-from-1.x.md` (#111). A change to generated names or types updates that page and the checked-in client in the same pull request.
6. **Follow Prisma where Prisma defines the answer** (schema grammar, relation and join-table naming, default functions). Read the rule in Prisma's source or documentation, cite the file and commit or the URL, and do not guess.
7. **Comments state the current rule** in one or two lines. No issue numbers and no history.
8. **Documentation.** Each fact has one home. Every page separates what exists (and on which branch) from what is planned. Decision records in `doc/decisions/` are append-only.
9. **Review.** Classify and resolve every review comment before asking for a merge, following `.claude/skills/workflow/references/pr-comment-triage.md`. The defect classes to hunt for are in `.claude/skills/workflow/references/review-defect-classes.md`.
