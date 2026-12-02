# Tests (1.x)

> **This page describes 1.x**, the published package under `lib/`. The version 2 packages have their own tests under `packages/*/test` on pull requests #109 to #111; see [`../doc/v2/conformance.md`](../doc/v2/conformance.md).

Facts below were read at `main` commit `91d6da0` on 2026-12-02.

## Layout

```
test/
├── unit/           26 test files; no database, no network
└── integration/
    ├── postgres/   schema.prisma, docker-compose.yml, postgres_test.dart
    ├── sqlite/     schema.prisma, sqlite_test.dart
    └── supabase/   schema.prisma, supabase_test.dart
```

There are no MySQL or MongoDB suites. The root `Makefile` and the scripts under `scripts/` still name them and call `flutter test`; they predate 1.0 and do not work as written. Use the commands on this page.

## Unit tests

```bash
dart pub get
dart test test/unit
```

496 tests pass and 1 is skipped (it needs a schema path in the environment variable `PRISMA_INTEGRATION_SCHEMA`). This is what `.github/workflows/unit-tests.yml` runs. `.github/workflows/lint.yml` runs `dart format --set-exit-if-changed .` and `dart analyze --fatal-infos`.

Many unit tests assert the SQL text the compiler produces. They prove the text, not that a database accepts it.

## Integration tests

These run in GitHub Actions on pull requests into `main` or `develop`. Each workflow installs Prisma 5 with npm, applies the suite's schema, runs the 1.x generator on it, and runs one test file with `dart test`.

| Suite | Workflow | Database |
| --- | --- | --- |
| `integration/postgres` | `postgres-integration.yml` | A PostgreSQL service container |
| `integration/sqlite` | `sqlite-integration.yml` | A SQLite file created in the job |
| `integration/supabase` | `supabase-integration.yml` | A hosted Supabase project, from repository secrets. The job skips its tests when the secrets are absent. |

To run the PostgreSQL suite on your own machine you need Docker and Node; follow the steps of `postgres-integration.yml` against the container from `test/integration/postgres/docker-compose.yml`. Only ever point these suites at a database on `localhost` (`AGENTS.md` rule 2.3): they create and delete data.

The Supabase workflow is the one place in this repository that connects to a database that is not local. It does so only in CI, only with the repository's own secrets, and never from a developer or agent machine.
