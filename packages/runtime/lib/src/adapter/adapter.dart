/// The seam between the runtime and a database driver.
library;

import 'package:pfc_runtime/src/sql/dialect.dart';

/// What a statement returned.
final class SqlResult {
  const SqlResult({required this.rows, required this.affectedRows});

  /// Result rows, each a list of driver values in select-list order.
  final List<List<Object?>> rows;

  /// Number of rows the statement inserted, updated or deleted.
  final int affectedRows;
}

/// Something statements can be run on: a connection, a pool, or an open
/// transaction.
abstract interface class SqlExecutor {
  Future<SqlResult> execute(RenderedSql statement);
}

/// Transaction isolation levels.
enum IsolationLevel { readCommitted, repeatableRead, serializable }

/// A database driver, wrapped for the runtime.
///
/// Implementations translate driver errors into the typed exceptions of this
/// package and use the driver's own transaction support.
abstract interface class SqlDriverAdapter implements SqlExecutor {
  /// The dialect statements for this driver are rendered with.
  SqlDialect get dialect;

  /// Run [body] in a transaction. It commits when [body] completes and rolls
  /// back when [body] throws; the error is rethrown.
  Future<T> transaction<T>(
    Future<T> Function(SqlExecutor transaction) body, {
    IsolationLevel? isolationLevel,
  });

  /// Release the connection or pool.
  Future<void> close();
}
