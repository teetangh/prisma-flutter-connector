/// Turning a SQL tree into text and bound parameters.
library;

import 'package:pfc_runtime/src/codec/codec.dart';
import 'package:pfc_runtime/src/sql/ast.dart';

/// The base type a parameter is sent to the driver as.
enum WireBase {
  text,
  uuid,
  boolean,
  int2,
  int4,
  int8,
  float8,
  numeric,
  timestamp,
  timestamptz,
  date,
  json,
  jsonb,
  bytea,
}

/// The type a parameter is sent to the driver as.
final class WireType {
  const WireType(this.base, {this.isArray = false});

  final WireBase base;
  final bool isArray;

  @override
  bool operator ==(Object other) =>
      other is WireType && other.base == base && other.isArray == isArray;

  @override
  int get hashCode => Object.hash(base, isArray);

  @override
  String toString() => isArray ? '${base.name}[]' : base.name;
}

/// One bound parameter: the encoded value and the type to send it as.
final class BoundParameter {
  const BoundParameter(this.value, this.type);

  /// The value, already encoded by the [ValueCodec].
  final Object? value;

  final WireType type;

  @override
  String toString() => '$value::$type';
}

/// A statement ready for a driver.
final class RenderedSql {
  RenderedSql(this.sql, List<BoundParameter> parameters)
      : parameters = List.unmodifiable(parameters);

  /// SQL text with numbered placeholders.
  final String sql;

  /// Parameters in placeholder order.
  final List<BoundParameter> parameters;

  /// Parameter values in placeholder order.
  List<Object?> get values => [for (final p in parameters) p.value];

  @override
  String toString() => '$sql  -- $parameters';
}

/// Renders SQL trees for one database.
///
/// This is the only place SQL text is assembled.
abstract interface class SqlDialect {
  /// Name of the database family (`postgresql`).
  String get name;

  /// Render [statement], encoding parameter values with [codec].
  RenderedSql render(
    SqlStatement statement, {
    ValueCodec codec = const ValueCodec(),
  });

  /// The expression that reads a column of [type] in a form the driver can
  /// decode (for example an enum column read as text).
  SqlExpr readExpression(ColumnRef column, SqlType type);
}
