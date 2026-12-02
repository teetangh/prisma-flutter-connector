/// Encoding of query values and decoding of result values, driven by the
/// column type from the schema.
library;

import 'dart:typed_data';

import 'package:decimal/decimal.dart';
import 'package:pfc_runtime/src/errors/exceptions.dart';
import 'package:pfc_runtime/src/metadata/metadata.dart';
import 'package:pfc_runtime/src/sql/ast.dart';

/// What to do with an enum label the schema does not know.
///
/// The database can be ahead of the code: another writer may already store a
/// value that was added to the enum after this client was generated.
enum UnknownEnumValue {
  /// Throw [InvalidFieldValueException]. The default.
  error,

  /// Return the database label unchanged, as a string.
  passThrough,
}

/// Converts between Dart values and the values a driver sends and returns.
///
/// Dart types per schema type:
///
/// | Schema     | Dart                                   |
/// |------------|----------------------------------------|
/// | `String`   | `String`                               |
/// | `Boolean`  | `bool`                                 |
/// | `Int`      | `int`                                  |
/// | `BigInt`   | `BigInt`                               |
/// | `Float`    | `double`                               |
/// | `Decimal`  | `Decimal` (package:decimal)            |
/// | `DateTime` | `DateTime`, always UTC when read       |
/// | `Json`     | whatever `jsonDecode` returns          |
/// | `Bytes`    | `Uint8List`                            |
/// | enum       | `String`: the value's name in the schema |
///
/// A list column is a `List` of the element type.
final class ValueCodec {
  const ValueCodec({this.unknownEnumValue = UnknownEnumValue.error});

  final UnknownEnumValue unknownEnumValue;

  /// Encode [value] for a parameter of [type]. Returns the value to hand to
  /// the driver. Throws [InvalidFieldValueException] when [value] is not of
  /// the Dart type that [type] takes.
  Object? encode(Object? value, SqlType type, {String? field}) {
    if (value == null) return null;
    if (type.isList) {
      if (value is! List) {
        throw _mismatch(value, type, field, 'a List');
      }
      final element = type.element;
      // A bytes column is itself a list of ints; a list of them is a list
      // of lists.
      return [for (final item in value) _encodeScalar(item, element, field)];
    }
    return _encodeScalar(value, type, field);
  }

  Object? _encodeScalar(Object? value, SqlType type, String? field) {
    if (value == null) return null;
    switch (type.kind) {
      case ScalarKind.string:
        if (value is String) return value;
        throw _mismatch(value, type, field, 'a String');
      case ScalarKind.boolean:
        if (value is bool) return value;
        throw _mismatch(value, type, field, 'a bool');
      case ScalarKind.int:
        if (value is int) return value;
        throw _mismatch(value, type, field, 'an int');
      case ScalarKind.bigInt:
        if (value is int) return value;
        if (value is BigInt) {
          if (value.isValidInt) return value.toInt();
          throw InvalidFieldValueException(
            'Value $value does not fit a 64-bit BigInt column'
            '${field == null ? '' : ' ("$field")'}.',
            field: field,
            value: value,
            expectedType: 'BigInt',
          );
        }
        throw _mismatch(value, type, field, 'a BigInt');
      case ScalarKind.float:
        if (value is num) return value.toDouble();
        throw _mismatch(value, type, field, 'a double');
      case ScalarKind.decimal:
        if (value is Decimal) return value.toString();
        if (value is int) return value.toString();
        if (value is BigInt) return value.toString();
        throw _mismatch(value, type, field, 'a Decimal');
      case ScalarKind.dateTime:
        if (value is DateTime) return value.toUtc();
        throw _mismatch(value, type, field, 'a DateTime');
      case ScalarKind.json:
        return value;
      case ScalarKind.bytes:
        if (value is Uint8List) return value;
        if (value is List<int>) return Uint8List.fromList(value);
        throw _mismatch(value, type, field, 'a Uint8List');
      case ScalarKind.enumeration:
        final meta = type.enumMeta;
        if (value is String && meta != null) {
          for (final candidate in meta.values) {
            if (candidate.name == value) return candidate.dbName;
          }
          throw InvalidFieldValueException(
            '"$value" is not a value of enum ${meta.name}'
            '${field == null ? '' : ' (field "$field")'}. Its values are: '
            '${meta.values.map((v) => v.name).join(', ')}.',
            field: field,
            value: value,
            expectedType: meta.name,
          );
        }
        throw _mismatch(value, type, field, 'the name of an enum value');
    }
  }

  /// Decode [raw], a value the driver returned for a column of [type].
  Object? decode(Object? raw, SqlType type, {String? field}) {
    if (raw == null) return null;
    if (type.isList) {
      if (raw is! List) throw _undecodable(raw, type, field);
      final element = type.element;
      return [for (final item in raw) _decodeScalar(item, element, field)];
    }
    return _decodeScalar(raw, type, field);
  }

  Object? _decodeScalar(Object? raw, SqlType type, String? field) {
    if (raw == null) return null;
    switch (type.kind) {
      case ScalarKind.string:
        if (raw is String) return raw;
      case ScalarKind.boolean:
        if (raw is bool) return raw;
      case ScalarKind.int:
        if (raw is int) return raw;
      case ScalarKind.bigInt:
        if (raw is int) return BigInt.from(raw);
        if (raw is BigInt) return raw;
        if (raw is String) {
          final parsed = BigInt.tryParse(raw);
          if (parsed != null) return parsed;
        }
      case ScalarKind.float:
        if (raw is num) return raw.toDouble();
        if (raw is String) {
          final parsed = double.tryParse(raw);
          if (parsed != null) return parsed;
        }
      case ScalarKind.decimal:
        if (raw is Decimal) return raw;
        if (raw is String) {
          final parsed = Decimal.tryParse(raw);
          if (parsed != null) return parsed;
        }
        if (raw is int) return Decimal.fromInt(raw);
        if (raw is double) {
          final parsed = Decimal.tryParse(raw.toString());
          if (parsed != null) return parsed;
        }
      case ScalarKind.dateTime:
        if (raw is DateTime) return raw.toUtc();
        if (raw is String) {
          final parsed = DateTime.tryParse(raw);
          if (parsed != null) return parsed.toUtc();
        }
      case ScalarKind.json:
        return raw;
      case ScalarKind.bytes:
        if (raw is Uint8List) return raw;
        if (raw is List<int>) return Uint8List.fromList(raw);
      case ScalarKind.enumeration:
        final meta = type.enumMeta;
        if (raw is String) {
          if (meta == null) return raw;
          for (final candidate in meta.values) {
            if (candidate.dbName == raw) return candidate.name;
          }
          if (unknownEnumValue == UnknownEnumValue.passThrough) return raw;
          throw InvalidFieldValueException(
            'The database returned "$raw" for enum ${meta.name}'
            '${field == null ? '' : ' (field "$field")'}, which is not one '
            'of its values in the schema this client was built from. '
            'Regenerate the client, or decode with '
            'UnknownEnumValue.passThrough.',
            field: field,
            value: raw,
            expectedType: meta.name,
          );
        }
    }
    throw _undecodable(raw, type, field);
  }

  static String _describe(SqlType type) {
    final base = type.kind == ScalarKind.enumeration
        ? (type.enumMeta?.name ?? 'enum')
        : type.kind.name;
    return type.isList ? '$base[]' : base;
  }

  static InvalidFieldValueException _mismatch(
    Object value,
    SqlType type,
    String? field,
    String expected,
  ) =>
      InvalidFieldValueException(
        '${field == null ? 'A value' : 'Field "$field"'} of type '
        '${_describe(type)} takes $expected, but got a ${value.runtimeType}.',
        field: field,
        value: value,
        expectedType: _describe(type),
      );

  static InvalidFieldValueException _undecodable(
    Object raw,
    SqlType type,
    String? field,
  ) =>
      InvalidFieldValueException(
        'Cannot read ${field == null ? 'a value' : 'field "$field"'} of type '
        '${_describe(type)}: the driver returned a ${raw.runtimeType}.',
        field: field,
        value: raw,
        expectedType: _describe(type),
      );
}
