# Three packages; the name is chosen at publish

## Context

- 1.x is one package that contains the runtime, the generator (with `code_builder` and `dart_style`) and a Sentry logger, so a server depends on build-time code. On `main` at `91d6da0` its `pubspec.yaml` also declares seven dependencies that no file under `lib/` or `bin/` imports.
- The current name, `prisma_flutter_connector`, says "Flutter", and since 1.0.0 the package does not depend on Flutter. A pub.dev name cannot be changed in place.
- Whether Prisma's brand terms allow the word in a package name has not been read (issue #105).

## Decision

Version 2 is three packages:

- **schema** — the parser and resolver; no dependencies.
- **runtime** — what a server ships; depends on the database driver and the decimal type, and not on the schema package or the generator.
- **generator** — a build-time tool; depends on the other two.

Until publishing they carry working names (`pfc_schema`, `pfc_runtime`, `pfc_generator`) and `publish_to: none`. The real names are chosen when version 2 is published, not before.

## Consequences

- A consumer's server depends on the runtime only; the generator is a dev dependency. Pull request #111 removes the last import of the schema package from the runtime.
- The working names appear in imports, documents and generated code. Renaming at publish is a mechanical change across all three packages and the generated output, and regenerating consumers' clients.
- Three packages need three changelogs, licences and publish checks (issue #106).

## Alternatives considered

- **One package, as in 1.x.** Keeps a single version number; keeps the parser and generator in every server.
- **Two packages (runtime, generator-with-parser).** Simpler; but the schema model is also useful to tools that are not the generator, and keeping it separate keeps it free of dependencies.
- **Choose the name now.** Would let documents use the final name, but the brand question is open and nothing is publishable yet.

## Status

Accepted by the owner on 2026-12-01. The names themselves need owner input (issue #105).
