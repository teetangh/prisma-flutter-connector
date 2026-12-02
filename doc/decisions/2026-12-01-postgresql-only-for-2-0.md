# PostgreSQL only for 2.0

## Context

- The known consumer uses PostgreSQL.
- 1.x names several databases. On `main` at `91d6da0` it ships adapters for PostgreSQL, Supabase (PostgreSQL) and SQLite, and its SQL compiler has provider branches for MySQL with no MySQL adapter. Its documentation and `Makefile` also mention MySQL and MongoDB suites that do not exist under `test/integration/`.
- No machine used to build version 2 has a database; every database check runs in GitHub Actions against a service container.
- Each additional database multiplies the type mapping, the SQL differences and the integration matrix.

## Decision

Version 2.0 supports PostgreSQL through `package:postgres` and nothing else. The runtime keeps two interfaces as the seam for more: `SqlDialect` (renders the SQL tree) and `SqlDriverAdapter` (runs statements and transactions).

## Consequences

- One dialect and one adapter are tested end to end on PostgreSQL 17.
- The seam is unproven: no second dialect has shown that the SQL tree is sufficient. Issue #107 asks what a second dialect needs before one is written.
- 1.x users of the SQLite adapter have no version 2 to move to until that work is done.
- Native-type handling in the schema front end is checked for PostgreSQL only.

## Alternatives considered

- **PostgreSQL and SQLite from the start.** Would test the seam early, at the cost of a second type system and integration job before the first is complete.
- **Keep 1.x's breadth.** Its breadth is partly nominal (branches without adapters or tests).

## Status

Accepted by the owner on 2026-12-01. Reopen after 2.0 is published (issue #107).
