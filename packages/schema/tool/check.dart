// Prints the diagnostics and a short summary for a schema file or directory.
//
//   dart run tool/check.dart <schema.prisma | schema-directory>
//
// Exits with 1 when the schema has errors.
// ignore_for_file: avoid_print
import 'dart:io';

import 'package:pfc_schema/io.dart';
import 'package:pfc_schema/pfc_schema.dart';

void main(List<String> arguments) {
  if (arguments.length != 1) {
    stderr
        .writeln('usage: dart run tool/check.dart <schema file or directory>');
    exitCode = 64;
    return;
  }
  final result = loadSchemaFromPath(arguments.single);
  for (final diagnostic in result.diagnostics) {
    print(diagnostic.toPrettyString());
  }
  final schema = result.schema;
  int count(RelationKind kind) =>
      schema.relations.where((r) => r.kind == kind).length;
  print('files: ${result.asts.length}');
  print('models: ${schema.models.length}  enums: ${schema.enums.length}  '
      'composite types: ${schema.compositeTypes.length}');
  print('relations: ${schema.relations.length}  '
      '(one-to-one ${count(RelationKind.oneToOne)}, '
      'one-to-many ${count(RelationKind.oneToMany)}, '
      'many-to-many ${count(RelationKind.manyToMany)})');
  final tables = [
    for (final relation in schema.manyToManyRelations) relation.joinTable!.name,
  ]..sort();
  print('implicit join tables: ${tables.join(', ')}');
  print('errors: ${result.errors.length}  warnings: ${result.warnings.length}');
  if (result.hasErrors) exitCode = 1;
}
