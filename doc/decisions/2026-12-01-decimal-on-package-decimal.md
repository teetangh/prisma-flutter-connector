# `Decimal` is `Decimal` from `package:decimal`

## Context

- Prisma's `Decimal` maps to PostgreSQL `numeric`, which holds exact decimal values of arbitrary precision. The consumer stores money and exchange rates in such columns.
- Dart has no decimal type in its SDK.
- 1.x generates `Decimal` fields as `double` (`lib/src/generator/cb_model_generator.dart` on `main`), which cannot hold `numeric` values exactly.
- `package:postgres` returns `numeric` as a `String` and accepts a `String` for a `numeric` parameter, so the driver itself loses nothing.
- `package:decimal` (3.x) provides an exact `Decimal` built on `package:rational`. On pub.dev it has no verified publisher. It brings `rational` and `intl` as transitive dependencies.

## Decision

In version 2, a `Decimal` field is a `Decimal` from `package:decimal`: in rows from the runtime, in generated model classes and inputs, and in `DecimalFilter`. The codec sends and reads it as text, so no digit passes through a `double`. `toJson()` writes it as a string.

## Consequences

- Values round-trip exactly; this is tested on PostgreSQL 17 with `Decimal(18, 6)` columns, including a negative value (pull request #110).
- `package:decimal` becomes part of the public API of the runtime and of every generated client: consumers import it to construct values, and a breaking release of it is a breaking change here.
- **The trade-off.** The package has no verified publisher, so the public API rests on a dependency whose maintenance and provenance this repository does not control. That is a supply-chain and continuity risk accepted for now.
- 1.x call sites that treat these fields as `double` change (listed in the migration page on pull request #111).

## Alternatives considered

- **`double`** (as 1.x). Loses exactness; wrong for money.
- **`String`.** Exact and dependency-free, but pushes parsing and arithmetic to every caller and makes filters untyped.
- **A small decimal type owned by this repository.** Removes the dependency and adds arithmetic code to maintain and test; could wrap or re-export later without changing the wire format.
- **`BigInt` plus a scale.** Exact, but the scale is per column and the type would not be self-describing.

## Status

Accepted for the open pull requests (chosen in #110, recorded at the review of #111 on 2026-12-02). Revisit before publishing: check the package's publisher and maintenance state then, and decide between keeping it, pinning it, or owning a small type behind the same API.
