# Version 2: conformance and verification

> **Where this is.** The checks below are on the open pull requests #109, #110 and #111; none is on `main`. Results are the ones on the heads named in [README.md](README.md), read on 2026-12-02.

Version 2 claims to behave like Prisma for the same schema. This page says how that claim is checked, what each check proves, and what is not checked.

## The checks

```mermaid
flowchart TD
    FX["Synthetic fixtures<br/>packages/schema/test/fixtures"] --> A1["Resolver"]
    FX --> A2["Prisma get-dmmf, pinned"]
    A1 --> CMP{"Normalized dumps equal?"}
    A2 --> CMP
    FX --> PUSH["Prisma CLI, pinned:<br/>db push into postgres:17"]
    PUSH --> PG[("PostgreSQL 17<br/>service container")]
    A1 --> META["SchemaMeta"]
    META --> IS{"Tables, columns, join tables<br/>and A/B foreign keys<br/>equal information_schema?"}
    PG --> IS
    META --> ENG["Engine tests"]
    ENG --> PG
    META --> GEN["Generator"]
    GEN --> CL["Generated client"]
    CL --> AN{"Analyzer clean,<br/>strict settings?"}
    CL --> E2E["End-to-end tests"]
    E2E --> PG
```

| Check | Workflow and job | Pull request | What it proves |
| --- | --- | --- | --- |
| Unit tests of each package | `v2-schema.yml`, `v2-runtime.yml`, `v2-generator.yml` / "Analyze & Test" | #109, #110, #111 | The Dart logic, with no database. Formatting and the analyzer with `--fatal-infos` run in the same jobs. |
| DMMF parity | `v2-schema.yml` / "DMMF Parity" | #109 | The resolver agrees with Prisma about models, fields, types, defaults, keys and relations of the two fixtures. The job regenerates Prisma's dumps with the pinned `@prisma/get-dmmf` 7.10.1 and fails if a committed dump is stale. |
| Database layout | `v2-runtime.yml` / "PostgreSQL 17 Integration" | #110 | The tables Prisma creates are exactly the model tables plus the join tables the resolver names; each table has exactly the columns the metadata lists; each join table has columns `A` and `B`, and each column's foreign key references the model the resolver assigned to it. This covers what DMMF does not carry. |
| Engine on PostgreSQL | same job | #110 | SQL is accepted; values round-trip by column type; filters, writes, compound keys, upsert, relation loading for every shape, relation filters and transactions behave as the tests state (47 tests). |
| Golden comparison | `v2-generator.yml` / "Analyze & Test" | #111 | The generator's output for the synthetic fixture equals the checked-in client (whitespace and trailing commas aside), and fresh output for four schemas analyses clean. |
| End to end | `v2-generator.yml` / "End to End (generated client, PostgreSQL 17)" | #111 | The path a consumer uses: Prisma creates the tables, the generator built from the commit regenerates the client, the analyzer accepts it, and 20 tests run through it, including every relation shape of the fixture, unique-key refusal and transactions. |
| Many-to-many self-relation sides | same job | #111 | A `_UserFollows` row written by raw SQL with literal `A` / `B` columns comes back through `include` on the side given by the rule in Prisma's source (cited in the test and in `packages/schema/lib/src/schema/relation.dart`). |

The Node tooling is pinned with lockfiles: `tool/dmmf` (`@prisma/get-dmmf` 7.10.1, #109) and `tool/db` (`prisma` 7.10.1, #110). Both workflows run `npm audit --audit-level=high`. `prisma` 7.10.1 as published has three high findings, all one advisory in the transitive dependency `effect`; `tool/db/package.json` overrides `effect` to 3.22.6, which clears them. The override is this repository's choice, not Prisma's, and has only been exercised by `prisma validate` and `prisma db push`.

## The fixtures

Fixtures are synthetic and small; a consumer's real schema is never committed ([decision](../decisions/2026-12-01-synthetic-fixtures-only.md)).

- `synthetic` (five files, 18 models, 3 enums): written to contain the constructs that broke 1.x on a real schema: two named relations between the same pair of models, self-relations (one-to-one, one-to-many, many-to-many), both forms of implicit many-to-many, a foreign key that is also the primary key, a composite foreign key, a model and a field named after Dart reserved words, a capitalised relation field, `@map` and `@@map`, a mapped enum value, compound primary and unique keys, native types, list columns.
- `extras` (one file, 9 models, 1 enum, 1 view): identifier and key forms, scalar and native types, models in two database schemas (`@@schema`), an ignored model, and a view. It is compared with DMMF, and the generator's tests generate and analyse a client for it; it is never applied to a database.

A real schema can be checked without committing it: `tool/dmmf/README.md` and `tool/db/README.md` (on #109 and #110) give the commands, and only counts are written down.

## What is not checked

- **Prisma Client itself is never run.** Parity is with Prisma's schema model (DMMF) and with the tables its CLI creates. That Prisma Client reads and writes those tables the same way rests on reading Prisma's source for the rules that matter (join-table names, `A` / `B` sides).
- **Two fixtures are not a corpus.** There is not one fixture per language feature (issue #83). No fixture uses composite types in a model, or MongoDB or MySQL constructs, and the only fixture with `@@schema` and a view (`extras`) is never applied to a database, so multi-schema SQL and views are unproven on PostgreSQL.
- **The database jobs run on PostgreSQL 17 only**, with `package:postgres`. No other version, no pooler in front (issue #94).
- **The golden comparison ignores whitespace and trailing commas**, because the formatter can differ between SDK versions. In the CI runs so far the regenerated client was byte-identical, but no step fails if that changes.
- **The 1.x unit tests are not yet expressed as version 2 conformance tests** (issue #104).
- **Nothing measures performance** (issue #101).
- **None of the database checks can run on a machine without PostgreSQL.** A local green run says nothing about the database; read the jobs on the pushed head.
