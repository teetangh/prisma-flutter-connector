/// Helpers for reading the arguments of attributes and function calls.
library;

import 'package:pfc_schema/src/ast/ast.dart';
import 'package:pfc_schema/src/diagnostics/diagnostic.dart';
import 'package:pfc_schema/src/source/source.dart';

/// A field named inside `[...]` of a key, index or relation, with the options
/// written after it (`createdAt(sort: Desc)`).
final class FieldReference {
  const FieldReference({
    required this.name,
    required this.span,
    this.options,
  });

  /// The field name; dotted when it addresses a composite-type field.
  final String name;

  final SourceSpan span;

  /// The call carrying per-field options, or null for a bare name.
  final FunctionCall? options;
}

/// Reads the arguments of one attribute (or function call) by name or
/// position, reporting duplicates, unknown names and wrong value kinds.
final class ArgumentReader {
  ArgumentReader({
    required this.owner,
    required List<Argument> arguments,
    required this.span,
    required DiagnosticSink diagnostics,
  })  : _arguments = arguments,
        _diagnostics = diagnostics {
    final seen = <String, Argument>{};
    for (final argument in arguments) {
      final name = argument.name;
      if (name == null) continue;
      if (seen.containsKey(name.name)) {
        _diagnostics.error(
          DiagnosticCode.duplicateArgument,
          'Argument "${name.name}" is given more than once in $owner.',
          name.span,
        );
        // Already reported: keep it out of the "unknown argument" check.
        _consumed.add(argument);
      } else {
        seen[name.name] = argument;
      }
    }
  }

  /// How the owner is named in messages: `@relation`, `@@index`, `uuid()`.
  final String owner;

  /// Span of the whole attribute or call, for "missing argument" messages.
  final SourceSpan span;

  final List<Argument> _arguments;
  final DiagnosticSink _diagnostics;
  final Set<Argument> _consumed = {};

  /// The argument called [name]; if absent and [positional] is true, the
  /// first unnamed argument not taken yet. Returns null when neither exists.
  Expression? take(String name, {bool positional = false}) {
    for (final argument in _arguments) {
      if (argument.name?.name == name && _consumed.add(argument)) {
        return argument.value;
      }
    }
    if (positional) {
      for (final argument in _arguments) {
        if (argument.name == null && _consumed.add(argument)) {
          return argument.value;
        }
      }
    }
    return null;
  }

  /// Like [take], but reports a missing argument.
  Expression? require(String name, {bool positional = false}) {
    final value = take(name, positional: positional);
    if (value == null) {
      _diagnostics.error(
        DiagnosticCode.missingAttributeArgument,
        '$owner is missing the "$name" argument.',
        span,
      );
    }
    return value;
  }

  /// Report every argument that was not taken. Call once all known
  /// arguments have been read.
  void finish() {
    for (final argument in _arguments) {
      if (_consumed.contains(argument)) continue;
      final name = argument.name;
      _diagnostics.error(
        DiagnosticCode.unknownArgument,
        name == null
            ? '$owner does not take this argument.'
            : '$owner has no argument called "${name.name}".',
        argument.span,
      );
    }
  }

  // -------------------------------------------------------------------
  // Value readers. Each returns null after reporting a wrong value; an
  // [InvalidExpression] was already reported by the parser and stays quiet.
  // -------------------------------------------------------------------

  String? string(Expression? value, String what) {
    if (value == null || value is InvalidExpression) return null;
    if (value is StringLiteral) return value.value;
    _wrongKind(value, what, 'a string in double quotes');
    return null;
  }

  int? integer(Expression? value, String what) {
    if (value == null || value is InvalidExpression) return null;
    if (value is NumericLiteral && value.isInteger) {
      final parsed = int.tryParse(value.text);
      if (parsed != null) return parsed;
    }
    _wrongKind(value, what, 'a whole number');
    return null;
  }

  bool? boolean(Expression? value, String what) {
    if (value == null || value is InvalidExpression) return null;
    if (value is BooleanLiteral) return value.value;
    _wrongKind(value, what, 'true or false');
    return null;
  }

  /// A bare name such as `Cascade` or `Desc`.
  String? constant(Expression? value, String what) {
    if (value == null || value is InvalidExpression) return null;
    if (value is Reference) return value.name;
    _wrongKind(value, what, 'a name without quotes');
    return null;
  }

  /// A list of field names, each optionally followed by options in
  /// parentheses: `[a, b(sort: Desc)]`.
  List<FieldReference>? fieldList(Expression? value, String what) {
    if (value == null || value is InvalidExpression) return null;
    if (value is! ArrayExpression) {
      _wrongKind(value, what, 'a list of field names in square brackets');
      return null;
    }
    final fields = <FieldReference>[];
    for (final element in value.elements) {
      switch (element) {
        case Reference():
          fields.add(FieldReference(name: element.name, span: element.span));
        case FunctionCall():
          fields.add(FieldReference(
            name: element.name,
            span: element.span,
            options: element,
          ));
        case InvalidExpression():
          break;
        default:
          _wrongKind(element, what, 'a field name');
      }
    }
    return fields;
  }

  void _wrongKind(Expression value, String what, String expected) {
    _diagnostics.error(
      DiagnosticCode.invalidAttributeArgument,
      '$what of $owner must be $expected.',
      value.span,
    );
  }
}

/// The text of a simple expression as it would be written in a schema.
/// Used for native type arguments and for values kept verbatim.
String expressionText(Expression expression) => switch (expression) {
      StringLiteral(:final value) => value,
      NumericLiteral(:final text) => text,
      BooleanLiteral(:final value) => '$value',
      Reference(:final name) => name,
      _ => expression.span.text,
    };
