# Review defect classes

This is the catalogue the `independent-reviewer` agent hunts through, and a checklist for any reviewer of runtime, generator or schema code in this repository. Each class gives the pattern in one sentence, where it bites, and a concrete way to look for it in a diff. In the commands, `<base>` is the pull request's base branch and `<head>` the commit under review, never the worktree's `HEAD`.

"Where it bites" names 1.x code on `main` at commit `91d6da0` (2026-12-02), where the defect exists or existed, and the place in version 2 (pull requests #109 to #111) that shows the correct pattern. The format is ported from the consumer's application repositories; the classes are written for an ORM.

**Keep it current.** A builder who fixes a review finding that fits none of the classes below adds a new class here in the same pull request, in the same three parts. When a "where it bites" example is fixed or removed, replace it.

## a. SQL assembled outside the dialect

**Pattern.** SQL text is concatenated where a query is planned, so quoting, casing, placeholders and provider differences are decided in many places and one of them is wrong.

**Where it bites.** 1.x: `lib/src/runtime/query/sql_compiler.dart` is one class that concatenates SQL with provider checks inline; `relation_compiler.dart` builds `JOIN` text of its own. Version 2: only `packages/runtime/lib/src/sql/postgres_dialect.dart` writes SQL text; the planner builds `Select` / `Insert` / `Update` / `Delete` nodes.

**How to look for it.** `git diff origin/<base>...<head> -- packages/runtime/lib | grep -nE "^\+.*'[^']*\b(SELECT|INSERT|UPDATE|DELETE|WHERE|JOIN|ORDER BY|LIMIT)\b"` and check that every hit is in the dialect file. In the generator, the same search must return nothing.

## b. A value that reaches SQL unbound

**Pattern.** A value from a caller (a filter value, a sort direction, a `nulls` position, a limit, an identifier) is interpolated into SQL text instead of being a bound parameter or an enum the dialect renders.

**Where it bites.** 1.x wrote `nulls` and a computed sort direction into SQL from strings, and did not escape `%`, `_` and `\` in `LIKE` patterns (`sql_compiler.dart`). Version 2: values are `Param` nodes; direction, nulls position, join type and operators are enums; `LIKE` patterns are escaped by the dialect with an explicit `ESCAPE`.

**How to look for it.** `git diff origin/<base>...<head> -- packages/runtime/lib/src/sql | grep -nE '^\+.*\$\{?[a-zA-Z_.]+\}?'` lists every interpolation added to the dialect. Each must be an identifier that went through the quoting function, a placeholder index, or a keyword chosen by a `switch` over an enum. Anything else is the defect.

## c. An update or delete without a predicate

**Pattern.** A write that should touch one row is built with an empty or partial condition and touches every row, or a "unique" operation accepts something that is not a unique key.

**Where it bites.** 1.0.0 compiled `update` / `delete` with an empty unique `where` to a statement with no `WHERE` (fixed for 1.x by pull request #80). Version 2: `Update.where` and `Delete.where` are required and non-nullable in `packages/runtime/lib/src/sql/ast.dart`; "all rows" is `SqlExpr.all`, used only by `updateMany` / `deleteMany`; `UniqueWhere` must be exactly one complete unique key with no null, checked in the planner before SQL exists.

**How to look for it.** `git diff origin/<base>...<head> | grep -nE '^\+.*(SqlExpr\.all|Update\(|Delete\(|UniqueWhere\()'`. For each hit: where does the predicate come from, can it be empty, and is there a test that passes an empty key, a partial compound key and a null value and expects `InvalidWhereUniqueException` with no statement executed?

## d. A type inferred from a value

**Pattern.** The wire type of a parameter, or the Dart type of a result, is guessed from the value at run time, so a string that looks like a date becomes a timestamp, a `Decimal` becomes a `double`, and an empty result changes the types.

**Where it bites.** 1.x guessed parameter types from values and result types from the first row (`sql_compiler.dart`, `lib/src/runtime/adapters/postgres_adapter.dart`), and generated `Decimal` as `double`. Version 2: `ValueCodec` encodes and decodes from `ColumnMeta` (`packages/runtime/lib/src/codec/codec.dart`); the dialect maps schema types to wire types in `wireFor`.

**How to look for it.** `git diff origin/<base>...<head> -- packages/runtime/lib | grep -nE '^\+.*(is (String|int|double|num|DateTime|bool|List|Map)\b|tryParse|runtimeType)'`. A type test is acceptable inside the codec when it validates a value against the column's declared kind; it is the defect when it chooses the type.

## e. A test that asserts only strings

**Pattern.** A test compares rendered SQL (or generated source) with a literal and nothing else, so it pins formatting, passes for SQL the database rejects, and fails for harmless changes.

**Where it bites.** Many 1.x unit tests assert SQL strings (`test/unit/sql_compiler_test.dart`); no 1.x test follows the path a consumer uses. Version 2 pairs rendered-SQL tests with a PostgreSQL 17 integration suite (`packages/runtime/test/integration/postgres_test.dart`, #110) and an end-to-end suite through a generated client (`packages/generator/test/e2e/`, #111).

**How to look for it.** For each test the diff adds, ask what would have to be wrong for it to fail, and whether PostgreSQL would have to agree. A change to SQL, codecs, relations or transactions that adds only string assertions lists the database behaviour under "Not verified" or adds a case to the integration or end-to-end suite.

## f. A generated-code compatibility break

**Pattern.** A change to the generator renames or retypes something callers use (a class, a delegate method, a parameter, a field's Dart type, an enum value's name), and nothing records it.

**Where it bites.** Generated names are the 1.x names by rule (`packages/generator/lib/src/naming.dart`, #111), and the differences are listed in `doc/v2/migration-from-1.x.md` (#111). The checked-in client under `packages/generator/test/golden/synthetic/` makes every change to the output visible in the diff.

**How to look for it.** `git diff --stat origin/<base>...<head> -- packages/generator/test/golden`. Any change there is a change to what consumers compile against: read it, and check that the migration page and the generator's README say the same. A generator change with no golden change, when the output should have changed, means the golden was not refreshed.

## g. Metadata that disagrees with the schema

**Pattern.** The runtime is told something about the database that the schema does not say: a wrong table or column name after `@map`, the wrong side of a relation, the wrong join table or `A` / `B` column, a default treated as client-side when the database owns it.

**Where it bites.** 1.0.0 resolved relations by type name only, so two relations between the same pair of models were confused (fixed for 1.x by #80). Version 2 compares the resolver with Prisma's DMMF in CI (#109), checks tables, columns and join tables through `information_schema` (#110), and checks the many-to-many self-relation sides with a raw row (#111).

**How to look for it.** A diff under `packages/schema/lib/src/resolver/` or `packages/generator/lib/src/schema_bridge.dart` needs a fixture that exercises the changed rule, and the DMMF parity job must have run on the head. Where Prisma's DMMF does not carry the fact (join-table names, `A` / `B`), the proof is a database test, and the pull request cites the Prisma source the rule was read from.

## h. A write that is not atomic

**Pattern.** One logical operation issues several statements outside a transaction, or a helper inside a transaction callback uses the outer client, so a failure leaves partial rows.

**Where it bites.** 1.x issued `BEGIN` / `COMMIT` as plain statements on a shared connection. Version 2 uses the driver's `runTx`, and the engine handed to the callback is bound to the transaction (`packages/runtime/lib/src/engine/engine.dart`). Nested writes do not exist yet in version 2; when they are added, this class is the first thing to check.

**How to look for it.** For each operation the diff adds, count its statements. More than one write needs a transaction and a test that makes the second statement fail and then counts rows. In a `$transaction` callback, `git diff ... | grep -nE '^\+.*\bprisma\.'` inside the callback body is the defect: it must be the `tx` client.

## i. An unbounded read or an unbounded key list

**Pattern.** A relation is loaded with one query per parent row, or with an `IN` list of unlimited size, or a list is read with no limit where the caller cannot page.

**Where it bites.** 1.x loaded includes as one statement of `LEFT JOIN`s regrouped in Dart, multiplying rows for two to-many relations. Version 2 loads one query per relation per level and batches keys (`maxKeysPerRelationQuery` in the engine).

**How to look for it.** For a change to relation loading, find the test that counts statements for an include over several parents, and the one that crosses the key batch size.

## j. A failure that is not a typed exception

**Pattern.** A path a caller can reach throws `Exception`, `ArgumentError`, `StateError` or a driver error, so callers cannot tell a missing row from a constraint violation from a programming error.

**Where it bites.** 1.x generated delegates threw bare `Exception('... not found')` and the compiler threw `ArgumentError` / `UnsupportedError`. Version 2 has one hierarchy under `PrismaException` (`packages/runtime/lib/src/errors/exceptions.dart`) and maps SQLSTATE codes in the adapter.

**How to look for it.** `git diff origin/<base>...<head> -- packages/runtime/lib packages/generator/lib | grep -nE '^\+.*throw (Exception|ArgumentError|StateError|UnsupportedError|FormatException)\('`. Each hit on a path reachable from a query is the defect. (The generator's own command-line errors are a separate hierarchy.)

## k. A command, test or workflow that can reach a remote database, publish, or tag

**Pattern.** A script, test, make target, workflow or agent instruction connects to whatever a database variable holds, or publishes or tags as a side effect.

**Where it bites.** `.github/workflows/publish.yml` publishes on a pushed version tag. `.github/workflows/supabase-integration.yml` connects to a hosted database when its secrets are present. The version 2 suites refuse any host but `localhost`, `127.0.0.1` and `::1` before emptying tables.

**How to look for it.** `git diff origin/<base>...<head> | grep -nE '^\+.*(DATABASE_URL|PFC_TEST_DATABASE_URL|SUPABASE|db push|migrate (dev|deploy|reset)|pub publish|git tag|--tags)'`. Each database hit needs a guard that refuses a non-local host; a publish or tag hit outside `publish.yml` is the defect.

## l. A consumer's schema, or a dependency directory, in the tree

**Pattern.** A real schema (or model and field names copied from one) is committed as a fixture, or `node_modules` is committed or left in a checkout.

**Where it bites.** `.gitignore` on `main` ignores `test/integration/complex/` for this reason. Version 2 fixtures are synthetic and say so in their README (#109).

**How to look for it.** `git diff --stat origin/<base>...<head> -- '*.prisma'` and read every schema file added: is it small, invented, and written for the feature it tests? `git diff --name-only origin/<base>...<head> | grep -c node_modules` must be 0.
