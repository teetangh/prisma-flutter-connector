# Fixtures are synthetic; a consumer's schema is never committed

## Context

- The bar for version 2 is that it works on a large real schema: the known consumer's had 179 models and 165 enums when read on 2026-12-01.
- That schema belongs to another repository and describes a private product.
- This repository's `doc/` directory is not excluded from the published package archive (`.pubignore`), so anything written there can ship to pub.dev.
- `.gitignore` on `main` already ignores `test/integration/complex/` with the comment that complex test schemas are not for a public repository.

## Decision

Test fixtures are written for this repository: small, invented schemas that contain the constructs that matter. A consumer's real schema is never committed, in whole or in part: not the file, not model or field lists, not excerpts in documents or pull requests. It may be read from outside the repository as a test input, and only counts (models, enums, fields, relations, mismatches, generated files and lines, timings) are written down.

## Consequences

- The synthetic fixture has to be kept honest: when a real schema exposes a construct the fixtures lack, the fix is a new synthetic case that reproduces the construct, not a copy of the real model.
- "Works on the real schema" is verified by hand, outside CI, and reported as numbers. CI proves the fixtures only.
- Reviewers check new `.prisma` files for anything that looks copied from a real application (defect class l in the workflow skill).

## Alternatives considered

- **Commit the real schema as a private fixture.** The strongest test, and a leak of another repository's design into this one and into any published archive.
- **Fetch it in CI from the other repository.** Needs credentials in this repository's CI and couples its checks to another repository's changes.

## Status

Accepted by the owner on 2026-12-01. Not expected to be reopened.
