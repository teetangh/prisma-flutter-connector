import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:pfc_generator/pfc_generator.dart';
import 'package:pfc_runtime/pfc_runtime.dart';
import 'package:pfc_schema/io.dart' as schema_io;
import 'package:pfc_schema/pfc_schema.dart' as schema;
import 'package:test/test.dart';

/// Package root, whether tests start there or at the workspace root.
final String packageRoot = () {
  for (final candidate in ['.', 'packages/generator']) {
    if (File(p.join(candidate, 'lib', 'pfc_generator.dart')).existsSync()) {
      return p.normalize(p.absolute(candidate));
    }
  }
  throw StateError('Cannot find packages/generator from ${Directory.current}.');
}();

String fixture(String name) =>
    p.join(packageRoot, '..', 'schema', 'test', 'fixtures', name);

final String goldenRoot = p.join(packageRoot, 'test', 'golden', 'synthetic');

/// Source text without what the formatter decides: whitespace, and commas
/// before a closing bracket. The checked-in client is formatted; the
/// generator's direct output is not, and formatter versions differ.
String normalize(String source) => source
    .replaceAll(RegExp(r'\s+'), '')
    .replaceAll(RegExp(r',(?=[)\]}])'), '');

SchemaMeta metaOf(String text) {
  final result = schema.loadSchemaString(text);
  if (result.hasErrors) {
    throw StateError('Schema has errors: ${result.errors.join('\n')}');
  }
  return buildSchemaMeta(result.schema);
}

/// Write [client] into a fresh directory inside the package (so package
/// imports resolve), run `dart analyze --fatal-infos` on it, and delete it.
Future<ProcessResult> analyze(GeneratedClient client, String name) async {
  final directory = Directory(p.join(packageRoot, 'test', 'tmp', name));
  if (directory.existsSync()) directory.deleteSync(recursive: true);
  try {
    writeClient(client, directory.path);
    return await Process.run(
      Platform.resolvedExecutable,
      ['analyze', '--fatal-infos', directory.path],
      workingDirectory: packageRoot,
    );
  } finally {
    if (directory.existsSync()) directory.deleteSync(recursive: true);
  }
}

void main() {
  group('synthetic fixture', () {
    final client = generateFromPath(fixture('synthetic'));

    test('generates the expected set of files', () {
      final golden = [
        for (final entity in Directory(goldenRoot).listSync(recursive: true))
          if (entity is File)
            p.relative(entity.path, from: goldenRoot).replaceAll(r'\', '/'),
      ]..sort();
      expect(client.files.keys.toList()..sort(), golden);
      expect(client.files, hasLength(22));
      expect(
        client.files.keys.where((k) => k.startsWith('models/')),
        hasLength(18),
      );
    });

    test('output equals the checked-in client', () {
      // To refresh after an intended change:
      //   dart run bin/pfc_generate.dart \
      //     --schema ../schema/test/fixtures/synthetic \
      //     --output test/golden/synthetic
      for (final entry in client.files.entries) {
        final golden = File(p.joinAll([goldenRoot, ...entry.key.split('/')]));
        expect(
          normalize(entry.value),
          normalize(golden.readAsStringSync()),
          reason: '${entry.key} differs from the checked-in file',
        );
      }
    });

    test('the runtime tests\' copy of the metadata is up to date', () {
      // packages/runtime must not depend on the schema parser or on this
      // package, so its tests use a copy of the generated metadata.dart.
      final copy = File(p.join(
        packageRoot,
        '..',
        'runtime',
        'test',
        'support',
        'fixture_metadata.dart',
      ));
      expect(
        normalize(copy.readAsStringSync()),
        normalize(client.files['metadata.dart']!),
        reason: 'refresh with: cp packages/generator/test/golden/synthetic/'
            'metadata.dart packages/runtime/test/support/'
            'fixture_metadata.dart',
      );
    });

    test('reports what it renamed', () {
      expect(client.notes, [
        'Model Class is generated as ClassModel.',
        'PlanMaterial.class is generated as classRef.',
        'Appointment.class is generated as classRef.',
        'User.Payment is generated as payment.',
      ]);
    });

    test('generating twice gives the same text', () {
      final again = generateFromPath(fixture('synthetic'));
      expect(again.files, client.files);
    });

    test('no file uses Freezed, json_serializable, part files or dynamic', () {
      final banned = RegExp(
        r'freezed|json_annotation|\.g\.dart|^part |\bdynamic\b',
        multiLine: true,
      );
      for (final entry in client.files.entries) {
        expect(
          banned.firstMatch(entry.value)?.group(0),
          isNull,
          reason: entry.key,
        );
      }
    });

    test('the constant metadata equals what the schema bridge builds', () {
      // The checked-in metadata.dart is the generator's output (see above);
      // here its text is checked against the bridge, column by column.
      final meta = buildSchemaMeta(
        schema_io.loadSchemaFromPath(fixture('synthetic')).schema,
      );
      final text = normalize(client.files['metadata.dart']!);
      for (final model in meta.models) {
        expect(
            text,
            contains(
                normalize("name: '${model.name}', table: '${model.table}'")));
        for (final column in model.columns) {
          expect(
            text,
            contains(normalize(
              "name: '${column.name}', column: '${column.column}', "
              'kind: rt.ScalarKind.${column.kind.name}',
            )),
            reason: '${model.name}.${column.name}',
          );
        }
        for (final relation in model.relations) {
          expect(
            text,
            contains(normalize(
              "name: '${relation.name}', target: '${relation.target}', "
              'isList: ${relation.isList}, '
              'link: rt.RelationLink.${relation.link.name}',
            )),
            reason: '${model.name}.${relation.name}',
          );
        }
      }
      expect('rt.ModelMeta('.allMatches(text), hasLength(meta.models.length));
      expect(
        'rt.ColumnMeta('.allMatches(text),
        hasLength(meta.models.fold<int>(0, (n, m) => n + m.columns.length)),
      );
      expect(
        'rt.RelationMeta('.allMatches(text),
        hasLength(meta.models.fold<int>(0, (n, m) => n + m.relations.length)),
      );
    });

    test('the generated client analyses clean', () async {
      final result = await analyze(client, 'synthetic_${pid}_a');
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    }, timeout: const Timeout(Duration(minutes: 3)));
  });

  group('other constructs', () {
    test('the extras fixture generates a client that analyses clean', () async {
      final client = generateFromPath(fixture('extras'));
      // Ignored models and the fields the runtime never reads are left out.
      expect(client.files.keys, isNot(contains('models/ignored.dart')));
      final result = await analyze(client, 'extras_$pid');
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('awkward names generate a client that analyses clean', () async {
      final client = generateClient(metaOf(r'''
enum Switch {
  DEFAULT
  NEW
  IN_REVIEW
  index
  values
  A_1
}

model Future {
  id       Int      @id @default(autoincrement())
  in       Int?
  is       Boolean  @default(false)
  hashCode Int      @default(0)
  toJson   String?
  Type     Switch?
  kinds    Switch[]
  amounts  Decimal[]
  blobs    Json[]
  big      BigInt   @unique
  index    Int      @default(0)
  values   Float    @default(0)
  fieldName String?
  news     New[]
}

model New {
  a       Int
  b       String
  note    String?
  ownerId Int?
  owner   Future? @relation(fields: [ownerId], references: [id])

  @@id([a, b])
  @@unique([b, note])
}

model Lonely {
  key  String   @id @db.Uuid
  when DateTime @db.Date
  data Bytes
  raw  Json
}
'''));
      expect(
          client.files.keys,
          containsAll([
            'models/future_model.dart',
            'models/new_model.dart',
            'models/lonely.dart',
          ]));
      final enums = client.files['enums.dart']!;
      for (final name in [
        'defaultValue(',
        'newValue(',
        'inReview(',
        'indexValue(',
        'valuesValue(',
        'a1(',
      ]) {
        expect(enums, contains(name));
      }
      final model = client.files['models/future_model.dart']!;
      for (final member in [
        'inValue',
        'isValue',
        'hashCodeField',
        'toJsonField',
        'type',
        'indexField(',
        'valuesField(',
        'fieldNameField(',
      ]) {
        expect(model, contains(member));
      }
      expect(
        client.files['models/new_model.dart'],
        contains('NewModelABCompoundUnique'),
      );
      expect(client.files['prisma_client.dart'], contains('get newModel =>'));

      final result = await analyze(client, 'awkward_$pid');
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('a schema without enums or relations', () async {
      final client = generateClient(metaOf('''
model Only {
  id Int @id
}
'''));
      expect(client.files.keys, [
        'enums.dart',
        'models/only.dart',
        'metadata.dart',
        'prisma_client.dart',
        'index.dart',
      ]);
      final result = await analyze(client, 'only_$pid');
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    }, timeout: const Timeout(Duration(minutes: 3)));
  });

  group('refusals', () {
    test('two fields that become the same Dart name', () {
      expect(
        () => generateClient(metaOf('''
model A {
  id       Int @id
  class    Int
  classRef Int
}
''')),
        throwsA(isA<GeneratorException>().having(
          (e) => e.problems.single,
          'problem',
          allOf(contains('"class"'), contains('"classRef"')),
        )),
      );
    });

    test('two enum values that become the same Dart name', () {
      expect(
        () => generateClient(metaOf('''
enum E {
  IN_REVIEW
  in_review
}

model A {
  id Int @id
  e  E
}
''')),
        throwsA(isA<GeneratorException>()),
      );
    });

    test('a model whose generated names collide with another model', () {
      expect(
        () => generateClient(metaOf('''
model User {
  id Int @id
}

model UserWhereInput {
  id Int @id
}
''')),
        throwsA(isA<GeneratorException>().having(
          (e) => e.problems.join('\n'),
          'problems',
          contains('"UserWhereInput"'),
        )),
      );
    });

    test('a schema with errors is not generated', () {
      final directory = Directory(p.join(packageRoot, 'test', 'tmp'))
        ..createSync(recursive: true);
      final file = File(p.join(directory.path, 'bad_$pid.prisma'))
        ..writeAsStringSync('model A {\n  id Int\n}\n');
      try {
        expect(
          () => generateFromPath(file.path),
          throwsA(isA<GeneratorException>()),
        );
      } finally {
        file.deleteSync();
      }
    });
  });

  group('writeClient', () {
    test('replaces the model files of an earlier run', () {
      final directory = Directory(
        p.join(packageRoot, 'test', 'tmp', 'write_$pid'),
      );
      try {
        writeClient(
          generateClient(metaOf('''
model Old {
  id Int @id
}
''')),
          directory.path,
        );
        expect(
          File(p.join(directory.path, 'models', 'old.dart')).existsSync(),
          isTrue,
        );
        final written = writeClient(
          generateClient(metaOf('''
model Fresh {
  id Int @id
}
''')),
          directory.path,
        );
        expect(written, hasLength(5));
        expect(
          File(p.join(directory.path, 'models', 'old.dart')).existsSync(),
          isFalse,
        );
        expect(
          File(p.join(directory.path, 'models', 'fresh.dart')).existsSync(),
          isTrue,
        );
      } finally {
        if (directory.existsSync()) directory.deleteSync(recursive: true);
      }
    });
  });
}
