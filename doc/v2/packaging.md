# Version 2: packaging

> **Status on 2026-12-02: not started.** This page records what exists, the constraints, and the open questions. The decisions are the owner's; where one is not made, the page says "needs owner input". Tracking issues: #105 (name), #106 (publish plan), #107 (other databases), #108 (the 1.0.1 release of 1.x).

## What exists

| | 1.x | Version 2 |
| --- | --- | --- |
| Where | `main`: `pubspec.yaml`, `lib/`, `bin/`, `test/`, `example/` | Pull requests #109, #110, #111: `packages/schema`, `packages/runtime`, `packages/generator` |
| Package name | `prisma_flutter_connector`, on pub.dev | Working names `pfc_schema`, `pfc_runtime`, `pfc_generator` |
| Version | `1.0.0` (`pubspec.yaml` at `91d6da0`) | `2.0.0-dev.1` in each package |
| Publishable | Yes; `.github/workflows/publish.yml` publishes when a version tag is pushed | No: every package has `publish_to: none` |
| Layout | One package containing the runtime, the generator and a Sentry logger | A pub workspace: the root `pubspec.yaml` lists the three packages (this raises the root's SDK floor from 3.0 to 3.6, #109) |
| Dependencies a server gets | `args`, `code_builder`, `dart_style`, `postgres`, `sentry` and seven declared dependencies that no file under `lib/` or `bin/` imports (`collection`, `crypto`, `equatable`, `freezed_annotation`, `json_annotation`, `meta`, `uuid`) | `pfc_runtime`: `decimal`, `postgres` |

Version 2 is built in place beside 1.x and the two do not import each other ([decision](../decisions/2026-12-01-version-2-in-place-beside-1x.md)). The split into three packages, and the fact that the name is chosen when publishing, are recorded in [another decision](../decisions/2026-12-01-three-packages-name-at-publish.md).

## Constraints

- **A pub.dev package name cannot be changed in place.** A new name means new packages, and marking the old one discontinued with a pointer.
- **The runtime must stay free of build-time dependencies.** `pfc_runtime` does not depend on `pfc_schema` or `pfc_generator` (#111); the generator depends on both. A consumer adds the runtime as a dependency and the generator as a dev dependency.
- **Publishing is the owner's act.** No agent publishes or tags (`AGENTS.md` rules 2.1 and 2.2).
- **What ships.** `.pubignore` on this branch keeps `.github/`, `.claude/`, `AGENTS.md`, `CLAUDE.md`, `test/`, `scripts/` and the `Makefile` out of the 1.x archive. The `doc/` directory is not ignored, so these pages ship with a 1.x release unless that is changed. Needs owner input: whether `doc/v2/` and `doc/decisions/` should ship in a 1.x archive.

## Open questions

| Question | State |
| --- | --- |
| The package names for 2.0. | Needs owner input (#105). On 2026-12-01 the pub.dev API showed `dart_prisma`, `prisma_dart` and `prisma_client_dart` unclaimed, and `orm` in use by an existing Prisma-style client for Dart. Whether Prisma's brand terms permit the word in a package name has not been read. |
| One name with three packages (`<name>`, `<name>_generator`, `<name>_schema`), or something else. | Needs owner input. |
| A verified publisher. | `prisma_flutter_connector` has none. Needs owner input. |
| What happens to 1.x when 2.0 is published: how long it gets fixes, and when it is marked discontinued. | Needs owner input (#106). |
| Where 1.x code lives after 2.0: kept at the root, moved under `packages/`, or removed. | Not decided. Until then the root package and the workspace share one `pubspec.yaml`. |
| The first published version number of the new packages. | Not decided. |
| Per-package changelogs, licences, examples and `dart pub publish --dry-run` for each. | Not started (#106). Each package has a README; none has a `CHANGELOG.md`, a `LICENSE` or an `example/`. |
| SQLite and MySQL adapters. | After 2.0 ([decision](../decisions/2026-12-01-postgresql-only-for-2-0.md), #107). |
| `package:decimal` in the public API. | Accepted with a recorded trade-off ([decision](../decisions/2026-12-01-decimal-on-package-decimal.md)); to be revisited before publishing. |
