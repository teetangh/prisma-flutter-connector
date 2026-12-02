/// What generated clients share: the scalar filter classes, the sort order,
/// and small helpers the generated code calls.
///
/// A generated client re-exports the public names here, so application code
/// imports only the generated barrel.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:decimal/decimal.dart';
import 'package:pfc_runtime/src/errors/exceptions.dart';
import 'package:pfc_runtime/src/query/query.dart';
import 'package:pfc_runtime/src/sql/ast.dart'
    show ComparisonOp, LikeMode, SortDirection;

/// Implemented by every generated enum.
abstract interface class SchemaEnum {
  /// The value's name in the schema; this is what queries and rows carry.
  String get schemaName;
}

/// Sort direction of one `orderBy` field.
enum SortOrder {
  asc,
  desc;

  /// The runtime's direction.
  SortDirection get direction => switch (this) {
        SortOrder.asc => SortDirection.asc,
        SortOrder.desc => SortDirection.desc,
      };
}

// -------------------------------------------------------------------------
// Scalar filters
// -------------------------------------------------------------------------

/// A filter on a scalar field: every condition that is set must hold.
abstract base class ScalarFilter {
  const ScalarFilter();

  /// The conditions for [field], or null when nothing is set.
  Where? toWhere(String field);
}

/// Equality, set membership and null checks; the base of the other filters.
///
/// `equals`, `not`, `in_` and `notIn` cannot express a comparison with null
/// because null means "not set"; use [isNull] for that.
abstract base class ValueFilter<T extends Object> extends ScalarFilter {
  const ValueFilter({
    this.equals,
    this.not,
    this.in_,
    this.notIn,
    this.isNull,
  });

  final T? equals;
  final T? not;
  // ignore: non_constant_identifier_names
  final List<T>? in_;
  final List<T>? notIn;

  /// True: the field is null. False: the field is not null.
  final bool? isNull;

  /// The value as the runtime takes it.
  Object encode(T value) => value;

  /// Conditions of subclasses, added to the ones of this class.
  List<Where> extra(String field) => const [];

  @override
  Where? toWhere(String field) => allOf([
        if (equals case final value?) FieldWhere(field, Equals(encode(value))),
        if (not case final value?) FieldWhere(field, NotEquals(encode(value))),
        if (in_ case final values?)
          FieldWhere(field, InValues([for (final v in values) encode(v)])),
        if (notIn case final values?)
          FieldWhere(field, NotInValues([for (final v in values) encode(v)])),
        ...extra(field),
        if (isNull == true) FieldWhere(field, const Equals(null)),
        if (isNull == false) FieldWhere(field, const NotEquals(null)),
      ]);
}

/// Adds `lt`, `lte`, `gt`, `gte`.
abstract base class ComparableFilter<T extends Object> extends ValueFilter<T> {
  const ComparableFilter({
    super.equals,
    super.not,
    super.in_,
    super.notIn,
    super.isNull,
    this.lt,
    this.lte,
    this.gt,
    this.gte,
  });

  final T? lt;
  final T? lte;
  final T? gt;
  final T? gte;

  @override
  List<Where> extra(String field) => [
        if (lt case final value?)
          FieldWhere(field, Compare(ComparisonOp.lt, encode(value))),
        if (lte case final value?)
          FieldWhere(field, Compare(ComparisonOp.lte, encode(value))),
        if (gt case final value?)
          FieldWhere(field, Compare(ComparisonOp.gt, encode(value))),
        if (gte case final value?)
          FieldWhere(field, Compare(ComparisonOp.gte, encode(value))),
      ];
}

/// Filter on a `String` field.
final class StringFilter extends ComparableFilter<String> {
  const StringFilter({
    super.equals,
    super.not,
    super.in_,
    super.notIn,
    super.isNull,
    super.lt,
    super.lte,
    super.gt,
    super.gte,
    this.contains,
    this.startsWith,
    this.endsWith,
    this.mode,
  });

  final String? contains;
  final String? startsWith;
  final String? endsWith;

  /// `'insensitive'` makes `equals`, `contains`, `startsWith` and `endsWith`
  /// ignore case; null or `'default'` leaves them case-sensitive.
  final String? mode;

  @override
  Where? toWhere(String field) {
    final insensitive = switch (mode) {
      null || 'default' => false,
      'insensitive' => true,
      final other => throw InvalidQueryException(
          'Unknown string filter mode "$other" on "$field": use '
          '"insensitive" or "default".',
          field: field,
        ),
    };
    Where match(LikeMode like, String text) => FieldWhere(
          field,
          StringMatch(like, text, caseInsensitive: insensitive),
        );
    return allOf([
      if (equals case final value?)
        insensitive
            ? match(LikeMode.exact, value)
            : FieldWhere(field, Equals(value)),
      if (not case final value?) FieldWhere(field, NotEquals(value)),
      if (in_ case final values?) FieldWhere(field, InValues(values)),
      if (notIn case final values?) FieldWhere(field, NotInValues(values)),
      ...extra(field),
      if (contains case final text?) match(LikeMode.contains, text),
      if (startsWith case final text?) match(LikeMode.startsWith, text),
      if (endsWith case final text?) match(LikeMode.endsWith, text),
      if (isNull == true) FieldWhere(field, const Equals(null)),
      if (isNull == false) FieldWhere(field, const NotEquals(null)),
    ]);
  }
}

/// Filter on an `Int` field.
final class IntFilter extends ComparableFilter<int> {
  const IntFilter({
    super.equals,
    super.not,
    super.in_,
    super.notIn,
    super.isNull,
    super.lt,
    super.lte,
    super.gt,
    super.gte,
  });
}

/// Filter on a `BigInt` field.
final class BigIntFilter extends ComparableFilter<BigInt> {
  const BigIntFilter({
    super.equals,
    super.not,
    super.in_,
    super.notIn,
    super.isNull,
    super.lt,
    super.lte,
    super.gt,
    super.gte,
  });
}

/// Filter on a `Float` field.
final class FloatFilter extends ComparableFilter<double> {
  const FloatFilter({
    super.equals,
    super.not,
    super.in_,
    super.notIn,
    super.isNull,
    super.lt,
    super.lte,
    super.gt,
    super.gte,
  });
}

/// Filter on a `Decimal` field.
final class DecimalFilter extends ComparableFilter<Decimal> {
  const DecimalFilter({
    super.equals,
    super.not,
    super.in_,
    super.notIn,
    super.isNull,
    super.lt,
    super.lte,
    super.gt,
    super.gte,
  });
}

/// Filter on a `DateTime` field.
final class DateTimeFilter extends ComparableFilter<DateTime> {
  const DateTimeFilter({
    super.equals,
    super.not,
    super.in_,
    super.notIn,
    super.isNull,
    super.lt,
    super.lte,
    super.gt,
    super.gte,
  });
}

/// Filter on a `Boolean` field.
final class BooleanFilter extends ValueFilter<bool> {
  const BooleanFilter({super.equals, super.not, super.isNull});
}

/// Filter on a `Bytes` field.
final class BytesFilter extends ValueFilter<Uint8List> {
  const BytesFilter({super.equals, super.not, super.isNull});
}

/// Filter on an enum field. Generated clients name it per enum:
/// `typedef UserRoleFilter = EnumFilter<UserRole>`.
final class EnumFilter<T extends SchemaEnum> extends ValueFilter<T> {
  const EnumFilter({
    super.equals,
    super.not,
    super.in_,
    super.notIn,
    super.isNull,
  });

  @override
  Object encode(T value) => value.schemaName;
}

// -------------------------------------------------------------------------
// Helpers for generated code
// -------------------------------------------------------------------------

/// All of [conditions] that are set: null when none is, the condition itself
/// when there is one, otherwise their conjunction.
Where? allOf(List<Where?> conditions) {
  final set = conditions.nonNulls.toList();
  return switch (set.length) {
    0 => null,
    1 => set.single,
    _ => AndWhere(set),
  };
}

/// A condition that holds for every record.
const Where everyRecord = AndWhere([]);

/// The enum value of [values] whose schema name is [raw].
T enumFromSchemaName<T extends SchemaEnum>(
  List<T> values,
  Object? raw, {
  required String enumName,
}) {
  for (final value in values) {
    if (value.schemaName == raw) return value;
  }
  throw InvalidFieldValueException(
    '"$raw" is not a value of enum $enumName.',
    value: raw,
    expectedType: enumName,
  );
}

/// Whether [a] and [b] are equal, comparing lists and maps by content.
bool deepEquals(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is List<Object?> && b is List<Object?>) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!deepEquals(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Map<Object?, Object?> && b is Map<Object?, Object?>) {
    if (a.length != b.length) return false;
    for (final key in a.keys) {
      if (!b.containsKey(key) || !deepEquals(a[key], b[key])) return false;
    }
    return true;
  }
  return a == b;
}

/// A hash consistent with [deepEquals].
int deepHash(Object? value) {
  if (value is List<Object?>) {
    return Object.hashAll([for (final item in value) deepHash(item)]);
  }
  if (value is Map<Object?, Object?>) {
    return Object.hashAllUnordered([
      for (final entry in value.entries)
        Object.hash(deepHash(entry.key), deepHash(entry.value)),
    ]);
  }
  return value.hashCode;
}

/// [value] in a form `jsonEncode` accepts: `DateTime` as ISO 8601 text,
/// `BigInt` and `Decimal` as text (JSON numbers would lose digits), bytes as
/// base64, enums as their schema names; lists and maps element by element.
Object? toJsonValue(Object? value) => switch (value) {
      null || String() || bool() || num() => value,
      DateTime() => value.toIso8601String(),
      BigInt() || Decimal() => value.toString(),
      Uint8List() => base64Encode(value),
      SchemaEnum() => value.schemaName,
      List<Object?>() => [for (final item in value) toJsonValue(item)],
      Map<Object?, Object?>() => {
          for (final entry in value.entries)
            '${entry.key}': toJsonValue(entry.value),
        },
      _ => throw InvalidFieldValueException(
          'A ${value.runtimeType} cannot be written as JSON.',
          value: value,
        ),
    };
