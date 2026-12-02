/// Reading schema files from disk (uses `dart:io`).
library;

import 'dart:io';

import 'package:pfc_schema/pfc_schema.dart';

/// Read the schema at [path]: either one `.prisma` file, or a directory
/// whose `.prisma` files (searched recursively) together form the schema.
///
/// Files are returned sorted by path, so results do not depend on the order
/// the file system lists them in. Throws [FileSystemException] when [path]
/// does not exist or a directory contains no `.prisma` file.
List<SchemaSource> readSchemaSources(String path) {
  final type = FileSystemEntity.typeSync(path);
  switch (type) {
    case FileSystemEntityType.file:
      return [SchemaSource(path, File(path).readAsStringSync())];
    case FileSystemEntityType.directory:
      final files = Directory(path)
          .listSync(recursive: true, followLinks: false)
          .whereType<File>()
          .where((file) => file.path.endsWith('.prisma'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      if (files.isEmpty) {
        throw FileSystemException('No .prisma files found', path);
      }
      return [
        for (final file in files)
          SchemaSource(file.path, file.readAsStringSync()),
      ];
    default:
      throw FileSystemException('Schema path does not exist', path);
  }
}

/// Read and resolve the schema file or schema directory at [path].
SchemaResult loadSchemaFromPath(String path) =>
    loadSchema(readSchemaSources(path));
