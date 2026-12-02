# Version 2: the schema front end (`pfc_schema`)

> **Where this is.** `packages/schema` on pull request #109 (`feat/v2-schema-front-end`, head `ad15ca6` on 2026-12-02). Not on `main`. Statements below were checked against that head.

## What it is

A Dart implementation of the Prisma schema language: a lexer, a parser that produces an AST with source spans, and a resolver that turns one or more `.prisma` files into an immutable `ResolvedSchema`. It replaces the 1.x reader (`lib/src/generator/prisma_parser.dart` on `main`), which matches the schema with regular expressions and pairs relations by type name.

It does not run Prisma. The package has no dependencies; `package:pfc_schema/pfc_schema.dart` does no I/O and `package:pfc_schema/io.dart` adds reading a file or a directory from disk.

```mermaid
flowchart LR
    F[".prisma files"] --> L["Lexer<br/>tokens with spans"]
    L --> PA["Parser<br/>AST, recovers after errors"]
    PA --> RE["Resolver<br/>names, types, keys,<br/>defaults, relations"]
    RE --> RS["ResolvedSchema"]
    PA --> DG["Diagnostics<br/>code, message, path:line:column"]
    RE --> DG
```

## What exists

- **Blocks:** `datasource`, `generator`, `model`, `view`, `enum`, composite `type`.
- **Fields:** scalar, enum, relation, composite and `Unsupported("...")`, each required, optional or a list.
- **Attributes:** `@id`, `@@id`, `@unique`, `@@unique`, `@@index`, `@@fulltext`, `@default`, `@map`, `@@map`, `@updatedAt`, `@ignore`, `@@ignore`, `@@schema`, `@relation`, and native types such as `@db.VarChar(255)`.
- **Defaults as typed values:** literals, lists, enum values, and the functions `now`, `uuid`, `cuid`, `nanoid`, `ulid`, `autoincrement`, `sequence`, `dbgenerated`, `auto`.
- **Relations, paired by `@relation` name:** one-to-one, one-to-many and implicit many-to-many; which side holds the foreign key; the key fields and references (composite keys included); referential actions; and for many-to-many the join table and its `A` / `B` sides.
- **A schema in several files** (a directory of `.prisma` files is one schema).
- **Diagnostics:** nothing is skipped silently and bad input never throws. Every problem has a stable code, a message and a `path:line:column` position. The parser recovers at the next line or block, so one mistake does not hide the others, and a model whose body already has an error is not also reported as having no unique key.
- **A normalized dump** of the resolved schema in the same JSON shape that `tool/dmmf/dump.mjs` produces from Prisma's DMMF, and a function that diffs two dumps. This is what the parity check compares ([conformance.md](conformance.md)).

Names are kept exactly as written. Renaming for Dart (a model called `Class`, a field called `class`) is the generator's job.

### The rules taken from Prisma

| Rule | Source |
| --- | --- |
| An implicit many-to-many join table is named `_<relationName>`; an unnamed relation is named `<A>To<B>` from the two model names in sorted order. | `prisma/prisma-engines`, `psl/parser-database/src/relations.rs` and `psl/parser-database/src/walkers/relation/implicit_many_to_many.rs` |
| Side A is the model whose name sorts first; for a self-relation, the field whose name sorts first. | `psl/parser-database/src/relations.rs`, `ingest_relation` (read at commit `d1b3f377`) |
| For the field on side A, the record's own id is in column `A` and the related ids in column `B`. | `query-compiler/query-builders/sql-query-builder/src/model_extensions/relation.rs` (read at commit `d1b3f377`; the citation is added to the code by #111) |
| What DMMF contains: no `@ignore` fields, no `@@ignore` models, no `Unsupported` fields; `primaryKey` only for a block-level `@@id`; `isUnique` is false for the id. | Observed from `@prisma/get-dmmf` 7.10.1 output; the comparison accounts for it |

## What was measured

- 298 unit tests pass (lexer, parser, resolver, relations, multi-file, robustness, fixtures).
- Agreement with Prisma's DMMF on the two fixtures and on a production schema of 179 models, 165 enums, 3,140 fields and 320 relations (44 one-to-one, 270 one-to-many, 6 many-to-many): 0 mismatches. The production schema was read from outside the repository and is not committed.

## What does not exist yet

- **Validation is what a generator needs, not `prisma validate`.** Provider-specific rules (whether a referenced column is unique, which referential actions a database allows) are not checked. Issue #84 lists the errors that change generated code.
- **Native types are checked for PostgreSQL only.** For other providers they are recorded as written.
- **Views and composite types are parsed and resolved, but nothing downstream uses them**: the runtime metadata leaves composite fields out, and views are untested in the runtime. Issue #82.
- **`@@schema` is resolved** and carried into the metadata, but the runtime's treatment of a many-to-many join table across two database schemas is wrong (gap 11 in [README.md](README.md)). Issue #82.
- **The predicate of a partial index** (`@@index(..., where: ...)`) is parsed and not kept.
- **Parity is checked on two fixtures and one large schema**, not on a corpus with one fixture per language feature. Issue #83.
