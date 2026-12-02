/// Diagnostics: every problem found while reading a schema is reported as a
/// [Diagnostic] with a source position. Nothing is skipped silently.
library;

import 'package:pfc_schema/src/source/source.dart';

/// How serious a [Diagnostic] is.
enum Severity {
  /// The schema cannot be used.
  error,

  /// The schema can be used, but something is probably not intended.
  warning,
}

/// Stable identifiers for the kinds of problem the library reports.
///
/// Tests and tools match on these instead of on message text.
enum DiagnosticCode {
  // Lexing
  unexpectedCharacter,
  unterminatedString,
  invalidEscape,
  unterminatedComment,

  // Parsing
  unexpectedToken,
  expectedIdentifier,
  expectedType,
  expectedExpression,
  unclosedBlock,
  unclosedDelimiter,
  optionalList,
  legacySyntax,

  // Declarations
  duplicateDeclaration,
  duplicateField,
  duplicateEnumValue,
  duplicateAttribute,
  duplicateArgument,
  emptyEnum,
  invalidName,

  // Configuration blocks
  duplicateDatasource,
  missingProvider,
  invalidConfigValue,

  // Types and attributes
  unknownType,
  unknownAttribute,
  invalidAttributeArgument,
  missingAttributeArgument,
  unknownArgument,
  invalidDefault,
  invalidNativeType,
  unknownField,
  attributeNotAllowed,

  // Keys
  missingUniqueCriteria,
  multipleIds,
  invalidKeyField,

  // Relations
  missingOppositeRelationField,
  ambiguousRelation,
  invalidRelation,
  relationFieldCountMismatch,
  unknownReferentialAction,
}

/// One problem found in a schema.
final class Diagnostic {
  const Diagnostic({
    required this.severity,
    required this.code,
    required this.message,
    required this.span,
  });

  const Diagnostic.error(this.code, this.message, this.span)
      : severity = Severity.error;

  const Diagnostic.warning(this.code, this.message, this.span)
      : severity = Severity.warning;

  final Severity severity;
  final DiagnosticCode code;
  final String message;
  final SourceSpan span;

  bool get isError => severity == Severity.error;

  /// `path:line:column: error: message`.
  @override
  String toString() => '${span.display}: ${severity.name}: $message';

  /// [toString] followed by the offending source line and a caret marker.
  String toPrettyString() {
    final location = span.startLocation;
    final line = span.file.lineText(location.line);
    final width = span.length < 1
        ? 1
        : (location.column - 1 + span.length > line.length
            ? (line.length - location.column + 1).clamp(1, line.length + 1)
            : span.length);
    final gutter = '${location.line}'.padLeft(4);
    return '$this\n'
        '$gutter | $line\n'
        '     | ${' ' * (location.column - 1)}${'^' * width}';
  }
}

/// Collects diagnostics during one phase.
final class DiagnosticSink {
  final List<Diagnostic> _diagnostics = [];

  List<Diagnostic> get diagnostics => List.unmodifiable(_diagnostics);

  bool get hasErrors => _diagnostics.any((d) => d.isError);

  void add(Diagnostic diagnostic) => _diagnostics.add(diagnostic);

  void addAll(Iterable<Diagnostic> diagnostics) =>
      _diagnostics.addAll(diagnostics);

  void error(DiagnosticCode code, String message, SourceSpan span) =>
      _diagnostics.add(Diagnostic.error(code, message, span));

  void warning(DiagnosticCode code, String message, SourceSpan span) =>
      _diagnostics.add(Diagnostic.warning(code, message, span));
}

/// Thrown by the `*OrThrow` entry points when a schema has errors.
final class SchemaException implements Exception {
  SchemaException(Iterable<Diagnostic> diagnostics)
      : diagnostics = List.unmodifiable(diagnostics);

  /// Everything that was reported, warnings included.
  final List<Diagnostic> diagnostics;

  Iterable<Diagnostic> get errors => diagnostics.where((d) => d.isError);

  @override
  String toString() {
    final errors = this.errors.toList();
    final buffer = StringBuffer(
        'Schema has ${errors.length} error${errors.length == 1 ? '' : 's'}:');
    for (final diagnostic in errors) {
      buffer.write('\n  $diagnostic');
    }
    return buffer.toString();
  }
}
