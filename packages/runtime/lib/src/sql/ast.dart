/// SQL as a tree.
///
/// Queries are planned into these nodes and only a [SqlDialect] turns them
/// into text. The shape of the tree carries the safety rules:
///
/// - [Update] and [Delete] take a non-nullable predicate. A statement that
///   is meant to touch every row says so with [SqlExpr.all];
/// - values appear only as [Param] nodes, which the dialect binds;
/// - keywords (sort direction, nulls position, join type, comparison
///   operators) are enums, never strings;
/// - column lists are explicit; there is no `*`.
library;

import 'package:pfc_runtime/src/metadata/metadata.dart';

/// The SQL type of a value or column, derived from a [ColumnMeta].
final class SqlType {
  const SqlType(this.kind,
      {this.nativeType, this.isList = false, this.enumMeta});

  /// The type of [column]. [enumMeta] must be given for enum columns.
  factory SqlType.ofColumn(ColumnMeta column, {EnumMeta? enumMeta}) => SqlType(
        column.kind,
        nativeType: column.nativeType,
        isList: column.isList,
        enumMeta: enumMeta,
      );

  final ScalarKind kind;
  final String? nativeType;
  final bool isList;

  /// The enum, when [kind] is [ScalarKind.enumeration].
  final EnumMeta? enumMeta;

  /// The element type of a list type (or this type itself).
  SqlType get element =>
      isList ? SqlType(kind, nativeType: nativeType, enumMeta: enumMeta) : this;

  static const SqlType text = SqlType(ScalarKind.string);
  static const SqlType bigint = SqlType(ScalarKind.bigInt);
}

enum SortDirection { asc, desc }

enum NullsPosition { first, last }

enum JoinType { inner, left }

enum ComparisonOp { eq, ne, lt, lte, gt, gte }

/// A table, optionally in a database schema, with the alias it is known by
/// in the statement.
final class TableRef {
  const TableRef(this.name, {this.schema, this.alias});

  final String name;
  final String? schema;
  final String? alias;

  /// The name columns are qualified with.
  String get qualifier => alias ?? name;
}

/// An expression.
sealed class SqlExpr {
  const SqlExpr();

  /// The predicate that is true for every row. Passing it to [Update] or
  /// [Delete] is how a statement states that it is deliberately unfiltered.
  static const SqlExpr all = BoolLiteral(true);

  /// The predicate that is false for every row.
  static const SqlExpr none = BoolLiteral(false);
}

/// `"qualifier"."column"`
final class ColumnRef extends SqlExpr {
  const ColumnRef(this.column, {this.qualifier});

  final String column;

  /// Table name or alias; null for an unqualified column.
  final String? qualifier;
}

/// A bound parameter. [value] is the Dart value as the caller gave it; the
/// dialect encodes it for [type].
final class Param extends SqlExpr {
  const Param(this.value, this.type);

  final Object? value;
  final SqlType type;
}

/// `TRUE` / `FALSE`
final class BoolLiteral extends SqlExpr {
  // ignore: avoid_positional_boolean_parameters
  const BoolLiteral(this.value);

  final bool value;
}

/// The constant `1`, for `SELECT 1` inside `EXISTS`.
final class One extends SqlExpr {
  const One();
}

/// `left <op> right`
final class Comparison extends SqlExpr {
  const Comparison(this.left, this.op, this.right);

  final SqlExpr left;
  final ComparisonOp op;
  final SqlExpr right;
}

/// `operand IS NULL` / `operand IS NOT NULL`
final class IsNull extends SqlExpr {
  const IsNull(this.operand, {this.negated = false});

  final SqlExpr operand;
  final bool negated;
}

/// `(a AND b AND ...)`. An empty list is true.
final class And extends SqlExpr {
  const And(this.operands);

  final List<SqlExpr> operands;
}

/// `(a OR b OR ...)`. An empty list is false.
final class Or extends SqlExpr {
  const Or(this.operands);

  final List<SqlExpr> operands;
}

/// `NOT (operand)`
final class Not extends SqlExpr {
  const Not(this.operand);

  final SqlExpr operand;
}

/// `operand IN (a, b, ...)`. An empty list is false (true when [negated]).
final class InList extends SqlExpr {
  const InList(this.operand, this.values, {this.negated = false});

  final SqlExpr operand;
  final List<SqlExpr> values;
  final bool negated;
}

/// `(a, b)`: a row value, for multi-column `IN`.
final class Tuple extends SqlExpr {
  const Tuple(this.elements);

  final List<SqlExpr> elements;
}

/// How [Like] matches.
enum LikeMode { contains, startsWith, endsWith, exact }

/// `operand LIKE pattern`, where the pattern is built from [text] with its
/// wildcard characters escaped, so the text only ever matches literally.
final class Like extends SqlExpr {
  const Like(
    this.operand,
    this.text,
    this.mode, {
    this.caseInsensitive = false,
  });

  final SqlExpr operand;

  /// The text to look for, as the caller gave it.
  final String text;

  final LikeMode mode;
  final bool caseInsensitive;
}

/// `EXISTS (query)` / `NOT EXISTS (query)`
final class Exists extends SqlExpr {
  const Exists(this.query, {this.negated = false});

  final Select query;
  final bool negated;
}

/// `COUNT(*)`
final class CountAll extends SqlExpr {
  const CountAll();
}

/// `CAST(operand AS <type>)`
final class Cast extends SqlExpr {
  const Cast(this.operand, this.type, {this.asText = false});

  final SqlExpr operand;
  final SqlType type;

  /// Cast to `text` (or `text[]` for a list type) instead of to [type].
  /// Used to read enum columns, which the driver cannot decode natively.
  final bool asText;
}

/// One output column of a [Select].
final class SelectItem {
  const SelectItem(this.expression, {this.alias});

  final SqlExpr expression;
  final String? alias;
}

/// `<type> JOIN table ON condition`
final class Join {
  const Join(this.type, this.table, this.on);

  final JoinType type;
  final TableRef table;
  final SqlExpr on;
}

/// One `ORDER BY` term.
final class OrderTerm {
  const OrderTerm(this.expression, this.direction, {this.nulls});

  final SqlExpr expression;
  final SortDirection direction;
  final NullsPosition? nulls;
}

/// `column = value` in `UPDATE ... SET` and `ON CONFLICT ... DO UPDATE SET`.
final class Assignment {
  const Assignment(this.column, this.value);

  final String column;
  final SqlExpr value;
}

/// A statement.
sealed class SqlStatement {
  const SqlStatement();
}

final class Select extends SqlStatement {
  const Select({
    required this.columns,
    required this.from,
    this.joins = const [],
    this.where,
    this.orderBy = const [],
    this.limit,
    this.offset,
  });

  /// Output columns; never empty.
  final List<SelectItem> columns;

  final TableRef from;
  final List<Join> joins;

  /// Row filter; null selects every row.
  final SqlExpr? where;

  final List<OrderTerm> orderBy;
  final int? limit;
  final int? offset;
}

/// What an insert does when a row conflicts with [OnConflict.target].
sealed class ConflictAction {
  const ConflictAction();
}

final class DoNothing extends ConflictAction {
  const DoNothing();
}

final class DoUpdate extends ConflictAction {
  const DoUpdate(this.assignments);

  /// Never empty.
  final List<Assignment> assignments;
}

/// `ON CONFLICT (target) <action>`
final class OnConflict {
  const OnConflict({required this.target, required this.action});

  /// Columns of the unique key the conflict is on.
  final List<String> target;

  final ConflictAction action;
}

final class Insert extends SqlStatement {
  const Insert({
    required this.table,
    required this.columns,
    required this.rows,
    this.onConflict,
    this.returning = const [],
  });

  final TableRef table;

  /// Column names. Empty inserts a row of defaults.
  final List<String> columns;

  /// One list of values per row, each as long as [columns].
  final List<List<SqlExpr>> rows;

  final OnConflict? onConflict;

  /// Columns to return; empty returns nothing.
  final List<SelectItem> returning;
}

final class Update extends SqlStatement {
  const Update({
    required this.table,
    required this.set,
    required this.where,
    this.returning = const [],
  });

  final TableRef table;

  /// Never empty.
  final List<Assignment> set;

  /// Which rows to update. Not nullable: use [SqlExpr.all] to update every
  /// row on purpose.
  final SqlExpr where;

  final List<SelectItem> returning;
}

final class Delete extends SqlStatement {
  const Delete({
    required this.table,
    required this.where,
    this.returning = const [],
  });

  final TableRef table;

  /// Which rows to delete. Not nullable: use [SqlExpr.all] to delete every
  /// row on purpose.
  final SqlExpr where;

  final List<SelectItem> returning;
}
