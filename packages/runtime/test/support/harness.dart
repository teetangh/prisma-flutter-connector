import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:pfc_runtime/pfc_runtime.dart';
import 'package:pfc_runtime/schema_bridge.dart';
import 'package:pfc_schema/io.dart';
import 'package:pfc_schema/pfc_schema.dart' as schema;

/// Directory of the schema package's synthetic fixture, whether tests are
/// started from packages/runtime or from the workspace root.
String syntheticFixturePath() {
  for (final base in [
    '../schema/test/fixtures/synthetic',
    'packages/schema/test/fixtures/synthetic',
  ]) {
    final candidate = p.normalize(p.join(Directory.current.path, base));
    if (Directory(candidate).existsSync()) return candidate;
  }
  throw StateError(
    'Cannot find the synthetic fixture from ${Directory.current.path}.',
  );
}

/// Runtime metadata of the synthetic fixture.
final SchemaMeta fixtureMeta = () {
  final result = loadSchemaFromPath(syntheticFixturePath());
  if (result.hasErrors) {
    throw StateError('Fixture has errors: ${result.errors.join('\n')}');
  }
  return buildSchemaMeta(result.schema);
}();

/// Runtime metadata for a schema held in a string.
SchemaMeta metaOf(String text) {
  final result = schema.loadSchemaString(text);
  if (result.hasErrors) {
    throw StateError('Schema has errors: ${result.errors.join('\n')}');
  }
  return buildSchemaMeta(result.schema);
}

const dialect = PostgresDialect();

/// A fixed instant used as "now" in tests.
final DateTime fixedNow = DateTime.utc(2030, 1, 2, 3, 4, 5, 678);

/// A planner on the fixture with a fixed clock and predictable ids.
QueryPlanner fixturePlanner({SchemaMeta? meta}) {
  var cuids = 0;
  var uuids = 0;
  return QueryPlanner(
    schema: meta ?? fixtureMeta,
    dialect: dialect,
    clock: () => fixedNow,
    cuid: () => 'cuid-${++cuids}',
    uuid: () => 'uuid-${++uuids}',
  );
}

/// Render [statement] with the PostgreSQL dialect.
RenderedSql render(SqlStatement statement) => dialect.render(statement);

/// An adapter that records every statement and answers from a script.
final class FakeAdapter implements SqlDriverAdapter {
  /// Statements executed, in order.
  final List<RenderedSql> statements = [];

  /// Answers handed out in order; when it runs out, empty results follow.
  final List<SqlResult> script = [];

  /// Error to throw from the next `execute`, once.
  Object? failNext;

  int transactionsStarted = 0;
  int transactionsCommitted = 0;
  int transactionsRolledBack = 0;
  IsolationLevel? lastIsolationLevel;
  bool closed = false;

  /// Statements executed inside a transaction, by statement index.
  final Set<int> inTransaction = {};

  bool _open = false;

  void answer(List<List<Object?>> rows, {int? affectedRows}) => script.add(
        SqlResult(rows: rows, affectedRows: affectedRows ?? rows.length),
      );

  @override
  SqlDialect get dialect => const PostgresDialect();

  @override
  Future<SqlResult> execute(RenderedSql statement) async {
    if (_open) inTransaction.add(statements.length);
    statements.add(statement);
    final failure = failNext;
    if (failure != null) {
      failNext = null;
      throw failure;
    }
    return script.isEmpty
        ? const SqlResult(rows: [], affectedRows: 0)
        : script.removeAt(0);
  }

  @override
  Future<T> transaction<T>(
    Future<T> Function(SqlExecutor transaction) body, {
    IsolationLevel? isolationLevel,
  }) async {
    transactionsStarted++;
    lastIsolationLevel = isolationLevel;
    _open = true;
    try {
      final result = await body(this);
      transactionsCommitted++;
      return result;
    } catch (_) {
      transactionsRolledBack++;
      rethrow;
    } finally {
      _open = false;
    }
  }

  @override
  Future<void> close() async {
    closed = true;
  }

  /// SQL text of every statement executed.
  List<String> get sql => [for (final s in statements) s.sql];
}

/// An engine on the fixture over a [FakeAdapter].
(QueryEngine, FakeAdapter) fixtureEngine({
  SchemaMeta? meta,
  ValueCodec codec = const ValueCodec(),
  int maxIncludeDepth = 5,
  int maxKeysPerRelationQuery = 5000,
}) {
  final adapter = FakeAdapter();
  var cuids = 0;
  var uuids = 0;
  final engine = QueryEngine(
    schema: meta ?? fixtureMeta,
    adapter: adapter,
    codec: codec,
    clock: () => fixedNow,
    cuid: () => 'cuid-${++cuids}',
    uuid: () => 'uuid-${++uuids}',
    maxIncludeDepth: maxIncludeDepth,
    maxKeysPerRelationQuery: maxKeysPerRelationQuery,
  );
  return (engine, adapter);
}
