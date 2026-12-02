# Moving from 1.x to version 2

Version 2 is three packages (working names): `pfc_schema` reads the Prisma
schema, `pfc_generator` writes the client, `pfc_runtime` runs its queries.
None is published yet. This page lists every place where code written
against the 1.x generated client has to change, and what stays the same.

The generated class, method and parameter names are the 1.x names wherever
version 2 supports the feature. What version 2 does not do yet is listed
under [Not available yet](#not-available-yet); none of it is silently
ignored — the member is absent, so the call site fails to compile.

## Setup

| | 1.x | Version 2 |
|---|---|---|
| Dependencies | `prisma_flutter_connector`, `freezed_annotation`, `json_annotation`; dev: `build_runner`, `freezed`, `json_serializable` | `pfc_runtime`, `decimal`, `postgres`; dev: `pfc_generator` |
| Generate | `dart run prisma_flutter_connector:generate --schema prisma/schema.prisma --output lib/generated --server`, then `dart run build_runner build` | `dart run pfc_generator:pfc_generate --schema prisma/schema.prisma --output lib/generated` — one step. `--schema` also takes a directory of `.prisma` files |
| Import | `package:prisma_flutter_connector/runtime_server.dart` and the generated files | the generated `index.dart`; `package:pfc_runtime/postgres.dart` for the adapter |
| Adapter | `PostgresAdapter.pooled(pool)` | `PostgresAdapter.pool(pool)` or `PostgresAdapter.connection(connection)` |
| Start-up | `registerAllModels(schemaRegistry)`, then `QueryExecutor(adapter:, schema:)` | nothing: the metadata is the constant `schemaMeta` inside the generated client |
| Client | `PrismaClient(adapter: adapter)` | the same |

There is no global registry. Two clients with different schemas can live in
one process.

## What stays the same

- `prisma.<model>` delegates, named as in 1.x (`prisma.user`,
  `prisma.consultantProfile`).
- Delegate methods and their parameters: `findUnique(where:, include:)`,
  `findFirst(where:, orderBy:, include:)`,
  `findMany(where:, orderBy:, take:, skip:, include:)`, `create(data:)`,
  `update(where:, data:, setNull:, include:)`,
  `upsert(where:, create:, update:)`, `updateMany(where:, data:, setNull:)`,
  `delete(where:)`, `deleteMany(where:)`, `count(where:)`.
- Input classes: `Create<Model>Input`, `Update<Model>Input`,
  `<Model>WhereInput` (with `AND`, `OR`, `NOT`), `<Model>WhereUniqueInput`,
  `<Model><Fields>CompoundUnique` passed as `field1_field2:`,
  `<Model>ListRelationFilter(some:, every:, none:)`,
  `<Model>RelationFilter(is_:, isNot:)`, `<Model>OrderByInput`,
  `<Model>ScalarField`, `<Model>Include`.
- Scalar filters `StringFilter`, `IntFilter`, `FloatFilter`, `BigIntFilter`,
  `BooleanFilter`, `DateTimeFilter`, `BytesFilter`, `<Enum>Filter`, with
  `equals`, `not`, `in_`, `notIn`, `lt`, `lte`, `gt`, `gte`, `contains`,
  `startsWith`, `endsWith`, `mode`; and `SortOrder`.
- `prisma.$transaction((tx) async { ... }, isolationLevel: ...)` and
  `prisma.$disconnect()`.
- Names changed for Dart: a model called `Class` is `ClassModel`
  (`prisma.classModel`), a field called `class` is `classRef`, a field
  called `Payment` is `payment`, enum value `IN_PROGRESS` is `inProgress`.
  The generator prints each rename.
- Exception classes: `PrismaException` and its subclasses
  (`UniqueConstraintException`, `ForeignKeyException`,
  `RecordNotFoundException`, ...).

## What changes at call sites

### Types

| Schema type | 1.x | Version 2 |
|---|---|---|
| `Decimal` | `double` | `Decimal` from `package:decimal`; filter class `DecimalFilter` (1.x used `FloatFilter`) |
| `Json` | `dynamic` | `Object?` |
| `Bytes` | `List<int>` | `Uint8List`; `BytesFilter` takes `Uint8List` |
| `DateTime` | as the driver returned it | always UTC |
| enum | generated enum | the same enum and value names; it also has `schemaName` |

### Model classes

Models are plain immutable classes, not Freezed classes.

- `Model.fromJson(map)` is replaced by `Model.fromRow(row)`, which reads a
  row as the runtime returns it. There is no constructor from the output of
  `toJson()`.
- `toJson()` returns JSON-encodable values: `DateTime` as ISO 8601 text,
  `BigInt` and `Decimal` as text, `Bytes` as base64, enums as their schema
  names. Relations appear only when they were loaded.
- `copyWith(...)` is called the same way, including passing `null` to clear
  a nullable field.
- Freezed's `when` / `map` / `maybeWhen` do not exist.
- A relation field is `null` when it was not included.

### Inputs

- **No nested writes.** `Create<Model>Input` and `Update<Model>Input` have
  no relation fields (`connect`, `create`, `disconnect`, `set`, the
  `*WriteInput` classes). Set the foreign-key field instead
  (`userId: user.id`). Rows of an implicit many-to-many relation cannot be
  written through the client yet.
- `Create<Model>Input` now also has the id, `createdAt` and `updatedAt`
  fields (1.0.0 left them out), optional when the schema gives them a
  default.
- `<Model>WhereUniqueInput` must set exactly one unique key. Setting none,
  or two, throws `InvalidWhereUniqueException` before any SQL is sent. In
  1.0.0 an empty unique input on `update` / `delete` reached the database
  without a `WHERE`.
- `<Model>WhereInput` has no field for `Json` columns or list columns yet
  (`JsonFilter`, `StringListFilter`, `IntListFilter` are not generated).
- Every scalar filter has `isNull: true / false`; `equals: null` cannot say
  "is null" because null means "not set".
- `mode: 'insensitive'` now also applies to `equals` (as in Prisma); in 1.x
  it applied to `contains`, `startsWith` and `endsWith` only. Any other
  value than `'insensitive'` or `'default'` throws `InvalidQueryException`.
- `<Model>RelationFilter` gains `isNull: true / false`. `is_:` with an
  empty where input means "there is a related record".
- `<Model>Include` has no `select:` field.
- `findFirst` gains `skip:`; `create` and `upsert` gain `include:`.

### Transactions and delegates

- `QueryExecutor.executeInTransaction` and `TransactionExecutor` are gone.
  Use `prisma.$transaction((tx) async { ... })`; `tx` is a `PrismaClient`.
- A delegate constructed by hand on a transaction, `UserDelegate(txn)`,
  becomes `tx.user` (or `UserDelegate(tx.$engine)`).
- A nested `$transaction` call inside a transaction joins the outer one.

### Errors

- `InvalidWhereUniqueException` and `InvalidQueryException` are new.
- A value of the wrong Dart type for a column throws
  `InvalidFieldValueException` before the query is sent.
- An enum value in the database that the generated enum does not know
  throws `InvalidFieldValueException` when the row is read. (The runtime's
  codec can pass unknown labels through as strings, but a generated enum
  cannot represent them.)

## Not available yet

These 1.x members are not generated. Each needs its own change.

| 1.x | Uses in the mobile backend (audit, 2026-12-01) |
|---|---|
| `findManyProjected`, `findFirstProjected` (`select:`, `computed:`) | 68 and 54 |
| `groupBy` | 2 |
| `aggregate` | 1 |
| `createManyAndReturn`, `createMany` | 1 and 0 |
| `findUniqueOrThrow`, `findFirstOrThrow` | 0 |
| `findMany(cursor:, distinct:, distinctFields:, includeRequired:, selectFields:)` | 0 uses of `cursor:` / `distinctOn:` |
| nested writes (`connect`, `create`, ...) and `*WriteInput` | 1 |
| `JsonFilter`, `StringListFilter`, `IntListFilter` | not counted |
| `executeRaw`, `queryRaw`, `executeMutationRaw`, `SqlQuery`, `JsonQueryBuilder` | wrappers in 3 files, `JsonQueryBuilder` at 4 sites |
| the untyped `Where` helper class | not counted |
| client-side `uuid(7)`, `cuid(2)`, `nanoid()`, `ulid()` defaults | the value has to be supplied, else `RequiredFieldException` |
| adapters other than PostgreSQL (Supabase, SQLite) | — |

`orderBy:` takes one `<Model>OrderByInput`, as in 1.x; with several fields
set they apply in the order the fields are declared in the schema, so an
ordering whose priority differs from that order cannot be expressed yet.
