# The schema is read by a Dart parser, checked against Prisma's DMMF in CI

## Context

- The generator must understand a Prisma schema exactly as Prisma does: relation pairing, keys, defaults, native types, join-table names.
- Prisma can describe a schema itself, as DMMF, through its Node packages (`@prisma/get-dmmf` is the WebAssembly build of its parser and needs no database).
- The consumer's build runs in Dart. Requiring Node and a Prisma installation to generate a Dart client adds a toolchain to every build, and a server image.
- The 1.x reader uses regular expressions and pairs relations by type name; that is where the relation defects came from.

## Decision

The schema is read by a parser and resolver written in Dart (`packages/schema`, pull request #109), with no Prisma or Node dependency at build or run time. Prisma's DMMF is the reference: a CI job dumps DMMF for the fixtures with a pinned Prisma version and compares it, in a normalized form, with what the Dart resolver produces. Any difference fails the job.

Where DMMF does not carry a fact (implicit join-table names and `A` / `B` columns), the reference is the tables Prisma's CLI creates in a PostgreSQL service container, read through `information_schema` (pull request #110), and Prisma's source for the rule, cited in the code (pull request #111).

## Consequences

- Generating a client needs only Dart. Node runs in CI, pinned by lockfiles under `tool/`, and never in the repository's working tree (`AGENTS.md` rule 2.5).
- The Dart parser has to follow the Prisma schema language as it changes. The pinned Prisma version is the definition of "agrees"; raising the pin is a deliberate change that may surface differences.
- Parity is only as good as the fixtures. Two fixtures and one large schema read from outside the repository agree today; a corpus with one fixture per feature is issue #83.
- Validation is narrower than `prisma validate`: the resolver refuses what would change generated code, not everything Prisma refuses (issue #84).

## Alternatives considered

- **Consume DMMF at build time** (run Prisma, generate from its JSON). Exact by construction, but requires Node and Prisma wherever the generator runs, and ties the generator to DMMF's shape, which omits join-table details and ignored fields.
- **Keep the regular-expression reader and fix cases.** Each fix was a new special case; there is no model of the language to test against.

## Status

Accepted by the owner on 2026-12-01. Reopen if keeping up with the schema language costs more than running Prisma at build time would.
