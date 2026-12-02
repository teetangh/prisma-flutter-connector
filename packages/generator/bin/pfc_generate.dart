// Command-line entry point of the generator.
//
//   dart run pfc_generator:pfc_generate --schema prisma/schema --output lib/generated
import 'dart:io';

import 'package:pfc_generator/pfc_generator.dart';

const _usage = '''
Generates a typed Dart client from a Prisma schema.

Usage: pfc_generate --schema <file or directory> --output <directory> [--no-format]

  --schema     A .prisma file, or a directory of .prisma files.
  --output     Directory for the generated files. Files of an earlier run
               in it are replaced.
  --no-format  Do not run `dart format` on the output.
  --help       Show this text.
''';

Future<void> main(List<String> arguments) async {
  String? schema;
  String? output;
  var format = true;

  for (var i = 0; i < arguments.length; i++) {
    final argument = arguments[i];
    String value() {
      if (argument.contains('=')) {
        return argument.substring(argument.indexOf('=') + 1);
      }
      if (i + 1 >= arguments.length) {
        stderr.writeln('Missing value for $argument.\n\n$_usage');
        exit(64);
      }
      return arguments[++i];
    }

    final name = argument.split('=').first;
    switch (name) {
      case '--schema':
        schema = value();
      case '--output':
        output = value();
      case '--no-format':
        format = false;
      case '--help' || '-h':
        stdout.write(_usage);
        return;
      default:
        stderr.writeln('Unknown argument "$argument".\n\n$_usage');
        exit(64);
    }
  }

  if (schema == null || output == null) {
    stderr.writeln('Both --schema and --output are required.\n\n$_usage');
    exit(64);
  }
  if (FileSystemEntity.typeSync(schema) == FileSystemEntityType.notFound) {
    stderr.writeln('No schema at "$schema".');
    exit(66);
  }

  final GeneratedClient client;
  try {
    client = generateFromPath(schema);
  } on GeneratorException catch (error) {
    stderr.writeln(error);
    exit(65);
  }

  final written = writeClient(client, output);
  for (final note in client.notes) {
    stdout.writeln('note: $note');
  }

  if (format) {
    final result = await Process.run(
      Platform.resolvedExecutable,
      ['format', output],
    );
    if (result.exitCode != 0) {
      stderr
        ..writeln('`dart format` failed on the generated files:')
        ..writeln(result.stderr);
      exit(70);
    }
  }

  final lines = written.fold<int>(
    0,
    (sum, path) => sum + File(path).readAsLinesSync().length,
  );
  stdout.writeln(
    'Generated ${written.length} files ($lines lines) in $output.',
  );
}
