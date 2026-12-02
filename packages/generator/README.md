# pfc_generator

Client generator for version 2 of the connector. Not published; the package
name is a working name.

It reads a Prisma schema with `pfc_schema` and writes a typed Dart client on
top of `pfc_runtime`. One pass: the output is plain Dart, with no Freezed,
no `json_serializable` and no `build_runner` step.

```sh
dart run pfc_generator:pfc_generate \
  --schema prisma/schema.prisma \
  --output lib/generated
```

`--schema` takes a `.prisma` file or a directory of them. The output
directory's files from an earlier run are replaced. `dart format` is run on
the result unless `--no-format` is given. A schema with errors is not
generated; the errors are printed with file, line and column.

## What is written

| File | Contents |
|---|---|
| `index.dart` | the barrel application code imports |
| `prisma_client.dart` | `PrismaClient`: one delegate per model, `$transaction`, `$disconnect` |
| `metadata.dart` | `schemaMeta`, a `const SchemaMeta`: tables, columns, types, keys, relations |
| `enums.dart` | one Dart enum per schema enum, and `<Enum>Filter` |
| `models/<model>.dart` | the model class, `Create<Model>Input`, `Update<Model>Input`, `<Model>WhereInput`, `<Model>WhereUniqueInput` and compound-unique classes, `<Model>ListRelationFilter`, `<Model>RelationFilter`, `<Model>OrderByInput`, `<Model>ScalarField`, `<Model>Include`, `<Model>Delegate` |

```dart
import 'package:pfc_runtime/postgres.dart';
import 'generated/index.dart';

final prisma = PrismaClient(adapter: PostgresAdapter.pool(pool));

final users = await prisma.user.findMany(
  where: const UserWhereInput(
    email: StringFilter(endsWith: '@example.com', mode: 'insensitive'),
    sessions: SessionListRelationFilter(some: SessionWhereInput()),
  ),
  orderBy: const UserOrderByInput(createdAt: SortOrder.desc),
  take: 20,
  include: const UserInclude(profile: ConsultantProfileInclude()),
);

await prisma.$transaction((tx) async {
  final user = await tx.user.create(
    data: const CreateUserInput(name: 'Ada', email: 'ada@example.com'),
  );
  await tx.session.create(
    data: CreateSessionInput(
      token: 't',
      userId: user.id,
      expiresAt: DateTime.utc(2031),
    ),
  );
});
```

## Names

Class, method and parameter names are the ones the 1.x generator produced;
`doc/v2/migration-from-1.x.md` lists every difference. Names that are not
usable in Dart are changed by the 1.x rules, and each change is printed:

- a model named after a reserved word or a core type gets the suffix
  `Model` (`Class` -> `ClassModel`, accessor `prisma.classModel`);
- a field named after a reserved word uses the 1.x table (`class` ->
  `classRef`, `in` -> `inValue`); a leading capital is lowered (`Payment`
  -> `payment`);
- enum values become lowerCamelCase (`IN_PROGRESS` -> `inProgress`), with
  the suffix `Value` for reserved words.

If two schema names end up as the same Dart name, nothing is generated and
the clash is reported.

Generated files carry `// ignore_for_file` for two lints only:
`non_constant_identifier_names` (`AND`, `OR`, `NOT`, `in_`, `is_` and
compound key names are the 1.x names) and `always_use_package_imports` (the
output uses relative imports so it does not depend on where it is written).
There is no `dynamic` in the output.

## Not generated yet

Projections (`select`), `groupBy`, `aggregate`, `createMany`, cursor paging,
`distinct`, nested writes, filters on `Json` and list columns, raw queries.
See the migration page for the full list with the 1.x names.

## Tests

```sh
dart test    # golden comparison, naming rules, generated client over a scripted adapter
```

`test/golden/synthetic/` is the client generated from the synthetic fixture
of `packages/schema`. The package's analyzer run covers it under strict
casts, strict inference and strict raw types. `test/e2e/` runs that client
against PostgreSQL; it is skipped unless `PFC_TEST_DATABASE_URL` is set (see
`tool/db/README.md`).

To refresh the checked-in client after an intended change:

```sh
dart run bin/pfc_generate.dart \
  --schema ../schema/test/fixtures/synthetic \
  --output test/golden/synthetic
```
