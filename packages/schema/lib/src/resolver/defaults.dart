/// Reads `@default(...)` into a typed [DefaultValue].
library;

import 'package:pfc_schema/src/ast/ast.dart';
import 'package:pfc_schema/src/diagnostics/diagnostic.dart';
import 'package:pfc_schema/src/resolver/arguments.dart';
import 'package:pfc_schema/src/resolver/drafts.dart';
import 'package:pfc_schema/src/schema/defaults.dart';
import 'package:pfc_schema/src/schema/field.dart';
import 'package:pfc_schema/src/schema/schema.dart';

/// Resolves the value of `@default(...)` against the type of its field.
final class DefaultResolver {
  DefaultResolver({
    required DiagnosticSink diagnostics,
    required Map<String, EnumDefinition> enumsByName,
  })  : _diagnostics = diagnostics,
        _enumsByName = enumsByName;

  final DiagnosticSink _diagnostics;
  final Map<String, EnumDefinition> _enumsByName;

  /// The default of [field] written as [value], or null after reporting why
  /// it is not valid.
  DefaultValue? resolve(StoredFieldDraft field, Expression value) {
    if (value is InvalidExpression) return null;

    if (value is FunctionCall) return _function(field, value);

    if (field.isList) {
      if (value is! ArrayExpression) {
        _invalid(
          value,
          'The default of list field "${field.name}" must be a list, for '
          'example @default([]).',
        );
        return null;
      }
      final elements = <DefaultValue>[];
      for (final element in value.elements) {
        if (element is FunctionCall) {
          _invalid(element, 'Functions are not allowed inside a list default.');
          return null;
        }
        final resolved = _literal(field, element);
        if (resolved == null) return null;
        elements.add(resolved);
      }
      return ListDefault(elements, value.span);
    }

    if (value is ArrayExpression) {
      _invalid(
        value,
        'Field "${field.name}" is not a list, so its default cannot be a '
        'list.',
      );
      return null;
    }
    return _literal(field, value);
  }

  DefaultValue? _literal(StoredFieldDraft field, Expression value) {
    switch (field.kind) {
      case FieldKind.enumeration:
        final enumName = field.declaration.type.name.name;
        final definition = _enumsByName[enumName];
        if (value is Reference && value.path.length == 1) {
          if (definition == null || definition.value(value.name) != null) {
            return EnumDefault(value.name, value.span);
          }
          _invalid(
            value,
            '"${value.name}" is not a value of enum "$enumName". Its values '
            'are: ${definition.values.map((v) => v.name).join(', ')}.',
          );
          return null;
        }
        _invalid(
          value,
          'The default of enum field "${field.name}" must be one of the '
          'values of "$enumName", written without quotes.',
        );
        return null;

      case FieldKind.composite:
        _invalid(
          value,
          'Defaults on composite-type fields are not supported by this '
          'library.',
        );
        return null;

      case FieldKind.unsupported:
        _invalid(
          value,
          'An Unsupported field can only take a database default: '
          '@default(dbgenerated("...")).',
        );
        return null;

      case FieldKind.scalar:
        return _scalarLiteral(field, value);
    }
  }

  DefaultValue? _scalarLiteral(StoredFieldDraft field, Expression value) {
    final scalar = field.scalar!;
    switch (scalar) {
      case ScalarType.string ||
            ScalarType.dateTime ||
            ScalarType.json ||
            ScalarType.bytes:
        if (value is StringLiteral) {
          return StringDefault(value.value, value.span);
        }
      case ScalarType.boolean:
        if (value is BooleanLiteral) {
          return BooleanDefault(value.value, value.span);
        }
      case ScalarType.int || ScalarType.bigInt:
        if (value is NumericLiteral && value.isInteger) {
          return NumberDefault(value.text, value.span);
        }
      case ScalarType.float:
        if (value is NumericLiteral) {
          return NumberDefault(value.text, value.span);
        }
      case ScalarType.decimal:
        if (value is NumericLiteral) {
          return NumberDefault(value.text, value.span);
        }
        if (value is StringLiteral && num.tryParse(value.value) != null) {
          return NumberDefault(value.value, value.span);
        }
    }

    final expected = switch (scalar) {
      ScalarType.string => 'a string in double quotes',
      ScalarType.dateTime =>
        'now() or a timestamp string such as "2024-01-01T00:00:00Z"',
      ScalarType.json => r'a JSON document written as a string, such as "{}"',
      ScalarType.bytes => 'a base64 string',
      ScalarType.boolean => 'true or false',
      ScalarType.int || ScalarType.bigInt => 'a whole number',
      ScalarType.float || ScalarType.decimal => 'a number',
    };
    _invalid(
      value,
      'The default of ${scalar.prismaName} field "${field.name}" must be '
      '$expected.',
    );
    return null;
  }

  DefaultValue? _function(StoredFieldDraft field, FunctionCall call) {
    final function = switch (call.name) {
      'now' => DefaultFunction.now,
      'uuid' => DefaultFunction.uuid,
      'cuid' => DefaultFunction.cuid,
      'nanoid' => DefaultFunction.nanoid,
      'ulid' => DefaultFunction.ulid,
      'autoincrement' => DefaultFunction.autoincrement,
      'sequence' => DefaultFunction.sequence,
      'dbgenerated' => DefaultFunction.dbgenerated,
      'auto' => DefaultFunction.auto,
      _ => null,
    };
    if (function == null) {
      _invalid(
        call,
        '"${call.name}" is not a function that can be used in @default. '
        'Known functions: now, uuid, cuid, nanoid, ulid, autoincrement, '
        'sequence, dbgenerated, auto.',
      );
      return null;
    }

    final scalar = field.kind == FieldKind.scalar ? field.scalar : null;
    final allowed = switch (function) {
      DefaultFunction.now => scalar == ScalarType.dateTime,
      DefaultFunction.uuid ||
      DefaultFunction.cuid ||
      DefaultFunction.nanoid ||
      DefaultFunction.ulid =>
        scalar == ScalarType.string,
      DefaultFunction.autoincrement ||
      DefaultFunction.sequence =>
        scalar == ScalarType.int || scalar == ScalarType.bigInt,
      DefaultFunction.auto => scalar == ScalarType.string,
      DefaultFunction.dbgenerated => true,
    };
    if (!allowed || (field.isList && function != DefaultFunction.dbgenerated)) {
      final expected = switch (function) {
        DefaultFunction.now => 'DateTime',
        DefaultFunction.autoincrement ||
        DefaultFunction.sequence =>
          'Int or BigInt',
        _ => 'String',
      };
      final arity = field.isList ? '[]' : '';
      _invalid(
        call,
        '${call.name}() can only be the default of a $expected field; '
        '"${field.name}" is ${field.declaration.type.name.name}$arity.',
      );
      return null;
    }

    final arguments = <String>[];
    switch (function) {
      case DefaultFunction.now ||
            DefaultFunction.ulid ||
            DefaultFunction.autoincrement ||
            DefaultFunction.auto:
        if (call.arguments.isNotEmpty) {
          _invalid(call, '${call.name}() does not take arguments.');
          return null;
        }

      case DefaultFunction.uuid:
        final version = _optionalInt(call);
        if (version == _bad) return null;
        if (version != null && version != 4 && version != 7) {
          _invalid(call, 'uuid() supports versions 4 and 7, not $version.');
          return null;
        }
        if (version != null) arguments.add('$version');

      case DefaultFunction.cuid:
        final version = _optionalInt(call);
        if (version == _bad) return null;
        if (version != null && version != 1 && version != 2) {
          _invalid(call, 'cuid() supports versions 1 and 2, not $version.');
          return null;
        }
        if (version != null) arguments.add('$version');

      case DefaultFunction.nanoid:
        final length = _optionalInt(call);
        if (length == _bad) return null;
        if (length != null && (length < 2 || length > 255)) {
          _invalid(call, 'nanoid() takes a length from 2 to 255, not $length.');
          return null;
        }
        if (length != null) arguments.add('$length');

      case DefaultFunction.dbgenerated:
        if (call.arguments.length > 1 ||
            (call.arguments.isNotEmpty &&
                (call.arguments.first.name != null ||
                    call.arguments.first.value is! StringLiteral))) {
          _invalid(
            call,
            'dbgenerated() takes at most one argument: the SQL expression '
            'as a string.',
          );
          return null;
        }
        if (call.arguments.isNotEmpty) {
          arguments.add((call.arguments.first.value as StringLiteral).value);
        }

      case DefaultFunction.sequence:
        for (final argument in call.arguments) {
          final name = argument.name;
          if (name == null) {
            _invalid(call, 'sequence() takes named arguments only.');
            return null;
          }
          arguments.add('${name.name}: ${expressionText(argument.value)}');
        }
    }

    return FunctionDefault(function, call.span, arguments: arguments);
  }

  /// Sentinel for "an argument was given but is not a whole number".
  static const int _bad = -1 << 62;

  /// The single optional whole-number argument of [call]: null when absent,
  /// [_bad] after reporting an invalid one.
  int? _optionalInt(FunctionCall call) {
    if (call.arguments.isEmpty) return null;
    final first = call.arguments.first;
    final value = first.value;
    if (call.arguments.length == 1 &&
        first.name == null &&
        value is NumericLiteral &&
        value.isInteger) {
      final parsed = int.tryParse(value.text);
      if (parsed != null) return parsed;
    }
    _invalid(
      call,
      '${call.name}() takes at most one argument, a whole number.',
    );
    return _bad;
  }

  void _invalid(Expression at, String message) {
    _diagnostics.error(DiagnosticCode.invalidDefault, message, at.span);
  }
}
