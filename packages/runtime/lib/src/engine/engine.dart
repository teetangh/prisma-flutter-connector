/// Runs queries: plan, render, execute, decode, load relations.
library;

import 'package:pfc_runtime/src/adapter/adapter.dart';
import 'package:pfc_runtime/src/codec/codec.dart';
import 'package:pfc_runtime/src/errors/exceptions.dart';
import 'package:pfc_runtime/src/metadata/metadata.dart';
import 'package:pfc_runtime/src/query/planner.dart';
import 'package:pfc_runtime/src/query/query.dart';
import 'package:pfc_runtime/src/sql/ast.dart';

/// A result row: values by field name. Included relations appear under the
/// relation field's name, as a row (or null) for a to-one relation and as a
/// list of rows for a to-many relation.
typedef Row = Map<String, Object?>;

/// Executes queries against one database.
///
/// The engine is given the schema metadata and an adapter; it keeps no
/// global state. Generated clients build their typed API on top of it.
final class QueryEngine {
  QueryEngine({
    required SchemaMeta schema,
    required SqlDriverAdapter adapter,
    ValueCodec codec = const ValueCodec(),
    DateTime Function()? clock,
    String Function()? cuid,
    String Function()? uuid,
    int maxIncludeDepth = 5,
    int maxKeysPerRelationQuery = 5000,
  }) : this._(
          QueryPlanner(
            schema: schema,
            dialect: adapter.dialect,
            clock: clock,
            cuid: cuid,
            uuid: uuid,
          ),
          adapter,
          adapter,
          codec,
          maxIncludeDepth,
          maxKeysPerRelationQuery,
          false,
        );

  QueryEngine._(
    this._planner,
    this._adapter,
    this._executor,
    this._codec,
    this._maxIncludeDepth,
    this._maxKeysPerRelationQuery,
    this._inTransaction,
  );

  final QueryPlanner _planner;
  final SqlDriverAdapter _adapter;
  final SqlExecutor _executor;
  final ValueCodec _codec;
  final int _maxIncludeDepth;
  final int _maxKeysPerRelationQuery;
  final bool _inTransaction;

  /// The schema this engine was built with.
  SchemaMeta get schema => _planner.schema;

  /// Whether this engine runs inside a transaction.
  bool get isTransaction => _inTransaction;

  // ---------------------------------------------------------------------
  // Reads
  // ---------------------------------------------------------------------

  /// The row with the given unique key, or null.
  Future<Row?> findUnique(FindUniqueQuery query) async {
    final rows = await _rows(_planner.findUnique(query));
    await _include(_planner.model(query.model), rows, query.include, 1);
    return rows.isEmpty ? null : rows.first;
  }

  /// The first matching row, or null.
  Future<Row?> findFirst(FindFirstQuery query) async {
    final model = _planner.model(query.model);
    final rows = await _rows(_planner.findMany(
      model,
      where: query.where,
      orderBy: query.orderBy,
      take: 1,
      skip: query.skip,
    ));
    await _include(model, rows, query.include, 1);
    return rows.isEmpty ? null : rows.first;
  }

  /// All matching rows.
  Future<List<Row>> findMany(FindManyQuery query) async {
    final model = _planner.model(query.model);
    final rows = await _rows(_planner.findMany(
      model,
      where: query.where,
      orderBy: query.orderBy,
      take: query.take,
      skip: query.skip,
    ));
    await _include(model, rows, query.include, 1);
    return rows;
  }

  /// The number of matching rows.
  Future<int> count(CountQuery query) async {
    final result = await _run(_planner.count(query).statement);
    final value = result.rows.isEmpty ? null : result.rows.first.first;
    if (value is int) return value;
    if (value is BigInt) return value.toInt();
    throw InternalException(
      'COUNT(*) returned ${value.runtimeType} instead of an integer.',
    );
  }

  // ---------------------------------------------------------------------
  // Writes
  // ---------------------------------------------------------------------

  /// Insert one row and return it.
  Future<Row> create(CreateQuery query) async {
    final rows = await _rows(_planner.create(query));
    if (rows.isEmpty) {
      throw InternalException(
        'INSERT into ${query.model} returned no row.',
      );
    }
    await _include(_planner.model(query.model), rows, query.include, 1);
    return rows.first;
  }

  /// Update the row with the given unique key and return it. Throws
  /// [RecordNotFoundException] when there is no such row.
  Future<Row> update(UpdateQuery query) async {
    final model = _planner.model(query.model);
    final plan = _planner.update(query);
    // No data to write: the result is the row as it is.
    final rows = plan == null
        ? await _rows(_planner.findUnique(
            FindUniqueQuery(query.model, where: query.where),
          ))
        : await _rows(plan);
    if (rows.isEmpty) throw _notFound(model, 'update', query.where);
    await _include(model, rows, query.include, 1);
    return rows.first;
  }

  /// Update every matching row; returns how many were updated.
  Future<int> updateMany(UpdateManyQuery query) async {
    final plan = _planner.updateMany(query);
    if (plan == null) {
      // Nothing to write; report how many rows matched.
      return count(CountQuery(query.model, where: query.where));
    }
    return (await _run(plan.statement)).affectedRows;
  }

  /// Delete the row with the given unique key and return it, in one
  /// statement. Throws [RecordNotFoundException] when there is no such row.
  Future<Row> delete(DeleteQuery query) async {
    final rows = await _rows(_planner.delete(query));
    if (rows.isEmpty) {
      throw _notFound(_planner.model(query.model), 'delete', query.where);
    }
    return rows.first;
  }

  /// Delete every matching row; returns how many were deleted.
  Future<int> deleteMany(DeleteManyQuery query) async =>
      (await _run(_planner.deleteMany(query).statement)).affectedRows;

  /// Insert the row, or update it if its unique key already exists, in one
  /// statement; returns the row.
  Future<Row> upsert(UpsertQuery query) async {
    final rows = await _rows(_planner.upsert(query));
    if (rows.isEmpty) {
      throw InternalException('Upsert into ${query.model} returned no row.');
    }
    await _include(_planner.model(query.model), rows, query.include, 1);
    return rows.first;
  }

  // ---------------------------------------------------------------------
  // Transactions
  // ---------------------------------------------------------------------

  /// Run [body] in a transaction, using the driver's own transaction
  /// support. The engine passed to [body] runs every query inside it.
  ///
  /// Called on an engine that is already inside a transaction, [body] joins
  /// that transaction ([isolationLevel] is then ignored).
  Future<T> transaction<T>(
    Future<T> Function(QueryEngine transaction) body, {
    IsolationLevel? isolationLevel,
  }) {
    if (_inTransaction) return body(this);
    return _adapter.transaction(
      (executor) => body(QueryEngine._(
        _planner,
        _adapter,
        executor,
        _codec,
        _maxIncludeDepth,
        _maxKeysPerRelationQuery,
        true,
      )),
      isolationLevel: isolationLevel,
    );
  }

  /// Release the adapter's connection or pool.
  Future<void> close() => _adapter.close();

  // ---------------------------------------------------------------------
  // Execution
  // ---------------------------------------------------------------------

  Future<SqlResult> _run(SqlStatement statement) =>
      _executor.execute(_adapter.dialect.render(statement, codec: _codec));

  Future<List<Row>> _rows<S extends SqlStatement>(Plan<S> plan) async {
    final result = await _run(plan.statement);
    return [for (final raw in result.rows) _decode(raw, plan.columns, 0)];
  }

  Row _decode(List<Object?> raw, List<ColumnMeta> columns, int offset) => {
        for (var i = 0; i < columns.length; i++)
          columns[i].name: _codec.decode(
            raw[offset + i],
            _planner.typeOf(columns[i]),
            field: columns[i].name,
          ),
      };

  RecordNotFoundException _notFound(
    ModelMeta model,
    String operation,
    UniqueWhere where,
  ) =>
      RecordNotFoundException(
        '${model.name}.$operation: no row has ${where.values}.',
        model: model.name,
        where: where.values,
      );

  // ---------------------------------------------------------------------
  // Relation loading: one query per relation, for all parents at once
  // ---------------------------------------------------------------------

  Future<void> _include(
    ModelMeta model,
    List<Row> rows,
    Include? include,
    int depth,
  ) async {
    if (include == null || include.isEmpty) return;
    if (depth > _maxIncludeDepth) {
      throw InvalidQueryException(
        'Relations are included more than $_maxIncludeDepth levels deep '
        '(at ${model.name}). Load the deeper levels with a separate query.',
        model: model.name,
      );
    }

    for (final entry in include.relations.entries) {
      final relation = model.relation(entry.key);
      if (relation == null) {
        throw InvalidQueryException(
          model.column(entry.key) != null
              ? '"${entry.key}" on ${model.name} is not a relation field and '
                  'cannot be included.'
              : '${model.name} has no relation field "${entry.key}".',
          model: model.name,
          field: entry.key,
        );
      }
      await _loadRelation(model, relation, rows, entry.value, depth);
    }
  }

  Future<void> _loadRelation(
    ModelMeta model,
    RelationMeta relation,
    List<Row> parents,
    IncludeRelation options,
    int depth,
  ) async {
    // Distinct keys of the parents that can have related rows at all.
    final keys = <String, List<Object?>>{};
    for (final parent in parents) {
      final key = [for (final field in relation.localFields) parent[field]];
      if (key.contains(null)) continue;
      keys.putIfAbsent(_keyText(key), () => key);
    }

    final children = <String, List<Row>>{};
    final loaded = <Row>[];
    ModelMeta? target;

    final allKeys = keys.values.toList();
    final batchSize = _maxKeysPerRelationQuery ~/ relation.localFields.length;
    for (var start = 0; start < allKeys.length; start += batchSize) {
      final end = start + batchSize < allKeys.length
          ? start + batchSize
          : allKeys.length;
      final plan = _planner.loadRelation(
        model,
        relation,
        allKeys.sublist(start, end),
        where: options.where,
        orderBy: options.orderBy,
      );
      target = plan.target;
      final result = await _run(plan.statement);
      final offsets = plan.keyOffsets;
      for (final raw in result.rows) {
        final Row child;
        final List<Object?> key;
        if (offsets == null) {
          // Many-to-many: the parent's key is the first column.
          key = [
            _codec.decode(raw.first, _planner.typeOf(plan.keyColumns.single)),
          ];
          child = _decode(raw, plan.target.columns, 1);
        } else {
          child = _decode(raw, plan.target.columns, 0);
          key = [for (final column in plan.keyColumns) child[column.name]];
        }
        children.putIfAbsent(_keyText(key), () => []).add(child);
        loaded.add(child);
      }
    }

    for (final parent in parents) {
      final key = [for (final field in relation.localFields) parent[field]];
      final related = key.contains(null)
          ? const <Row>[]
          : (children[_keyText(key)] ?? const <Row>[]);
      parent[relation.name] = relation.isList
          ? List<Row>.of(related)
          : (related.isEmpty ? null : related.first);
    }

    if (target != null && loaded.isNotEmpty) {
      await _include(target, loaded, options.include, depth + 1);
    } else if (options.include != null && !options.include!.isEmpty) {
      // Nothing was loaded, but the nested include must still be valid.
      await _include(
        _planner.model(relation.target),
        const [],
        options.include,
        depth + 1,
      );
    }
  }

  /// A map key for a list of decoded key values. Values of different types
  /// that print alike cannot meet here: a key position always has one type.
  static String _keyText(List<Object?> key) => key.join('\u0000');
}
