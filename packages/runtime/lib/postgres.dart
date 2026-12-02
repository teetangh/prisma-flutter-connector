/// PostgreSQL adapter on `package:postgres`.
library;

import 'dart:async';

import 'package:pfc_runtime/pfc_runtime.dart';
import 'package:postgres/postgres.dart' as pg;

/// Runs statements on a `package:postgres` connection or pool.
///
/// Parameters are sent with explicit types, and transactions use the
/// driver's `runTx`, which pins one connection, issues `BEGIN` / `COMMIT` /
/// `ROLLBACK` itself and releases the connection afterwards.
final class PostgresAdapter implements SqlDriverAdapter {
  /// An adapter on a single [connection].
  PostgresAdapter.connection(pg.Connection connection)
      : _session = connection,
        _executor = connection;

  /// An adapter on a connection [pool].
  PostgresAdapter.pool(pg.Pool<Object?> pool)
      : _session = pool,
        _executor = pool;

  final pg.Session _session;
  final pg.SessionExecutor _executor;

  @override
  SqlDialect get dialect => const PostgresDialect();

  @override
  Future<SqlResult> execute(RenderedSql statement) =>
      _execute(_session, statement);

  @override
  Future<T> transaction<T>(
    Future<T> Function(SqlExecutor transaction) body, {
    IsolationLevel? isolationLevel,
  }) async {
    try {
      return await _executor.runTx(
        (session) => body(_SessionExecutor(session)),
        settings: isolationLevel == null
            ? null
            : pg.TransactionSettings(
                isolationLevel: switch (isolationLevel) {
                  IsolationLevel.readCommitted =>
                    pg.IsolationLevel.readCommitted,
                  IsolationLevel.repeatableRead =>
                    pg.IsolationLevel.repeatableRead,
                  IsolationLevel.serializable => pg.IsolationLevel.serializable,
                },
              ),
      );
    } on PrismaException {
      rethrow;
    } on pg.PgException catch (error) {
      // BEGIN or COMMIT itself failed.
      throw mapPostgresError(error);
    }
  }

  @override
  Future<void> close() => _executor.close();
}

final class _SessionExecutor implements SqlExecutor {
  _SessionExecutor(this._session);

  final pg.Session _session;

  @override
  Future<SqlResult> execute(RenderedSql statement) =>
      _execute(_session, statement);
}

Future<SqlResult> _execute(pg.Session session, RenderedSql statement) async {
  try {
    final result = await session.execute(
      statement.sql,
      parameters: [
        for (final parameter in statement.parameters) typedValue(parameter),
      ],
    );
    return SqlResult(
      rows: [for (final row in result) List<Object?>.of(row)],
      affectedRows: result.affectedRows,
    );
  } on pg.PgException catch (error) {
    throw mapPostgresError(error);
  } on TimeoutException catch (error) {
    throw QueryTimeoutException(
      'The statement timed out.',
      originalError: error,
      timeout: error.duration,
    );
  }
}

/// The typed exception for a driver [error].
PrismaException mapPostgresError(pg.PgException error) {
  if (error is pg.ServerException) {
    final code = error.code;
    // Serialization failure and deadlock: the transaction can be retried.
    if (code == '40001' || code == '40P01') {
      return TransactionException(
        error.message,
        originalError: error,
        context: {'sqlState': code},
      );
    }
    return PrismaErrorMapper.fromPostgresError(
      error.message,
      sqlState: code,
      constraintName: error.constraintName,
      originalError: error,
    );
  }
  return ConnectionException(error.message, originalError: error);
}

/// The driver value for [parameter], carrying its PostgreSQL type.
pg.TypedValue<Object> typedValue(BoundParameter parameter) {
  final value = parameter.value;
  final type = parameter.type;

  if (type.isArray) {
    final list = value as List<Object?>?;
    List<T>? cast<T>() => list?.cast<T>();
    return switch (type.base) {
      WireBase.text => pg.TypedValue(pg.Type.textArray, cast<String>()),
      WireBase.uuid => pg.TypedValue(pg.Type.uuidArray, cast<String>()),
      WireBase.boolean => pg.TypedValue(pg.Type.booleanArray, cast<bool>()),
      WireBase.int2 => pg.TypedValue(pg.Type.smallIntegerArray, cast<int>()),
      WireBase.int4 => pg.TypedValue(pg.Type.integerArray, cast<int>()),
      WireBase.int8 => pg.TypedValue(pg.Type.bigIntegerArray, cast<int>()),
      WireBase.float8 => pg.TypedValue(pg.Type.doubleArray, cast<double>()),
      WireBase.timestamp =>
        pg.TypedValue(pg.Type.timestampArray, cast<DateTime>()),
      WireBase.timestamptz =>
        pg.TypedValue(pg.Type.timestampTzArray, cast<DateTime>()),
      WireBase.date => pg.TypedValue(pg.Type.dateArray, cast<DateTime>()),
      WireBase.json ||
      WireBase.jsonb =>
        pg.TypedValue(pg.Type.jsonbArray, list),
      WireBase.bytea =>
        pg.TypedValue(pg.Type.byteArrayArray, cast<List<int>>()),
      // The dialect sends numeric arrays as text[] with a cast.
      WireBase.numeric => pg.TypedValue(
          pg.Type.textArray,
          list?.map((e) => '$e').toList(),
        ),
    };
  }

  return switch (type.base) {
    WireBase.text => pg.TypedValue(pg.Type.text, value as String?),
    WireBase.uuid => pg.TypedValue(pg.Type.uuid, value as String?),
    WireBase.boolean => pg.TypedValue(pg.Type.boolean, value as bool?),
    WireBase.int2 => pg.TypedValue(pg.Type.smallInteger, value as int?),
    WireBase.int4 => pg.TypedValue(pg.Type.integer, value as int?),
    WireBase.int8 => pg.TypedValue(pg.Type.bigInteger, value as int?),
    WireBase.float8 => pg.TypedValue(pg.Type.double, value as double?),
    WireBase.numeric => pg.TypedValue(pg.Type.numeric, value),
    WireBase.timestamp => pg.TypedValue(pg.Type.timestamp, value as DateTime?),
    WireBase.timestamptz =>
      pg.TypedValue(pg.Type.timestampTz, value as DateTime?),
    WireBase.date => pg.TypedValue(pg.Type.date, value as DateTime?),
    // A null here is SQL NULL, not the JSON value null.
    WireBase.json =>
      pg.TypedValue<Object>(pg.Type.json, value, isSqlNull: value == null),
    WireBase.jsonb =>
      pg.TypedValue<Object>(pg.Type.jsonb, value, isSqlNull: value == null),
    WireBase.bytea => pg.TypedValue(pg.Type.byteArray, value as List<int>?),
  };
}
