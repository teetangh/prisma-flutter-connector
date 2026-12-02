/// Native type names known per datasource provider.
library;

import 'package:pfc_schema/src/schema/field.dart';

/// The native types a provider accepts, by attribute name, with the scalar
/// type each one belongs to and how many arguments it takes.
final class NativeTypeSpec {
  const NativeTypeSpec(this.scalar, {this.minArgs = 0, this.maxArgs = 0});

  /// The schema scalar type this native type can be attached to.
  final ScalarType scalar;

  final int minArgs;
  final int maxArgs;
}

/// PostgreSQL native types (`@db.<Name>`), from Prisma's PostgreSQL
/// connector documentation ("Native type mapping").
const Map<String, NativeTypeSpec> postgresNativeTypes = {
  // String
  'Text': NativeTypeSpec(ScalarType.string),
  'Char': NativeTypeSpec(ScalarType.string, maxArgs: 1),
  'VarChar': NativeTypeSpec(ScalarType.string, maxArgs: 1),
  'Bit': NativeTypeSpec(ScalarType.string, maxArgs: 1),
  'VarBit': NativeTypeSpec(ScalarType.string, maxArgs: 1),
  'Uuid': NativeTypeSpec(ScalarType.string),
  'Xml': NativeTypeSpec(ScalarType.string),
  'Inet': NativeTypeSpec(ScalarType.string),
  'Citext': NativeTypeSpec(ScalarType.string),
  // Boolean
  'Boolean': NativeTypeSpec(ScalarType.boolean),
  // Int
  'Integer': NativeTypeSpec(ScalarType.int),
  'SmallInt': NativeTypeSpec(ScalarType.int),
  'Oid': NativeTypeSpec(ScalarType.int),
  // BigInt
  'BigInt': NativeTypeSpec(ScalarType.bigInt),
  // Float
  'DoublePrecision': NativeTypeSpec(ScalarType.float),
  'Real': NativeTypeSpec(ScalarType.float),
  // Decimal
  'Decimal': NativeTypeSpec(ScalarType.decimal, maxArgs: 2),
  'Money': NativeTypeSpec(ScalarType.decimal),
  // DateTime
  'Timestamp': NativeTypeSpec(ScalarType.dateTime, maxArgs: 1),
  'Timestamptz': NativeTypeSpec(ScalarType.dateTime, maxArgs: 1),
  'Date': NativeTypeSpec(ScalarType.dateTime),
  'Time': NativeTypeSpec(ScalarType.dateTime, maxArgs: 1),
  'Timetz': NativeTypeSpec(ScalarType.dateTime, maxArgs: 1),
  // Json
  'Json': NativeTypeSpec(ScalarType.json),
  'JsonB': NativeTypeSpec(ScalarType.json),
  // Bytes
  'ByteA': NativeTypeSpec(ScalarType.bytes),
};

/// The table for [provider], or null when this library has none (native
/// types are then recorded without being checked).
Map<String, NativeTypeSpec>? nativeTypesFor(String? provider) =>
    switch (provider) {
      'postgresql' || 'postgres' => postgresNativeTypes,
      _ => null,
    };
