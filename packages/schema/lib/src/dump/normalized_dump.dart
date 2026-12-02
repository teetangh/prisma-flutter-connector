/// A small, stable JSON view of a resolved schema, in the same shape that
/// `tool/dmmf/dump.mjs` produces from Prisma's DMMF. Comparing the two is how
/// the resolver is cross-checked against Prisma itself.
library;

import 'package:pfc_schema/src/schema/defaults.dart';
import 'package:pfc_schema/src/schema/field.dart';
import 'package:pfc_schema/src/schema/model.dart';
import 'package:pfc_schema/src/schema/schema.dart';

/// The normalised dump of [schema]: enums, models (and views) and composite
/// types, each sorted by name, with fields in declaration order.
///
/// DMMF describes the schema as the client sees it, so the dump leaves out
/// what the client cannot use: models with `@@ignore`, fields with `@ignore`
/// and `Unsupported(...)` fields.
///
/// The shape follows DMMF's conventions, which differ from the resolved
/// model in a few places:
/// - `primaryKey` is set only for a block-level `@@id([...])`; a field-level
///   `@id` is reported on the field (`isId`) instead;
/// - `uniqueFields` lists block-level `@@unique([...])` only;
/// - a field is `isUnique` when it alone is unique and is not the id;
/// - list fields are always `isRequired`;
/// - `cuid()` and `uuid()` carry their default version (1 and 4);
/// - a `DateTime` literal default is written as a UTC instant.
Map<String, Object?> normalizedDump(ResolvedSchema schema) {
  final models = [
    for (final model in schema.models)
      if (!model.isIgnored) model,
  ]..sort((a, b) => a.name.compareTo(b.name));
  final enums = [...schema.enums]..sort((a, b) => a.name.compareTo(b.name));
  final types = [...schema.compositeTypes]
    ..sort((a, b) => a.name.compareTo(b.name));

  return {
    'enums': [
      for (final definition in enums)
        {
          'name': definition.name,
          'dbName': definition.dbName,
          'values': [
            for (final value in definition.values)
              {'name': value.name, 'dbName': value.dbName},
          ],
        },
    ],
    'models': [for (final model in models) _model(model)],
    'types': [
      for (final type in types)
        {
          'name': type.name,
          'dbName': null,
          'schema': null,
          'primaryKey': null,
          'uniqueFields': const <Object?>[],
          'fields': _fields(type.fields),
        },
    ],
  };
}

List<Map<String, Object?>> _fields(List<Field> fields) => [
      for (final field in fields)
        if (!field.isIgnored && field is! UnsupportedField) _field(field),
    ];

Map<String, Object?> _model(Model model) {
  final primaryKey = model.primaryKey;
  return {
    'name': model.name,
    'dbName': model.dbName,
    'schema': model.schemaName,
    'primaryKey': primaryKey != null && !primaryKey.isDefinedOnField
        ? primaryKey.fieldNames
        : null,
    'uniqueFields': [
      for (final unique in model.uniques)
        if (!unique.isDefinedOnField) unique.fieldNames,
    ],
    'fields': _fields(model.fields),
  };
}

Map<String, Object?> _field(Field field) {
  final stored = field is StoredField ? field : null;
  final relation = field is RelationField ? field : null;

  return {
    'name': field.name,
    'dbName': stored?.dbName,
    'kind': switch (field) {
      ScalarField() => 'scalar',
      EnumField() => 'enum',
      RelationField() || CompositeField() => 'object',
      UnsupportedField() => 'unsupported',
    },
    'type': switch (field) {
      UnsupportedField(:final databaseType) => databaseType,
      _ => field.typeName,
    },
    'isList': field.isList,
    'isRequired': !field.isOptional,
    'isId': stored?.isId ?? false,
    'isUnique': stored != null && stored.isUnique && !stored.isId,
    'isUpdatedAt': stored?.isUpdatedAt ?? false,
    'nativeType': stored?.nativeType == null
        ? null
        : {
            'name': stored!.nativeType!.name,
            'args': stored.nativeType!.arguments,
          },
    'default': _default(
      stored?.defaultValue,
      isDateTime: field is ScalarField && field.type == ScalarType.dateTime,
    ),
    'relationName': relation?.relationName,
    'relationFromFields': relation?.foreignKeyFields,
    'relationToFields': relation?.references,
    'relationOnDelete': relation?.onDelete?.prismaName,
    'relationOnUpdate': relation?.onUpdate?.prismaName,
  };
}

Map<String, Object?>? _default(
  DefaultValue? value, {
  required bool isDateTime,
}) =>
    switch (value) {
      null => null,
      ListDefault(:final values) => {
          'list': [
            for (final element in values)
              _scalarText(element, isDateTime: isDateTime),
          ],
        },
      FunctionDefault() => {
          'function': value.function.name,
          'args': _functionArguments(value),
        },
      _ => {'value': _scalarText(value, isDateTime: isDateTime)},
    };

List<String> _functionArguments(FunctionDefault value) {
  if (value.arguments.isNotEmpty) return value.arguments;
  return switch (value.function) {
    DefaultFunction.cuid => const ['1'],
    DefaultFunction.uuid => const ['4'],
    _ => const [],
  };
}

/// The text of a literal default. Numbers are written the way JavaScript
/// prints them, so `1.0` and `1` compare equal.
String _scalarText(DefaultValue value, {required bool isDateTime}) =>
    switch (value) {
      StringDefault(:final value) when isDateTime => _instantText(value),
      StringDefault(:final value) => value,
      BooleanDefault(:final value) => '$value',
      EnumDefault(:final value) => value,
      NumberDefault(:final text) => _numberText(text),
      _ => '$value',
    };

/// A timestamp literal as a UTC instant with millisecond precision, the
/// form JavaScript's `Date.prototype.toISOString` gives.
String _instantText(String text) {
  final instant = DateTime.tryParse(text);
  if (instant == null) return text;
  final utc = instant.toUtc();
  String pad(int value, [int width = 2]) => '$value'.padLeft(width, '0');
  return '${pad(utc.year, 4)}-${pad(utc.month)}-${pad(utc.day)}'
      'T${pad(utc.hour)}:${pad(utc.minute)}:${pad(utc.second)}'
      '.${pad(utc.millisecond, 3)}Z';
}

String _numberText(String text) {
  final integer = BigInt.tryParse(text);
  if (integer != null) return integer.toString();
  final number = double.tryParse(text);
  if (number == null) return text;
  if (number == number.truncateToDouble() && number.abs() < 1e21) {
    return number.toStringAsFixed(0);
  }
  return number.toString();
}

/// Differences between two normalised dumps, as readable lines such as
/// `models.User.fields.email.isUnique: expected true, got false`. Empty when
/// they are equal. [expected] is normally Prisma's dump and [actual] ours.
///
/// Top-level keys present on only one side (for example the tool's
/// `prismaVersion`) are ignored.
List<String> diffNormalizedDumps(
  Map<String, Object?> expected,
  Map<String, Object?> actual,
) {
  final differences = <String>[];
  for (final section in const ['enums', 'models', 'types']) {
    _diffNamedList(
      section,
      (expected[section] as List<Object?>?) ?? const [],
      (actual[section] as List<Object?>?) ?? const [],
      differences,
    );
  }
  return differences;
}

void _diffNamedList(
  String path,
  List<Object?> expected,
  List<Object?> actual,
  List<String> differences,
) {
  Map<String, Map<String, Object?>> index(List<Object?> items) => {
        for (final item in items.cast<Map<String, Object?>>())
          item['name']! as String: item,
      };
  final expectedByName = index(expected);
  final actualByName = index(actual);

  for (final name in expectedByName.keys) {
    final other = actualByName[name];
    if (other == null) {
      differences.add('$path.$name: missing');
      continue;
    }
    _diffMap('$path.$name', expectedByName[name]!, other, differences);
  }
  for (final name in actualByName.keys) {
    if (!expectedByName.containsKey(name)) {
      differences.add('$path.$name: unexpected');
    }
  }

  // Same members: the order matters for fields and enum values.
  if (path.endsWith('.fields') || path.endsWith('.values')) {
    final expectedOrder = expectedByName.keys.toList();
    final actualOrder = actualByName.keys.toList();
    if (expectedOrder.length == actualOrder.length &&
        expectedOrder.toSet().containsAll(actualOrder) &&
        expectedOrder.join(',') != actualOrder.join(',')) {
      differences.add(
        '$path: order differs: expected $expectedOrder, got $actualOrder',
      );
    }
  }
}

void _diffMap(
  String path,
  Map<String, Object?> expected,
  Map<String, Object?> actual,
  List<String> differences,
) {
  for (final key in {...expected.keys, ...actual.keys}) {
    final left = expected[key];
    final right = actual[key];
    if (key == 'fields' || key == 'values') {
      _diffNamedList(
        '$path.$key',
        (left as List<Object?>?) ?? const [],
        (right as List<Object?>?) ?? const [],
        differences,
      );
      continue;
    }
    if (!_deepEquals(left, right)) {
      differences.add('$path.$key: expected $left, got $right');
    }
  }
}

bool _deepEquals(Object? a, Object? b) {
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_deepEquals(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final key in a.keys) {
      if (!b.containsKey(key) || !_deepEquals(a[key], b[key])) return false;
    }
    return true;
  }
  return a == b;
}
