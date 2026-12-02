# DMMF dump tool

`dump.mjs` asks Prisma itself what a schema means (its DMMF) and prints the
answer in a small, stable JSON shape. `packages/schema` produces the same
shape from its own resolver (`normalizedDump`), and
`packages/schema/test/dmmf_parity_test.dart` compares the two. This is a
development and CI check only; nothing here ships in a package.

Prisma is pinned (`@prisma/get-dmmf` 7.10.1, with a lockfile) so the check is
reproducible. The package is the WebAssembly build of Prisma's schema parser:
it needs no database and no engine download.

## Use

```sh
cd tool/dmmf
npm ci

# Refresh the committed dump of the synthetic fixture
node dump.mjs ../../packages/schema/test/fixtures/synthetic \
  ../../packages/schema/test/fixtures/synthetic.dmmf.json

# Compare any other schema (file or directory); nothing is committed
node dump.mjs /path/to/schema.prisma /tmp/dmmf.json
cd ../../packages/schema
PFC_PARITY_SCHEMA=/path/to/schema.prisma PFC_PARITY_DMMF=/tmp/dmmf.json \
  dart test test/dmmf_parity_test.dart
```

`node_modules` is git-ignored. Do not commit it.

## What is compared

Per model: name, table name, database schema, compound primary key, compound
unique keys, and for every field, in declaration order: name, column name,
kind (scalar / enum / object / unsupported), type, list, required, id,
unique, `@updatedAt`, native type, default, relation name, foreign-key
fields, referenced fields, `onDelete`, `onUpdate`. Per enum: name, database
name, values and their database names.

Not compared, because DMMF does not carry it or carries it differently:
implicit join table names and their `A`/`B` sides, relation kind as such,
non-unique indexes, documentation comments, `@ignore`, and the contents of
`datasource` and `generator` blocks.
