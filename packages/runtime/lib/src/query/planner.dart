/// Plans queries into SQL trees.
library;

import 'package:pfc_runtime/src/errors/exceptions.dart';
import 'package:pfc_runtime/src/ids/cuid.dart';
import 'package:pfc_runtime/src/ids/uuid.dart';
import 'package:pfc_runtime/src/metadata/metadata.dart';
import 'package:pfc_runtime/src/query/query.dart';
import 'package:pfc_runtime/src/sql/ast.dart';
import 'package:pfc_runtime/src/sql/dialect.dart';

/// A statement and the columns its result rows hold, in order.
final class Plan<S extends SqlStatement> {
  const Plan(this.statement, this.columns);

  final S statement;

  /// Columns of each result row; empty when the statement returns no rows.
  final List<ColumnMeta> columns;
}

/// Checks queries against the schema and turns them into SQL trees.
///
/// Every problem with a query is reported here, as a typed exception, before
/// any SQL exists: unknown models and fields, incomplete unique keys, values
/// missing for required fields.
final class QueryPlanner {
  QueryPlanner({
    required this.schema,
    required this.dialect,
    DateTime Function()? clock,
    String Function()? cuid,
    String Function()? uuid,
  })  : _clock = clock ?? _utcNow,
        _cuid = cuid ?? Cuid.generate,
        _uuid = uuid ?? Uuid.v4;

  final SchemaMeta schema;
  final SqlDialect dialect;
  final DateTime Function() _clock;
  final String Function() _cuid;
  final String Function() _uuid;

  static DateTime _utcNow() => DateTime.now().toUtc();

  /// Alias of the table a statement is about.
  static const String rootAlias = 't0';

  // ---------------------------------------------------------------------
  // Lookups
  // ---------------------------------------------------------------------

  /// The model called [name]; throws [InvalidQueryException] if unknown.
  ModelMeta model(String name) {
    final meta = schema.model(name);
    if (meta != null) return meta;
    throw InvalidQueryException(
      'Model "$name" is not part of the schema this client was built from.',
      model: name,
    );
  }

  ColumnMeta _column(ModelMeta model, String field, String what) {
    final column = model.column(field);
    if (column != null) return column;
    if (model.relation(field) != null) {
      throw InvalidQueryException(
        '"$field" on ${model.name} is a relation field and cannot be used '
        'as $what.',
        model: model.name,
        field: field,
      );
    }
    throw InvalidQueryException(
      '${model.name} has no field "$field" (used as $what).',
      model: model.name,
      field: field,
    );
  }

  /// The SQL type of [column], with its enum resolved.
  SqlType typeOf(ColumnMeta column) {
    final enumName = column.enumName;
    return SqlType.ofColumn(
      column,
      enumMeta: enumName == null ? null : schema.enumMeta(enumName),
    );
  }

  TableRef _table(ModelMeta model, {String? alias}) =>
      TableRef(model.table, schema: model.schema, alias: alias);

  /// The select list that reads every column of [model].
  List<SelectItem> readColumns(ModelMeta model, {String? qualifier}) => [
        for (final column in model.columns)
          SelectItem(
            dialect.readExpression(
              ColumnRef(column.column, qualifier: qualifier),
              typeOf(column),
            ),
          ),
      ];

  // ---------------------------------------------------------------------
  // Unique keys
  // ---------------------------------------------------------------------

  /// The predicate selecting the single row addressed by [where].
  ///
  /// [where] must name exactly the fields of the primary key or of one
  /// unique constraint, each with a non-null value. Anything else throws
  /// [InvalidWhereUniqueException]: an incomplete key could match several
  /// rows, and an empty one would match all of them.
  SqlExpr uniquePredicate(
    ModelMeta model,
    UniqueWhere where,
    String operation, {
    String? qualifier = rootAlias,
  }) {
    final given = where.values.keys.toSet();
    final keys = model.uniqueKeys;

    InvalidWhereUniqueException refuse(String problem) {
      final choices = keys.isEmpty
          ? '${model.name} has no unique key.'
          : 'Unique keys of ${model.name}: '
              '${keys.map((k) => '(${k.join(', ')})').join(', ')}.';
      return InvalidWhereUniqueException(
        '${model.name}.$operation needs exactly one complete unique key in '
        '`where`, but $problem. $choices',
        model: model.name,
        operation: operation,
      );
    }

    if (given.isEmpty) throw refuse('none was given');

    List<String>? match;
    for (final key in keys) {
      if (key.length == given.length && given.containsAll(key)) {
        match = key;
        break;
      }
    }
    if (match == null) {
      throw refuse('the fields given (${given.join(', ')}) are not one');
    }
    for (final field in match) {
      if (where.values[field] == null) {
        throw refuse('"$field" is null');
      }
    }

    return And([
      for (final field in match)
        Comparison(
          ColumnRef(model.column(field)!.column, qualifier: qualifier),
          ComparisonOp.eq,
          Param(where.values[field], typeOf(model.column(field)!)),
        ),
    ]);
  }

  // ---------------------------------------------------------------------
  // Filters
  // ---------------------------------------------------------------------

  /// Compile [where] for rows of [model] known as [alias].
  SqlExpr predicate(Where where, ModelMeta model, String alias) =>
      _where(where, model, alias, _Aliases());

  SqlExpr _where(Where where, ModelMeta model, String alias, _Aliases aliases) {
    switch (where) {
      case AndWhere(:final operands):
        return And(
            [for (final o in operands) _where(o, model, alias, aliases)]);
      case OrWhere(:final operands):
        return Or([for (final o in operands) _where(o, model, alias, aliases)]);
      case NotWhere(:final operand):
        return Not(_where(operand, model, alias, aliases));
      case FieldWhere(:final field, :final condition):
        return _fieldCondition(model, alias, field, condition);
      case RelationWhere():
        return _relationCondition(model, alias, where, aliases);
    }
  }

  SqlExpr _fieldCondition(
    ModelMeta model,
    String alias,
    String field,
    FieldCondition condition,
  ) {
    final column = _column(model, field, 'a filter');
    final type = typeOf(column);
    final ref = ColumnRef(column.column, qualifier: alias);

    Param param(Object? value) => Param(value, type);
    Param element(Object? value) {
      if (value == null) {
        throw InvalidQueryException(
          'The list given for "$field" on ${model.name} contains null. Use '
          'an equals-null condition for NULL instead.',
          model: model.name,
          field: field,
        );
      }
      return Param(value, type);
    }

    switch (condition) {
      case Equals(:final value):
        return value == null
            ? IsNull(ref)
            : Comparison(ref, ComparisonOp.eq, param(value));
      case NotEquals(:final value):
        return value == null
            ? IsNull(ref, negated: true)
            : Comparison(ref, ComparisonOp.ne, param(value));
      case InValues(:final values):
        return InList(ref, [for (final v in values) element(v)]);
      case NotInValues(:final values):
        return InList(ref, [for (final v in values) element(v)], negated: true);
      case Compare(:final op, :final value):
        return Comparison(ref, op, param(value));
      case StringMatch(:final mode, :final text, :final caseInsensitive):
        if (column.kind != ScalarKind.string || column.isList) {
          throw InvalidQueryException(
            'Text matching (contains, startsWith, endsWith, insensitive '
            'mode) needs a String field; "$field" on ${model.name} is '
            '${column.kind.name}${column.isList ? '[]' : ''}.',
            model: model.name,
            field: field,
          );
        }
        return Like(ref, text, mode, caseInsensitive: caseInsensitive);
    }
  }

  SqlExpr _relationCondition(
    ModelMeta model,
    String alias,
    RelationWhere where,
    _Aliases aliases,
  ) {
    final relation = model.relation(where.relation);
    if (relation == null) {
      throw InvalidQueryException(
        model.column(where.relation) != null
            ? '"${where.relation}" on ${model.name} is not a relation field; '
                'relation filters (some, every, none, is, isNot) do not '
                'apply to it.'
            : '${model.name} has no relation field "${where.relation}".',
        model: model.name,
        field: where.relation,
      );
    }

    final toMany = switch (where.quantifier) {
      RelationQuantifier.some ||
      RelationQuantifier.every ||
      RelationQuantifier.none =>
        true,
      RelationQuantifier.isMatch || RelationQuantifier.isNotMatch => false,
    };
    if (toMany != relation.isList) {
      throw InvalidQueryException(
        relation.isList
            ? '"${relation.name}" on ${model.name} holds many records: '
                'filter it with some, every or none, not is / isNot.'
            : '"${relation.name}" on ${model.name} holds one record: filter '
                'it with is or isNot, not some / every / none.',
        model: model.name,
        field: relation.name,
      );
    }

    final target = this.model(relation.target);
    final targetAlias = aliases.next('t');
    final nested = where.where == null
        ? null
        : _where(where.where!, target, targetAlias, aliases);

    Exists exists(SqlExpr? extra, {bool negated = false}) => Exists(
          _relatedRows(
              model, alias, relation, target, targetAlias, aliases, extra),
          negated: negated,
        );

    return switch (where.quantifier) {
      RelationQuantifier.some => exists(nested),
      RelationQuantifier.none => exists(nested, negated: true),
      RelationQuantifier.every =>
        exists(nested == null ? SqlExpr.none : Not(nested), negated: true),
      RelationQuantifier.isMatch =>
        nested == null ? exists(null, negated: true) : exists(nested),
      RelationQuantifier.isNotMatch =>
        nested == null ? exists(null) : exists(nested, negated: true),
    };
  }

  /// `SELECT 1 FROM <target> WHERE <linked to the row at alias> AND extra`.
  Select _relatedRows(
    ModelMeta model,
    String alias,
    RelationMeta relation,
    ModelMeta target,
    String targetAlias,
    _Aliases aliases,
    SqlExpr? extra,
  ) {
    const one = [SelectItem(One())];

    if (relation.link == RelationLink.manyToMany) {
      final joinAlias = aliases.next('j');
      final localKey = model.column(relation.localFields.single)!;
      final targetKey = target.column(relation.targetFields.single)!;
      return Select(
        columns: one,
        from: TableRef(relation.joinTable!,
            schema: model.schema, alias: joinAlias),
        joins: [
          Join(
            JoinType.inner,
            _table(target, alias: targetAlias),
            Comparison(
              ColumnRef(targetKey.column, qualifier: targetAlias),
              ComparisonOp.eq,
              ColumnRef(relation.targetJoinColumn!, qualifier: joinAlias),
            ),
          ),
        ],
        where: And([
          Comparison(
            ColumnRef(relation.localJoinColumn!, qualifier: joinAlias),
            ComparisonOp.eq,
            ColumnRef(localKey.column, qualifier: alias),
          ),
          if (extra != null) extra,
        ]),
      );
    }

    return Select(
      columns: one,
      from: _table(target, alias: targetAlias),
      where: And([
        for (var i = 0; i < relation.localFields.length; i++)
          Comparison(
            ColumnRef(
              target.column(relation.targetFields[i])!.column,
              qualifier: targetAlias,
            ),
            ComparisonOp.eq,
            ColumnRef(
              model.column(relation.localFields[i])!.column,
              qualifier: alias,
            ),
          ),
        if (extra != null) extra,
      ]),
    );
  }

  List<OrderTerm> _orderBy(
          ModelMeta model, List<OrderBy> orderBy, String alias) =>
      [
        for (final term in orderBy)
          OrderTerm(
            ColumnRef(
              _column(model, term.field, 'a sort key').column,
              qualifier: alias,
            ),
            term.direction,
            nulls: term.nulls,
          ),
      ];

  int? _nonNegative(int? value, String what, ModelMeta model) {
    if (value == null || value >= 0) return value;
    throw InvalidQueryException(
      '$what must not be negative, but is $value.',
      model: model.name,
    );
  }

  // ---------------------------------------------------------------------
  // Reads
  // ---------------------------------------------------------------------

  Plan<Select> findUnique(FindUniqueQuery query) {
    final model = this.model(query.model);
    return Plan(
      Select(
        columns: readColumns(model, qualifier: rootAlias),
        from: _table(model, alias: rootAlias),
        where: uniquePredicate(model, query.where, 'findUnique'),
      ),
      model.columns,
    );
  }

  Plan<Select> findMany(
    ModelMeta model, {
    Where? where,
    List<OrderBy> orderBy = const [],
    int? take,
    int? skip,
  }) =>
      Plan(
        Select(
          columns: readColumns(model, qualifier: rootAlias),
          from: _table(model, alias: rootAlias),
          where: where == null ? null : predicate(where, model, rootAlias),
          orderBy: _orderBy(model, orderBy, rootAlias),
          limit: _nonNegative(take, 'take', model),
          offset: _nonNegative(skip, 'skip', model),
        ),
        model.columns,
      );

  Plan<Select> count(CountQuery query) {
    final model = this.model(query.model);
    final where = query.where;
    return Plan(
      Select(
        columns: const [SelectItem(CountAll())],
        from: _table(model, alias: rootAlias),
        where: where == null ? null : predicate(where, model, rootAlias),
      ),
      const [],
    );
  }

  // ---------------------------------------------------------------------
  // Writes
  // ---------------------------------------------------------------------

  /// Check that every key of [data] is a column-backed field of [model].
  void _checkData(
      ModelMeta model, Map<String, Object?> data, String operation) {
    for (final field in data.keys) {
      if (model.column(field) != null) continue;
      if (model.relation(field) != null) {
        throw InvalidQueryException(
          '"$field" on ${model.name} is a relation field. Nested writes are '
          'not supported: set the foreign-key field(s) instead.',
          model: model.name,
          field: field,
        );
      }
      throw InvalidQueryException(
        '${model.name} has no field "$field" (in the data of $operation).',
        model: model.name,
        field: field,
      );
    }
  }

  /// The values of a new row: [data] plus what the client generates itself.
  Map<ColumnMeta, Object?> _createValues(
    ModelMeta model,
    Map<String, Object?> data,
    String operation,
  ) {
    _checkData(model, data, operation);
    final now = _clock();
    final values = <ColumnMeta, Object?>{};

    for (final column in model.columns) {
      if (data.containsKey(column.name)) {
        final value = data[column.name];
        if (value == null && !column.isNullable) {
          throw RequiredFieldException(
            '${model.name}.${column.name} is required and cannot be null.',
            field: column.name,
            model: model.name,
          );
        }
        values[column] = value;
        continue;
      }
      switch (column.generated) {
        case GeneratedValue.cuid:
          values[column] = _cuid();
          continue;
        case GeneratedValue.uuidV4:
          values[column] = _uuid();
          continue;
        case GeneratedValue.unsupported:
          throw RequiredFieldException(
            '${model.name}.${column.name} has a client-side default this '
            'runtime cannot generate yet (uuid(7), cuid(2), nanoid() or '
            'ulid()). Pass a value for it.',
            field: column.name,
            model: model.name,
          );
        case null:
          break;
      }
      if (column.isUpdatedAt) {
        values[column] = now;
        continue;
      }
      if (!column.isOptionalOnCreate) {
        throw RequiredFieldException(
          '${model.name}.${column.name} is required: it has no default, so '
          '$operation needs a value for it.',
          field: column.name,
          model: model.name,
        );
      }
      // Nullable, a list, or filled by the database: leave the column out.
    }
    return values;
  }

  Plan<Insert> create(CreateQuery query) {
    final model = this.model(query.model);
    final values = _createValues(model, query.data, 'create');
    return Plan(
      Insert(
        table: _table(model),
        columns: [for (final column in values.keys) column.column],
        rows: [
          [
            for (final entry in values.entries)
              Param(entry.value, typeOf(entry.key)),
          ],
        ],
        returning: readColumns(model),
      ),
      model.columns,
    );
  }

  /// Assignments for an update: [data], plus every `@updatedAt` column the
  /// caller did not set, all stamped with one reading of the clock.
  List<Assignment> _assignments(
    ModelMeta model,
    Map<String, Object?> data,
    String operation,
  ) {
    _checkData(model, data, operation);
    final assignments = <Assignment>[];
    for (final column in model.columns) {
      if (!data.containsKey(column.name)) continue;
      final value = data[column.name];
      if (value == null && !column.isNullable) {
        throw RequiredFieldException(
          '${model.name}.${column.name} is required and cannot be set to '
          'null.',
          field: column.name,
          model: model.name,
        );
      }
      assignments.add(Assignment(column.column, Param(value, typeOf(column))));
    }
    if (assignments.isEmpty) return assignments;

    final now = _clock();
    for (final column in model.columns) {
      if (column.isUpdatedAt && !data.containsKey(column.name)) {
        assignments.add(Assignment(column.column, Param(now, typeOf(column))));
      }
    }
    return assignments;
  }

  /// The plan for a unique update, or null when [UpdateQuery.data] changes
  /// nothing (the caller then only has to read the row).
  Plan<Update>? update(UpdateQuery query) {
    final model = this.model(query.model);
    // Validate the key first: a bad key is refused even if there is no data.
    final where = uniquePredicate(model, query.where, 'update');
    final assignments = _assignments(model, query.data, 'update');
    if (assignments.isEmpty) return null;
    return Plan(
      Update(
        table: _table(model, alias: rootAlias),
        set: assignments,
        where: where,
        returning: readColumns(model, qualifier: rootAlias),
      ),
      model.columns,
    );
  }

  /// The plan for a bulk update, or null when the data changes nothing.
  Plan<Update>? updateMany(UpdateManyQuery query) {
    final model = this.model(query.model);
    final where = query.where;
    final predicate =
        where == null ? SqlExpr.all : this.predicate(where, model, rootAlias);
    final assignments = _assignments(model, query.data, 'updateMany');
    if (assignments.isEmpty) return null;
    return Plan(
      Update(
        table: _table(model, alias: rootAlias),
        set: assignments,
        where: predicate,
      ),
      const [],
    );
  }

  Plan<Delete> delete(DeleteQuery query) {
    final model = this.model(query.model);
    return Plan(
      Delete(
        table: _table(model, alias: rootAlias),
        where: uniquePredicate(model, query.where, 'delete'),
        returning: readColumns(model, qualifier: rootAlias),
      ),
      model.columns,
    );
  }

  Plan<Delete> deleteMany(DeleteManyQuery query) {
    final model = this.model(query.model);
    final where = query.where;
    return Plan(
      Delete(
        table: _table(model, alias: rootAlias),
        where: where == null ? SqlExpr.all : predicate(where, model, rootAlias),
      ),
      const [],
    );
  }

  /// `INSERT ... ON CONFLICT (<the key in where>) DO UPDATE ...`.
  ///
  /// The row to insert is [UpsertQuery.create] with the key values of
  /// [UpsertQuery.where] filled in, so the row that is looked for is the row
  /// that is created. If `create` names a key field with a different value
  /// the two disagree about which row is meant, and the query is refused.
  Plan<Insert> upsert(UpsertQuery query) {
    final model = this.model(query.model);
    // Validates the key (and gives the same message as other operations).
    uniquePredicate(model, query.where, 'upsert');
    final key = query.where.values;

    final createData = {...query.create};
    for (final entry in key.entries) {
      if (createData.containsKey(entry.key) &&
          createData[entry.key] != entry.value) {
        throw InvalidQueryException(
          '${model.name}.upsert: `where` says ${entry.key} = ${entry.value} '
          'but `create` says ${entry.key} = ${createData[entry.key]}. They '
          'must name the same row.',
          model: model.name,
          field: entry.key,
        );
      }
      createData[entry.key] = entry.value;
    }

    final values = _createValues(model, createData, 'upsert');
    var assignments = _assignments(model, query.update, 'upsert');
    if (assignments.isEmpty) {
      // Nothing to change on conflict. Postgres only returns the existing
      // row from DO UPDATE, so assign a key column to itself.
      final column = model.column(key.keys.first)!.column;
      assignments = [
        Assignment(column, ColumnRef(column, qualifier: 'excluded')),
      ];
    }

    return Plan(
      Insert(
        table: _table(model),
        columns: [for (final column in values.keys) column.column],
        rows: [
          [
            for (final entry in values.entries)
              Param(entry.value, typeOf(entry.key)),
          ],
        ],
        onConflict: OnConflict(
          target: [for (final field in key.keys) model.column(field)!.column],
          action: DoUpdate(assignments),
        ),
        returning: readColumns(model),
      ),
      model.columns,
    );
  }

  // ---------------------------------------------------------------------
  // Relation loading
  // ---------------------------------------------------------------------

  /// The query that loads, for many parents at once, the records reached
  /// through [relation]. [parentKeys] holds one list of values per parent,
  /// in the order of [RelationMeta.localFields].
  ///
  /// The result rows start with the values that tell which parent a record
  /// belongs to ([RelationLoadPlan.keyColumns]), followed by the target's
  /// columns.
  RelationLoadPlan loadRelation(
    ModelMeta model,
    RelationMeta relation,
    List<List<Object?>> parentKeys, {
    Where? where,
    List<OrderBy> orderBy = const [],
  }) {
    final target = this.model(relation.target);
    const alias = rootAlias;
    final extra = where == null ? null : predicate(where, target, alias);
    final order = _orderBy(target, orderBy, alias);

    if (relation.link == RelationLink.manyToMany) {
      const joinAlias = 'j0';
      final localKey = model.column(relation.localFields.single)!;
      final targetKey = target.column(relation.targetFields.single)!;
      final joinColumn =
          ColumnRef(relation.localJoinColumn!, qualifier: joinAlias);
      final keyType = typeOf(localKey);
      return RelationLoadPlan(
        Select(
          columns: [
            SelectItem(dialect.readExpression(joinColumn, keyType)),
            ...readColumns(target, qualifier: alias),
          ],
          from: TableRef(relation.joinTable!,
              schema: model.schema, alias: joinAlias),
          joins: [
            Join(
              JoinType.inner,
              _table(target, alias: alias),
              Comparison(
                ColumnRef(targetKey.column, qualifier: alias),
                ComparisonOp.eq,
                ColumnRef(relation.targetJoinColumn!, qualifier: joinAlias),
              ),
            ),
          ],
          where: And([
            InList(joinColumn, [
              for (final key in parentKeys) Param(key.single, keyType),
            ]),
            if (extra != null) extra,
          ]),
          orderBy: order,
        ),
        keyColumns: [localKey],
        keyOffsets: null,
        target: target,
      );
    }

    final targetColumns = [
      for (final field in relation.targetFields) target.column(field)!,
    ];
    final SqlExpr keyFilter;
    if (targetColumns.length == 1) {
      final column = targetColumns.single;
      keyFilter = InList(
        ColumnRef(column.column, qualifier: alias),
        [for (final key in parentKeys) Param(key.single, typeOf(column))],
      );
    } else {
      keyFilter = InList(
        Tuple([
          for (final column in targetColumns)
            ColumnRef(column.column, qualifier: alias),
        ]),
        [
          for (final key in parentKeys)
            Tuple([
              for (var i = 0; i < targetColumns.length; i++)
                Param(key[i], typeOf(targetColumns[i])),
            ]),
        ],
      );
    }

    return RelationLoadPlan(
      Select(
        columns: readColumns(target, qualifier: alias),
        from: _table(target, alias: alias),
        where: And([keyFilter, if (extra != null) extra]),
        orderBy: order,
      ),
      keyColumns: targetColumns,
      keyOffsets: [
        for (final column in targetColumns) target.columns.indexOf(column),
      ],
      target: target,
    );
  }
}

/// The statement that loads one relation for a batch of parents.
final class RelationLoadPlan {
  const RelationLoadPlan(
    this.statement, {
    required this.keyColumns,
    required this.keyOffsets,
    required this.target,
  });

  final Select statement;

  /// The columns whose values identify the parent of each result row.
  final List<ColumnMeta> keyColumns;

  /// Where the key values are in a result row: indexes into the target's
  /// columns, or null when the key is one extra column at the front of the
  /// row (implicit many-to-many).
  final List<int>? keyOffsets;

  /// The related model.
  final ModelMeta target;
}

/// Hands out table aliases that are unique within one statement.
final class _Aliases {
  int _next = 1;

  String next(String prefix) => '$prefix${_next++}';
}
