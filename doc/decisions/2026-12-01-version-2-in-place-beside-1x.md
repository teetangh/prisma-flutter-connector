# Version 2 is rebuilt in place, beside 1.x

## Context

- 1.x is the published package `prisma_flutter_connector` (1.0.0 on `main` at `91d6da0`). Its runtime builds SQL by concatenating strings in one 3,279-line class (`lib/src/runtime/query/sql_compiler.dart`), infers parameter types from values, and keeps schema metadata in a process-global registry. Its generator reads the schema with regular expressions and emits Freezed classes (`lib/src/generator/`).
- An audit on 2026-12-01 found defects that follow from that design rather than from single lines: a unique `update` or `delete` with an empty key compiled to a statement with no `WHERE`; two relations between the same pair of models were confused; `cuid()` produced a UUID. Pull request #80 fixes those for 1.x as release 1.0.1 (issue #108).
- There is one known production consumer. It pins an older 0.x release and has several hundred call sites against the generated client.
- The repository has history, issues, CI and a pub.dev name.

## Decision

Version 2 is a rebuild, written in this repository under `packages/`, beside the 1.x code, which stays where it is and keeps receiving fixes. The two generations do not import each other. Version 2 is delivered as stacked pull requests (schema front end, runtime, generator) under tracker #81.

## Consequences

- The published package keeps working and can release 1.0.1 without waiting for version 2.
- The root `pubspec.yaml` is both the 1.x package and the workspace root for the version 2 packages; the workspace raises the root's minimum Dart SDK from 3.0 to 3.6 (pull request #109).
- Two generators and two runtimes live in one tree until 1.x is retired. Review and CI must keep them apart: the 1.x workflows and the version 2 workflows are separate files.
- Generated names in version 2 follow 1.x where the feature exists, so the consumer's call sites move with a list of differences (`doc/v2/migration-from-1.x.md` on pull request #111) rather than a rewrite.
- When and how 1.x is retired is not decided ([packaging](../v2/packaging.md)).

## Alternatives considered

- **Refactor 1.x in place.** The string-concatenating compiler and value-based typing are the design; fixing them is replacing them, with every intermediate state shipped to the published package.
- **A new repository.** Loses the issue history and CI, and splits the 1.0.1 fixes from the rebuild that learns from them.
- **Adopt an existing Dart ORM.** Not evaluated in depth; the consumer's requirement is to read an existing Prisma schema it does not own.

## Status

Accepted by the owner on 2026-12-01. Reopen if 1.x maintenance and version 2 start to conflict in the shared root (dependencies, SDK floor, CI).
