# Version 2: the runtime (`pfc_runtime`)

> **Where this is.** `packages/runtime` on pull request #110 (`feat/v2-runtime-core`, head `90eb961`), with two changes on #111 (head `bca794d`): `lib/client.dart` is added, and `schema_bridge.dart` moves to the generator so the runtime no longer depends on `pfc_schema`. Not on `main`. Statements below were checked against the #111 head on 2026-12-02.

## What it is

The part of version 2 a server ships. A query is a value; the planner checks it against schema metadata and builds a SQL tree; the dialect renders the tree to text and typed parameters; an adapter runs it; a codec encodes and decodes every value by its column's type in the schema.

```mermaid
flowchart LR
    Q["Query tree<br/>src/query/query.dart"] --> P["QueryPlanner<br/>src/query/planner.dart"]
    M["SchemaMeta (const)<br/>src/metadata"] --> P
    P --> T["SQL tree<br/>src/sql/ast.dart"]
    T --> D["PostgresDialect<br/>src/sql/postgres_dialect.dart"]
    D --> RS["RenderedSql<br/>text + BoundParameter list"]
    RS --> A["SqlDriverAdapter<br/>postgres.dart"]
    A --> E["QueryEngine<br/>src/engine/engine.dart"]
    E --> C["ValueCodec<br/>src/codec/codec.dart"]
    C --> R["Rows by field name"]
```

Dependencies: `decimal` and `postgres`. There is no global state: an engine is given its metadata and its adapter, and two engines with different schemas can live in one process.

## What exists

- **Operations:** `findUnique`, `findFirst`, `findMany`, `count`, `create`, `update`, `updateMany`, `delete`, `deleteMany`, `upsert`, `transaction`.
- **Unique-key check.** `findUnique`, `update`, `delete` and `upsert` accept exactly one complete unique key of the model (the primary key, a `@unique` field or a `@@unique` set) with no null value. Anything else throws `InvalidWhereUniqueException` before SQL is built.
- **No write without a predicate.** `Update.where` and `Delete.where` are required and non-nullable in the SQL tree. "All rows" is the explicit `SqlExpr.all`, used by `updateMany` and `deleteMany` without a filter.
- **Filters:** equality (null-aware), `in` / `notIn` (an empty list renders as false / true), comparisons, text matching with `%`, `_` and `\` matched literally and an optional case-insensitive mode, `AND` / `OR` / `NOT`, and relation filters (`some`, `every`, `none`, `is`, `isNot`) on every relation shape, implicit many-to-many included.
- **Ordering and paging:** ordering with nulls position, `take`, `skip`.
- **Includes:** one query per relation per level, with keys batched, for every relation shape, with an optional filter and order per relation and a depth limit.
- **Values by column type:** `String`, `Boolean`, `Int` (and `@db.SmallInt`), `BigInt`, `Float`, `Decimal` as `Decimal` from `package:decimal`, `DateTime` as `timestamp`, `timestamptz` or `date` and always UTC when read, `Json`, `Bytes`, enums (with `@map` on values applied both ways) and lists of these. The full table is in `packages/runtime/README.md`.
- **Client-side defaults:** `cuid()` and `uuid()` / `uuid(4)` are generated in Dart; `@updatedAt` is set on create and update. `now()`, `autoincrement()`, `dbgenerated()` and literal defaults are left to the database.
- **Transactions:** the driver's own transaction support, one pinned connection, optional isolation level; a nested call joins the outer transaction.
- **Errors:** one hierarchy under `PrismaException`; PostgreSQL errors are mapped by SQLSTATE in the adapter (unique violation, foreign-key violation, and so on).
- **Adapter:** PostgreSQL through `package:postgres`, on a connection or a pool.
- **`client.dart` (#111):** the scalar filter classes shared by every generated client (`StringFilter`, `IntFilter`, `DecimalFilter`, ...), `SortOrder`, and helpers generated code calls.

## What was measured

- 225 unit tests pass without a database: dialect, codec, id generators, planner, engine over a scripted adapter, adapter mapping, and the filter classes.
- 47 integration tests pass on PostgreSQL 17 in GitHub Actions, against tables the Prisma CLI created from the synthetic fixture: values by column type, filters, writes, compound keys, upsert, unique-key refusal, typed database errors, every relation shape with include and relation filters, and seven transaction tests. See [conformance.md](conformance.md).

The integration suite cannot run without a local PostgreSQL; on the machine version 2 was written on it only ever ran in CI.

## What does not exist yet

The numbered list with tracking issues is the table in [README.md](README.md). For the runtime, the main points are:

- nested writes, so no way to write many-to-many rows (gap 1);
- `select`, `distinct`, cursor paging, per-parent `take` in an include, relation counts (gap 2);
- aggregates, `groupBy`, `createMany`, atomic number operations, list and JSON filters (gaps 3 to 5);
- `uuid(7)`, `cuid(2)`, `nanoid()`, `ulid()` (gap 6);
- `@db.Time` / `@db.Timetz`, composite types, views (gap 7);
- transaction timeout and maximum wait (gap 8); raw SQL (gap 9);
- any database other than PostgreSQL (gap 10): the `SqlDialect` and `SqlDriverAdapter` interfaces are the seam, and no second implementation has tested that they are sufficient;
- several native types are covered by rendered-SQL tests only (gap 12).
