# pfc_runtime

Query runtime for version 2 of the connector. Not published; the package name
is a working name.

A query is a tree (`FindManyQuery`, `CreateQuery`, ...) over the schema's
field names. The planner checks it against the schema metadata and turns it
into a SQL tree; the dialect renders the SQL tree to text plus typed
parameters; an adapter runs it. Values are encoded and decoded from the column
types in the schema, never guessed from the Dart value.

```
query tree --QueryPlanner--> SQL tree --SqlDialect--> SQL text + typed parameters
                                                        |
rows by field name <--ValueCodec-- raw rows <--SqlDriverAdapter (PostgreSQL)
```

Generated clients (`packages/generator`) put a typed API on top of this and
carry the schema metadata as a constant (`schemaMeta` in the generated
`metadata.dart`). The runtime does not depend on the schema parser: a server
ships `pfc_runtime` and its generated client, not `pfc_schema`. The runtime
itself is usable directly with that constant:

```dart
import 'package:pfc_runtime/pfc_runtime.dart';
import 'package:pfc_runtime/postgres.dart';
import 'package:postgres/postgres.dart' as pg;

import 'generated/metadata.dart'; // const schemaMeta

final pool = pg.Pool<Object?>.withEndpoints([endpoint]);
final engine = QueryEngine(
  schema: schemaMeta,
  adapter: PostgresAdapter.pool(pool),
);

final users = await engine.findMany(const FindManyQuery(
  'User',
  where: FieldWhere('email', StringMatch(LikeMode.endsWith, '@example.com')),
  orderBy: [OrderBy('createdAt', SortDirection.desc)],
  take: 20,
  include: Include({'sessions': IncludeRelation()}),
));

await engine.transaction((tx) async {
  final user = await tx.create(const CreateQuery('User', data: {
    'name': 'Ada',
    'email': 'ada@example.com',
  }));
  await tx.create(CreateQuery('Session', data: {
    'token': 't',
    'userId': user['id'],
    'expiresAt': DateTime.utc(2031),
  }));
});
```

There is no global state: an engine is given its metadata and its adapter, and
two engines with different schemas can live in one process.

## Operations

`findUnique`, `findFirst`, `findMany`, `count`, `create`, `update`,
`updateMany`, `delete`, `deleteMany`, `upsert`, `transaction`.

- `findUnique`, `update`, `delete` and `upsert` take a `UniqueWhere`. Its
  fields must be exactly one unique key of the model (the primary key or a
  `@unique` / `@@unique`), with no null value. Anything else throws
  `InvalidWhereUniqueException` before any SQL is built. `UPDATE` and `DELETE`
  nodes cannot be built without a predicate; "all rows" has to be said
  explicitly (`updateMany` / `deleteMany` without `where`).
- Filters: equality (null-aware), `in` / `notIn` (an empty list is false /
  true), comparisons, text matching (contains / startsWith / endsWith, with
  `%`, `_` and `\` matched literally, optional case-insensitive), `AND` / `OR`
  / `NOT`, and relation filters (`some`, `every`, `none`, `is`, `isNot`) on
  every relation shape including implicit many-to-many.
- `include` loads each relation with one query per relation per level (keys
  are batched), for every relation shape, with an optional filter and order.
- Transactions use the driver's own transaction support and pin one
  connection. A nested `transaction` call joins the outer one.
- A unique-violation, foreign-key violation and so on arrive as the typed
  exceptions in `src/errors/exceptions.dart`, built from the SQLSTATE.

## Types

| Schema type | Dart type | PostgreSQL parameter type |
|---|---|---|
| `String` | `String` | `text`; `@db.Uuid` as `uuid`; `@db.Inet`, `@db.Xml`, `@db.Citext`, `@db.Bit`, `@db.VarBit` as text with a cast |
| `Boolean` | `bool` | `boolean` |
| `Int` | `int` | `int4`; `@db.SmallInt` as `int2` |
| `BigInt` | `BigInt` (must fit 64 bits) | `int8` |
| `Float` | `double` | `float8` |
| `Decimal` | `Decimal` (package:decimal) | `numeric`; `@db.Money` as text with a cast |
| `DateTime` | `DateTime` (UTC when read) | `timestamp`; `@db.Timestamptz` as `timestamptz`; `@db.Date` as `date` |
| `Json` | decoded JSON value | `jsonb`; `@db.Json` as `json` |
| `Bytes` | `Uint8List` | `bytea` |
| enum | `String`, the value's name in the schema | text, cast to the enum type; `@map` on a value is applied both ways |
| `T[]` | `List<T>` | the array type of the above |

A Dart `null` for a `Json?` column is SQL `NULL`.

`package:decimal` was chosen for `Decimal` because Dart has no decimal type
and the alternatives lose information: `double` cannot hold `numeric` values
exactly and a `String` gives no arithmetic. It has no verified publisher on
pub.dev; it is the only dependency besides `package:postgres`.

## Client-side defaults

`@default(cuid())` and `@default(uuid())` / `uuid(4)` are generated in Dart
when the value is not supplied; `@updatedAt` is set on create and update.
`now()`, `autoincrement()`, `dbgenerated()` and literal defaults are left to
the database (the column is omitted from the `INSERT`).

`uuid(7)`, `cuid(2)`, `nanoid()` and `ulid()` are not generated: a create
without a value for such a field throws `RequiredFieldException` rather than
writing an id of a different kind.

## Not done yet

- Nested writes (`create` / `connect` / `disconnect` inside `data`): refused
  with `InvalidQueryException`. Rows of an implicit many-to-many join table
  cannot be written through the engine yet.
- `select` / projections, `distinct`, cursor paging, `take` per parent inside
  an include, relation counts (`_count`).
- Aggregates and `groupBy`, `createMany`, atomic number operations
  (`increment` ...), list filters (`has`, `hasSome`, `isEmpty`), JSON path
  filters, full-text search, ordering by a relation.
- `@db.Time` / `@db.Timetz` columns, composite types, views are untested.
- Transaction timeout / max wait options; retry on serialization failure.
- Only PostgreSQL. The dialect and adapter interfaces are the seam for others.
- An implicit many-to-many join table is looked up in the same database
  schema as the model the relation starts from.

## Tests

```sh
dart test                      # unit tests; no database
```

The integration suite runs against PostgreSQL tables created by the Prisma
CLI from the synthetic fixture; see `tool/db/README.md`. It is skipped unless
`PFC_TEST_DATABASE_URL` is set, and refuses any host but the local machine
because it empties every table.
