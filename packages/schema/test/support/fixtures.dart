import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:pfc_schema/io.dart';
import 'package:pfc_schema/pfc_schema.dart';

/// Absolute path of `test/fixtures/<relative>`, whether the tests are started
/// from the package directory or from the workspace root.
String fixturePath(String relative) {
  for (final base in ['test/fixtures', 'packages/schema/test/fixtures']) {
    final candidate = p.join(Directory.current.path, base);
    if (Directory(candidate).existsSync()) return p.join(candidate, relative);
  }
  throw StateError(
    'Cannot find test/fixtures from ${Directory.current.path}. Run the tests '
    'from packages/schema or from the workspace root.',
  );
}

/// The synthetic fixture schema (a directory of `.prisma` files), resolved.
SchemaResult loadSyntheticFixture() =>
    loadSchemaFromPath(fixturePath('synthetic'));

/// Resolve [text] and fail the calling test with the diagnostics if it has
/// any, errors or warnings.
ResolvedSchema resolveClean(String text) {
  final result = loadSchemaString(text);
  if (result.diagnostics.isNotEmpty) {
    throw StateError(
      'Expected a clean schema but got:\n'
      '${result.diagnostics.map((d) => d.toPrettyString()).join('\n')}',
    );
  }
  return result.schema;
}

/// The diagnostic codes reported for [text], in order.
List<DiagnosticCode> codesOf(String text) =>
    [for (final d in loadSchemaString(text).diagnostics) d.code];

/// A minimal datasource block for schemas that need one.
const postgres = '''
datasource db {
  provider = "postgresql"
}
''';
