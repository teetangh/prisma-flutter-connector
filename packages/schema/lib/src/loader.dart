/// Entry points: from source text to a resolved schema.
library;

import 'package:pfc_schema/src/ast/ast.dart';
import 'package:pfc_schema/src/diagnostics/diagnostic.dart';
import 'package:pfc_schema/src/parser/parser.dart';
import 'package:pfc_schema/src/resolver/resolver.dart';
import 'package:pfc_schema/src/schema/schema.dart';
import 'package:pfc_schema/src/source/source.dart';

/// The text of one schema file and the path to show in diagnostics.
final class SchemaSource {
  const SchemaSource(this.path, this.text);

  /// A schema held in a string, for tests and tools.
  const SchemaSource.inline(this.text) : path = 'schema.prisma';

  final String path;
  final String text;
}

/// The outcome of loading a schema: syntax trees, the resolved schema and
/// everything that was reported on the way.
final class SchemaResult {
  SchemaResult({
    required List<SchemaAst> asts,
    required this.schema,
    required List<Diagnostic> diagnostics,
  })  : asts = List.unmodifiable(asts),
        diagnostics = List.unmodifiable(diagnostics);

  /// One syntax tree per source, in the order the sources were given.
  final List<SchemaAst> asts;

  /// The resolved schema. Best effort when [hasErrors] is true.
  final ResolvedSchema schema;

  /// Lexing, parsing and resolution problems, in that order.
  final List<Diagnostic> diagnostics;

  bool get hasErrors => diagnostics.any((d) => d.isError);

  Iterable<Diagnostic> get errors => diagnostics.where((d) => d.isError);

  Iterable<Diagnostic> get warnings => diagnostics.where((d) => !d.isError);
}

/// Parse and resolve [sources] as one schema.
///
/// Several sources are merged the way Prisma merges the files of a schema
/// folder: every file contributes its blocks to one shared namespace, so a
/// model in one file can refer to a model or enum in another.
///
/// Never throws for bad input; see [SchemaResult.diagnostics].
SchemaResult loadSchema(Iterable<SchemaSource> sources) {
  final asts = <SchemaAst>[];
  final diagnostics = <Diagnostic>[];
  for (final source in sources) {
    final parsed = Parser.parse(SourceFile(source.path, source.text));
    asts.add(parsed.ast);
    diagnostics.addAll(parsed.diagnostics);
  }
  final resolved = SchemaResolver.resolve(asts, parseDiagnostics: diagnostics);
  diagnostics.addAll(resolved.diagnostics);
  return SchemaResult(
    asts: asts,
    schema: resolved.schema,
    diagnostics: diagnostics,
  );
}

/// Parse and resolve a schema held in one string.
SchemaResult loadSchemaString(String text, {String path = 'schema.prisma'}) =>
    loadSchema([SchemaSource(path, text)]);

/// Like [loadSchema], but throws [SchemaException] when the schema has
/// errors. Warnings do not throw.
ResolvedSchema loadSchemaOrThrow(Iterable<SchemaSource> sources) {
  final result = loadSchema(sources);
  if (result.hasErrors) throw SchemaException(result.diagnostics);
  return result.schema;
}
