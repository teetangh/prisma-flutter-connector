/// Queries as typed values.
///
/// A query names a model and fields of the schema; it holds no SQL. The
/// planner checks it against the schema metadata and turns it into a SQL
/// tree.
library;

import 'package:pfc_runtime/src/sql/ast.dart'
    show ComparisonOp, LikeMode, NullsPosition, SortDirection;

export 'package:pfc_runtime/src/sql/ast.dart'
    show ComparisonOp, LikeMode, NullsPosition, SortDirection;

/// A row filter.
sealed class Where {
  const Where();
}

/// A condition on one column-backed field.
final class FieldWhere extends Where {
  const FieldWhere(this.field, this.condition);

  final String field;
  final FieldCondition condition;
}

/// All of [operands] hold. Empty is true.
final class AndWhere extends Where {
  const AndWhere(this.operands);

  final List<Where> operands;
}

/// At least one of [operands] holds. Empty is false.
final class OrWhere extends Where {
  const OrWhere(this.operands);

  final List<Where> operands;
}

/// [operand] does not hold.
final class NotWhere extends Where {
  const NotWhere(this.operand);

  final Where operand;
}

/// How many related records must match a [RelationWhere].
enum RelationQuantifier {
  /// To-many: at least one related record matches.
  some,

  /// To-many: no related record fails to match.
  every,

  /// To-many: no related record matches.
  none,

  /// To-one: the related record matches; with no filter, there is none.
  isMatch,

  /// To-one: the related record does not match (or there is none); with no
  /// filter, there is one.
  isNotMatch,
}

/// A condition on the records reached through a relation field.
final class RelationWhere extends Where {
  const RelationWhere(this.relation, this.quantifier, [this.where]);

  /// Name of the relation field.
  final String relation;

  final RelationQuantifier quantifier;

  /// Filter on the related model; null means "any record", except for
  /// [RelationQuantifier.isMatch] / [RelationQuantifier.isNotMatch], where
  /// null stands for "no related record".
  final Where? where;
}

/// What a [FieldWhere] requires of its field.
sealed class FieldCondition {
  const FieldCondition();
}

/// Equal to [value]; `IS NULL` when [value] is null.
final class Equals extends FieldCondition {
  const Equals(this.value);

  final Object? value;
}

/// Not equal to [value]; `IS NOT NULL` when [value] is null.
final class NotEquals extends FieldCondition {
  const NotEquals(this.value);

  final Object? value;
}

/// One of [values]. An empty list matches nothing.
final class InValues extends FieldCondition {
  const InValues(this.values);

  final List<Object?> values;
}

/// None of [values]. An empty list matches everything.
final class NotInValues extends FieldCondition {
  const NotInValues(this.values);

  final List<Object?> values;
}

/// `<`, `<=`, `>`, `>=` against [value].
final class Compare extends FieldCondition {
  const Compare(this.op, this.value);

  final ComparisonOp op;
  final Object value;
}

/// A string field contains, starts with, ends with or (with
/// [LikeMode.exact]) equals [text]. The text is matched literally: `%` and
/// `_` in it are not wildcards.
final class StringMatch extends FieldCondition {
  const StringMatch(this.mode, this.text, {this.caseInsensitive = false});

  final LikeMode mode;
  final String text;
  final bool caseInsensitive;
}

/// One ordering term.
final class OrderBy {
  const OrderBy(this.field, [this.direction = SortDirection.asc, this.nulls]);

  final String field;
  final SortDirection direction;
  final NullsPosition? nulls;
}

/// Which relations to load with the result, by relation field name.
final class Include {
  const Include(this.relations);

  final Map<String, IncludeRelation> relations;

  bool get isEmpty => relations.isEmpty;
}

/// How one relation is loaded.
final class IncludeRelation {
  const IncludeRelation({this.where, this.orderBy = const [], this.include});

  /// Filter on the related records.
  final Where? where;

  /// Order of the related records (within each parent).
  final List<OrderBy> orderBy;

  /// Relations of the related model to load as well.
  final Include? include;
}

/// A unique key and its values: the fields of the primary key or of one
/// unique constraint. Checked for completeness when the query is planned.
final class UniqueWhere {
  const UniqueWhere(this.values);

  final Map<String, Object?> values;
}

sealed class Query {
  const Query(this.model);

  /// Name of the model in the schema.
  final String model;
}

final class FindUniqueQuery extends Query {
  const FindUniqueQuery(super.model, {required this.where, this.include});

  final UniqueWhere where;
  final Include? include;
}

final class FindFirstQuery extends Query {
  const FindFirstQuery(
    super.model, {
    this.where,
    this.orderBy = const [],
    this.skip,
    this.include,
  });

  final Where? where;
  final List<OrderBy> orderBy;
  final int? skip;
  final Include? include;
}

final class FindManyQuery extends Query {
  const FindManyQuery(
    super.model, {
    this.where,
    this.orderBy = const [],
    this.take,
    this.skip,
    this.include,
  });

  final Where? where;
  final List<OrderBy> orderBy;
  final int? take;
  final int? skip;
  final Include? include;
}

final class CountQuery extends Query {
  const CountQuery(super.model, {this.where});

  final Where? where;
}

final class CreateQuery extends Query {
  const CreateQuery(super.model, {required this.data, this.include});

  /// Values by field name. A field that is absent takes its default; a field
  /// present with `null` is stored as NULL.
  final Map<String, Object?> data;

  final Include? include;
}

final class UpdateQuery extends Query {
  const UpdateQuery(
    super.model, {
    required this.where,
    required this.data,
    this.include,
  });

  final UniqueWhere where;

  /// New values by field name. Absent fields are left alone; a field present
  /// with `null` is set to NULL.
  final Map<String, Object?> data;

  final Include? include;
}

final class UpdateManyQuery extends Query {
  const UpdateManyQuery(super.model, {this.where, required this.data});

  /// Which rows; null updates every row.
  final Where? where;

  final Map<String, Object?> data;
}

final class DeleteQuery extends Query {
  const DeleteQuery(super.model, {required this.where});

  final UniqueWhere where;
}

final class DeleteManyQuery extends Query {
  const DeleteManyQuery(super.model, {this.where});

  /// Which rows; null deletes every row.
  final Where? where;
}

final class UpsertQuery extends Query {
  const UpsertQuery(
    super.model, {
    required this.where,
    required this.create,
    required this.update,
    this.include,
  });

  final UniqueWhere where;
  final Map<String, Object?> create;
  final Map<String, Object?> update;
  final Include? include;
}
