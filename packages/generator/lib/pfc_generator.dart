/// Generates a typed Dart client from a Prisma schema.
///
/// ```dart
/// final result = loadSchemaFromPath('prisma/schema');
/// final client = generateClient(buildSchemaMeta(result.schema));
/// ```
///
/// The command-line entry point is `bin/pfc_generate.dart`.
library;

export 'src/generator.dart'
    show GeneratedClient, GeneratorException, generateClient;
export 'src/schema_bridge.dart' show buildSchemaMeta;
export 'src/write.dart' show generateFromPath, writeClient;
