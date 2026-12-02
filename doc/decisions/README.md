# Decision records

One file per decision, named `YYYY-MM-DD-<slug>.md` by the date the decision was made. Records are append-only: a decision that changes gets a new record that names the one it replaces, and the old record's Status line is updated to point at it. Nothing else in an old record is edited.

Each record has five headings: **Context** (the facts at the time, with their sources), **Decision**, **Consequences** (what follows, including what gets harder), **Alternatives considered**, and **Status** (who decided, when, and what would reopen it).

| Date | Decision | Status |
| --- | --- | --- |
| 2026-12-01 | [Version 2 is rebuilt in place, beside 1.x](2026-12-01-version-2-in-place-beside-1x.md) | Accepted |
| 2026-12-01 | [The schema is read by a Dart parser, checked against Prisma's DMMF in CI](2026-12-01-dart-parser-with-dmmf-parity.md) | Accepted |
| 2026-12-01 | [PostgreSQL only for 2.0](2026-12-01-postgresql-only-for-2-0.md) | Accepted |
| 2026-12-01 | [Three packages; the name is chosen at publish](2026-12-01-three-packages-name-at-publish.md) | Accepted |
| 2026-12-01 | [Fixtures are synthetic; a consumer's schema is never committed](2026-12-01-synthetic-fixtures-only.md) | Accepted |
| 2026-12-01 | [`Decimal` is `Decimal` from `package:decimal`](2026-12-01-decimal-on-package-decimal.md) | Accepted for the open pull requests; revisit before publishing |
