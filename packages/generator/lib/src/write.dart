/// Loading a schema from disk and writing the generated files.
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:pfc_generator/src/generator.dart';
import 'package:pfc_generator/src/schema_bridge.dart';
import 'package:pfc_schema/io.dart';

/// Load the schema at [schemaPath] (a `.prisma` file or a directory of
/// them) and generate its client.
///
/// Throws [GeneratorException] when the schema has errors; warnings are
/// added to the result's notes.
GeneratedClient generateFromPath(String schemaPath) {
  final result = loadSchemaFromPath(schemaPath);
  if (result.hasErrors) {
    throw GeneratorException([for (final e in result.errors) '$e']);
  }
  final client = generateClient(buildSchemaMeta(result.schema));
  return GeneratedClient(client.files, [
    for (final warning in result.warnings) '$warning',
    ...client.notes,
  ]);
}

/// Write [client] into [outputDirectory], replacing what an earlier run
/// left there: every `.dart` file under `models/` and the top-level files
/// the generator owns are deleted first, so a model removed from the schema
/// does not leave a stale file behind.
///
/// Returns the paths written.
List<String> writeClient(GeneratedClient client, String outputDirectory) {
  final root = Directory(outputDirectory)..createSync(recursive: true);
  final models = Directory(p.join(root.path, 'models'));
  if (models.existsSync()) {
    for (final entity in models.listSync()) {
      if (entity is File && entity.path.endsWith('.dart')) entity.deleteSync();
    }
  }
  final written = <String>[];
  for (final entry in client.files.entries) {
    final file = File(p.joinAll([root.path, ...entry.key.split('/')]));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(entry.value);
    written.add(file.path);
  }
  return written;
}
