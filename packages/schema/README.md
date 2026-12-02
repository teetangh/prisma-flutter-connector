# pfc_schema

Reads the Prisma schema language: lexer, parser, and a resolver that turns
`.prisma` files into an immutable, fully resolved schema. Part of version 2
of this repository; not published.

It does not use Prisma's engines or Node at run time. Prisma itself is used
only in CI, to check that this package agrees with it (see
`tool/dmmf/README.md` at the repository root).

## Use

```dart
import 'package:pfc_schema/io.dart';
import 'package:pfc_schema/pfc_schema.dart';

void main() {
  // One file, or a directory of .prisma files that form one schema.
  final result = loadSchemaFromPath('prisma/schema.prisma');

  for (final diagnostic in result.diagnostics) {
    print(diagnostic); // prisma/schema.prisma:12:3: error: ...
  }
  if (result.hasErrors) return;

  final schema = result.schema;
  for (final model in schema.models) {
    print('${model.name} -> table ${model.tableName}');
  }
  for (final relation in schema.manyToManyRelations) {
    print('${relation.name}: join table ${relation.joinTable!.name}');
  }
}
```

`package:pfc_schema/pfc_schema.dart` does no I/O (`loadSchema` takes the
text); `package:pfc_schema/io.dart` adds reading from disk.

## What it understands

- Blocks: `datasource`, `generator`, `model`, `view`, `enum`, composite
  `type`.
- Fields: scalar, enum, relation, composite and `Unsupported("...")`, each
  required, optional (`?`) or a list (`[]`).
- Attributes: `@id`, `@@id`, `@unique`, `@@unique`, `@@index`, `@@fulltext`,
  `@default`, `@map`, `@@map`, `@updatedAt`, `@ignore`, `@@ignore`,
  `@@schema`, `@relation`, and native types such as `@db.VarChar(255)`.
- Defaults as typed values: literals, lists, enum values, and the functions
  `now`, `uuid`, `cuid`, `nanoid`, `ulid`, `autoincrement`, `sequence`,
  `dbgenerated`, `auto`.
- Relations, paired by relation name: one-to-one, one-to-many and implicit
  many-to-many, with foreign-key fields and references (composite keys
  included), referential actions, and for many-to-many the join table name
  and which model is on its `A` and `B` side.
- A schema in several files.

Names are kept exactly as written. Renaming for a target language (a model
called `Class`, a field called `class`) is left to code generators.

## Diagnostics

Nothing is skipped silently and bad input never throws. Every problem is a
`Diagnostic` with a stable `code`, a message, and a `path:line:column`
position; `toPrettyString()` adds the source line. The parser recovers at the
next line or block, so one mistake does not hide the others.

## Limits

- Native types are checked for PostgreSQL only; for other providers they are
  recorded as written.
- Validation covers what a code generator needs to trust the schema
  (names, types, keys, defaults, relation shape). It is not a replacement for
  `prisma validate`: provider-specific rules, such as whether a referenced
  column is unique or which referential actions a database allows, are not
  checked.
- The predicate of a partial index (`@@index(..., where: ...)`) is parsed but
  not kept in the resolved schema.

## Develop

```sh
dart analyze --fatal-infos
dart test
dart run tool/check.dart test/fixtures/synthetic   # summary of any schema
```
