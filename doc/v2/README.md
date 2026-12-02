# Version 2

Version 2 is a rebuild of this ORM as three Dart packages. This page is the map: the pipeline, what exists today and on which pull request, and what does not exist yet.

> **Status on 2026-12-02.** Nothing of version 2 is on `main`. It is on three open, stacked draft pull requests: #109 (`feat/v2-schema-front-end`, head `ad15ca6`), #110 (`feat/v2-runtime-core`, head `90eb961`, based on #109) and #111 (`feat/v2-generator-and-e2e`, head `bca794d`, based on #110). Every statement below about version 2 code was checked against those heads with `git show origin/<branch>:<path>`. The package names (`pfc_schema`, `pfc_runtime`, `pfc_generator`) are working names and every package has `publish_to: none`. The published package is still 1.x; its documentation starts at [`../README.md`](../README.md).

## The pipeline

```mermaid
flowchart TD
    subgraph build["Build time (developer machine or CI)"]
        S[".prisma files"] --> P["pfc_schema<br/>lexer, parser, resolver"]
        P --> R["ResolvedSchema<br/>models, enums, relations, diagnostics"]
        R --> B["pfc_generator<br/>schema bridge"]
        B --> M["SchemaMeta<br/>tables, columns, keys, relations"]
        M --> G["pfc_generator<br/>emitter"]
        G --> C["Generated client<br/>models, inputs, delegates,<br/>const metadata"]
    end
    subgraph run["Run time (server)"]
        C --> Q["Query tree<br/>FindManyQuery, CreateQuery, ..."]
        Q --> PL["pfc_runtime planner<br/>checks against SchemaMeta"]
        PL --> T["SQL tree<br/>Select, Insert, Update, Delete"]
        T --> D["Dialect<br/>SQL text + typed parameters"]
        D --> A["Adapter<br/>package:postgres"]
        A --> DB[("PostgreSQL")]
        DB --> A
        A --> V["Value codec<br/>decode by column type"]
        V --> C
    end
    subgraph ci["CI only"]
        PR["Prisma, pinned<br/>DMMF and CLI"] -. "DMMF parity" .-> R
        PR -. "db push of the fixture" .-> DB
    end
```

Three properties follow from this shape:

1. **The server does not carry the parser.** The generated client holds the schema as a `const SchemaMeta`. `pfc_runtime` depends on `decimal` and `postgres` only; `pfc_schema` is a dependency of the generator (#111).
2. **SQL text is written in one place**, the dialect. Everything before it is a typed tree, and an `Update` or `Delete` node cannot be constructed without a predicate (#110).
3. **Prisma is the reference, not a dependency.** No Prisma engine, Node process or `prisma generate` step runs at build or run time. Prisma's own packages run only in CI, to check that this implementation agrees with them (#109, #110, #111).

## What exists, and where

| Part | Package / path | Pull request | Page |
| --- | --- | --- | --- |
| Lexer, parser, AST, resolver, diagnostics, multi-file schemas | `packages/schema` | #109 | [schema-front-end.md](schema-front-end.md) |
| DMMF parity tool and CI job | `tool/dmmf`, `.github/workflows/v2-schema.yml` | #109 | [conformance.md](conformance.md) |
| Metadata, query tree, planner, SQL tree, PostgreSQL dialect, value codec, engine, adapter, errors, id generators | `packages/runtime` | #110 | [runtime.md](runtime.md) |
| Test-database tool and PostgreSQL 17 integration job | `tool/db`, `.github/workflows/v2-runtime.yml` | #110 | [conformance.md](conformance.md) |
| Generator, command-line tool, schema bridge, shared filter classes, checked-in generated client | `packages/generator`, `packages/runtime/lib/client.dart` | #111 | [generator.md](generator.md) |
| End-to-end job through a generated client | `.github/workflows/v2-generator.yml` | #111 | [conformance.md](conformance.md) |
| Migration page for 1.x call sites | `doc/v2/migration-from-1.x.md` | #111 | — |
| Package names, publishing, what happens to 1.x | — | not started | [packaging.md](packaging.md) |

The decisions behind this are in [`../decisions/`](../decisions/).

### Measured on the pull request heads

| Check | Result | Where it ran |
| --- | --- | --- |
| `packages/schema`: `dart test` | 298 passed, 1 skipped | locally and in CI (#109) |
| DMMF parity, two fixtures | 0 mismatches | CI (#109) |
| `packages/runtime`: `dart test` | 225 passed, 1 skipped | locally and in CI (#111 head) |
| PostgreSQL 17 integration suite through the engine | 47 passed | CI only (#110, #111) |
| `packages/generator`: `dart test` | 63 passed, 1 skipped | locally and in CI (#111) |
| End to end through the generated client on PostgreSQL 17 | 20 passed | CI only (#111) |
| A production schema of 179 models and 165 enums, read from outside the repository | resolver: 0 errors; DMMF parity: 0 mismatches over 3,140 fields and 320 relations; generator: 183 files, 169,365 lines; analyzer with strict casts, inference and raw types: no issues | locally (#109, #111); the generated client was analysed, never executed |

The skipped test in each package is the one that needs an input the default run does not have (another schema for the parity test, or a database).

## What does not exist yet

Each row is something version 2 does not do, or has not proven. "No issue yet" means no open issue under tracker #81 covers it on 2026-12-02.

| # | Gap | Why it matters | Tracking issue |
| --- | --- | --- | --- |
| 1 | Nested writes (`create`, `connect`, `disconnect`, `set` inside `data`). Rows of an implicit many-to-many relation cannot be written through the engine or the client. | Any model with a many-to-many relation needs raw SQL to link records; 1.x call sites that use nested writes do not compile. | #89 |
| 2 | `select` / projections; `distinct`; cursor paging; `take` per parent inside an include; relation counts. | Lists cannot be narrowed or paged by cursor; an include loads every related row. | #91 (select), #92 (cursor), #88 (per-relation `take`, `_count`); `distinct`: no issue yet |
| 3 | Aggregates, `groupBy`, `createMany`. | Reports and bulk inserts need raw SQL, which does not exist either (row 9). | #90, #96 |
| 4 | Atomic number operations (`increment`, `decrement`, ...). | A counter update is a read followed by a write, which loses updates under concurrency. | no issue yet |
| 5 | List filters (`has`, `hasSome`, `isEmpty`), JSON path filters, full-text search, ordering by a relation. | Queries on array and JSON columns cannot be expressed. | no issue yet |
| 6 | Client-side `uuid(7)`, `cuid(2)`, `nanoid()`, `ulid()`. A create without the value throws `RequiredFieldException`. | A schema using those defaults needs the caller to supply ids. | #99 |
| 7 | `@db.Time` / `@db.Timetz`; composite types; views are untested in the runtime. | Schemas using them cannot be read or written correctly. | #86 (native types), #82 (views, composite types) |
| 8 | Transaction timeout and maximum wait; retry on serialization failure. | A stuck transaction holds a pooled connection; serializable transactions need caller-written retry. | #93 (timeout, wait); retry: no issue yet |
| 9 | Raw SQL (`$queryRaw`, `$executeRaw`). | There is no escape hatch for anything in rows 1 to 5. | #95 |
| 10 | Only PostgreSQL. No SQLite, MySQL or Supabase adapter. | 1.x users of the other adapters cannot move. | #107 |
| 11 | A many-to-many join table is looked up in the database schema of the model the relation starts from. Prisma creates it in the schema of model A, the model whose name sorts first (prisma-engines at commit `d1b3f377`, `schema-engine/sql-migration-tests/tests/single_migration_tests/postgres/multi_schema_implicit_many_to_many_join_table_is_in_first_model_schema.prisma`: models in `veggies` and `roots`, join table created in `roots`, the schema of the model that sorts first). | When the two models are in different database schemas, a query that starts from model B names the wrong schema for the join table. | #82 |
| 12 | Types with tests of rendered SQL only, never run on a database: `@db.Uuid`, `@db.Money`, `@db.Inet`, `@db.Citext`, `@db.Xml`, `@db.Bit`, `Decimal[]`, `Json[]`, `@db.Json`, `Float`, `@@schema`. | The casts and wire types are unproven against PostgreSQL. | #86 |
| 13 | `findManyProjected` / `findFirstProjected`. | The largest gap for the existing consumer: 68 and 54 call sites. | #91 |
| 14 | `groupBy`, `aggregate`, `createManyAndReturn`, `createMany`, `findUniqueOrThrow`, `findFirstOrThrow` on generated delegates. | 1.x call sites using them do not compile. | #90, #96, #98 (`*OrThrow`) |
| 15 | Relation write fields in `Create*Input` / `Update*Input`, and the `*WriteInput` classes. | Same as row 1, at the generated-API level. | #89 |
| 16 | `JsonFilter`, `StringListFilter`, `IntListFilter`; `select` in an include; `where` / `orderBy` in a generated include (the runtime supports the last two, the generated classes do not expose them). | Filters on JSON and list columns are missing from `WhereInput`; includes cannot be narrowed from generated code. | #91 (select), #88 (include options); the filter classes: no issue yet |
| 17 | `orderBy` takes one `<Model>OrderByInput` (the 1.x shape), so priority follows the schema's field order. | "Order by B, then A" cannot be expressed when A is declared first. | no issue yet |
| 18 | No constructor from the output of `toJson()` (1.x `fromJson`). | Code that caches or transports models as JSON cannot rebuild them. | no issue yet |
| 19 | Checked-in generated output exists for the synthetic fixture only; other constructs are covered by analysing fresh output. | A change to generated text for those constructs is not visible in a diff. | no issue yet |
| 20 | The many-to-many self-relation `A` / `B` sides are checked on PostgreSQL against the rule in Prisma's source (#111), but not against rows written by Prisma Client. | If Prisma Client behaved differently from its source at that commit, "follows" and "followed by" would be swapped. | no issue yet |
| 21 | No code of the existing consumer has been compiled against a version 2 client; the migration page is derived from a list of the call sites it uses. | The real cost of moving is unknown. | #102 |
| 22 | No performance measurements beyond two timings (generate and analyze on the production schema). | Query overhead, generated-code size and compile time are unknown. | #101 |
| 23 | ~~`pfc_runtime` depends on `pfc_schema`.~~ Done in #111: the schema bridge moved to the generator. | — | — |
| 24 | Package names are working names; nothing is publishable; 1.x under `lib/` is untouched and its generator still emits Freezed code. | See [packaging.md](packaging.md). | #105, #106, #23 |
| 25 | The 1.x workflows (`lint.yml`, `unit-tests.yml`, the integration workflows) are filtered to pull requests into `main` and `develop`, so they have not run on the stacked pull requests #110 and #111. | A conflict with 1.x would first show when a pull request is retargeted to `main`. | no issue yet |
| 26 | `Decimal` uses `package:decimal`, which has no verified publisher on pub.dev. | A supply-chain and maintenance risk in the public API; see the decision record. | no issue yet (the type choice itself was #86) |

Open issues under #81 that are not gaps in what was built, but work not started: forward-compatible enum decoding in generated enums (#87; the runtime's codec can pass unknown labels through, a generated enum cannot represent them), prepared statements behind a transaction-mode pooler (#94), query hooks and client extensions (#97), porting the 1.x unit tests as conformance tests (#104), and the 1.0.1 release of 1.x (#108, pull request #80).
