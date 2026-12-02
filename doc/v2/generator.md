# Version 2: the generator (`pfc_generator`)

> **Where this is.** `packages/generator` on pull request #111 (`feat/v2-generator-and-e2e`, head `bca794d` on 2026-12-02). Not on `main`. Statements below were checked against that head.

## What it is

A build-time tool. It loads a schema with `pfc_schema`, turns the resolved schema into runtime metadata (the schema bridge), and writes a typed Dart client that runs on `pfc_runtime`. One pass: the output is plain Dart, with no Freezed, no `json_serializable`, no `part` files and no `build_runner` step. It replaces the 1.x generator under `lib/src/generator/` on `main`, which emits Freezed classes and a start-up registration function.

```sh
dart run pfc_generator:pfc_generate --schema prisma/schema.prisma --output lib/generated
```

`--schema` takes a file or a directory of `.prisma` files. A schema with errors is not generated. Files of an earlier run in the output directory are replaced.

```mermaid
flowchart LR
    RS["ResolvedSchema<br/>(pfc_schema)"] --> SB["schema_bridge.dart<br/>buildSchemaMeta"]
    SB --> SM["SchemaMeta"]
    SM --> N["naming.dart<br/>Dart names, 1.x rules"]
    N --> GE["generator.dart"]
    GE --> O1["models/&lt;model&gt;.dart"]
    GE --> O2["enums.dart"]
    GE --> O3["metadata.dart<br/>const SchemaMeta"]
    GE --> O4["prisma_client.dart"]
    GE --> O5["index.dart"]
```

## What exists

Per model, one file with:

- the model class: immutable, `fromRow`, `toJson`, typed `copyWith` (which can set a field to null), `==`, `hashCode`; relation fields are null unless included;
- `Create<Model>Input`, `Update<Model>Input`, `<Model>WhereInput` (with `AND`, `OR`, `NOT`), `<Model>WhereUniqueInput` and one `<Model><Fields>CompoundUnique` class per compound key, `<Model>ListRelationFilter`, `<Model>RelationFilter`, `<Model>OrderByInput`, `<Model>ScalarField`, `<Model>Include`;
- `<Model>Delegate` with `findUnique`, `findFirst`, `findMany`, `count`, `create`, `update`, `upsert`, `delete`, `updateMany`, `deleteMany`, using the 1.x parameter names.

And once per client: `enums.dart` (one Dart enum per schema enum, and `<Enum>Filter`), `metadata.dart` (the schema as a `const SchemaMeta`, so nothing is registered at start-up and the server does not need the parser), `prisma_client.dart` (`PrismaClient(adapter:)`, `$transaction`, `$disconnect`) and `index.dart`.

**Names.** The 1.x rules are kept as a table: a model named after a reserved word gets the suffix `Model` (`Class` becomes `ClassModel`, accessor `prisma.classModel`); a field named after a reserved word uses the 1.x replacement (`class` becomes `classRef`); a leading capital is lowered (`Payment` becomes `payment`); enum values become lowerCamelCase. Two additions: a model named after a core type the output uses also gets `Model`, and a member that would collide with one every class or enum has gets a suffix. If two schema names become the same Dart name, nothing is generated and the clash is reported.

**The output is checked in for one schema.** `packages/generator/test/golden/synthetic/` is the client generated from the synthetic fixture (18 models, 3 enums; 22 files). The package's analyzer run covers it under strict casts, strict inference and strict raw types, and a test fails when the generator's output differs from it.

**Differences from 1.x call sites** are listed in `doc/v2/migration-from-1.x.md` (on #111): `Decimal` is `Decimal` and not `double`, `Json` is `Object?` and not `dynamic`, models are plain classes with `fromRow` in place of `fromJson`, a unique input must set exactly one key, and the members under "What does not exist yet" are absent.

## What was measured

- 63 tests pass without a database: naming rules, the schema bridge, the golden comparison, analysis of four freshly generated clients, refusal of name clashes and schema errors, and the generated client over a scripted adapter.
- 20 end-to-end tests pass through the generated client on PostgreSQL 17 in GitHub Actions ([conformance.md](conformance.md)).
- On a production schema of 179 models and 165 enums, read from outside the repository: 183 files and 169,365 lines in about 5 seconds including formatting; the analyzer, with the strict settings, reported no issues in 7 to 8.5 seconds. That client was analysed, never run.

## What does not exist yet

The numbered list with tracking issues is the table in [README.md](README.md). For the generator:

- projected finders (`findManyProjected`, `findFirstProjected`), the most used missing members for the existing consumer (gap 13);
- `groupBy`, `aggregate`, `createMany`, `createManyAndReturn`, `findUniqueOrThrow`, `findFirstOrThrow` (gap 14);
- relation write fields in inputs (gap 15);
- filters on `Json` and list columns, and `select`, `where` and `orderBy` inside an include (gap 16);
- an `orderBy` whose priority differs from the schema's field order (gap 17);
- a constructor from `toJson()` output (gap 18);
- an `unknown` member for enums whose database type gained a value (issue #87): a generated enum throws `InvalidFieldValueException` on a label it does not know;
- checked-in output for more than one schema (gap 19).
