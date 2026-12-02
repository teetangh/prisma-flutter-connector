/// Cross-check of the resolver against Prisma itself.
///
/// `tool/dmmf/dump.mjs` (at the repository root) prints Prisma's DMMF for a
/// schema in a normalised JSON shape. `normalizedDump` produces the same
/// shape from this package's resolved schema. The two must be equal.
///
/// For the fixtures, Prisma's dump is committed next to each one as
/// `test/fixtures/<name>.dmmf.json`, so this test needs no Node. A CI job
/// regenerates those files with the pinned Prisma version and fails if they
/// changed.
///
/// To compare any other schema (nothing is committed):
///
/// ```sh
/// node tool/dmmf/dump.mjs <schema> /tmp/dmmf.json
/// PFC_PARITY_SCHEMA=<schema> PFC_PARITY_DMMF=/tmp/dmmf.json \
///   dart test test/dmmf_parity_test.dart
/// ```
library;

import 'dart:convert';
import 'dart:io';

import 'package:pfc_schema/io.dart';
import 'package:pfc_schema/pfc_schema.dart';
import 'package:test/test.dart';

import 'support/fixtures.dart';

Map<String, Object?> _readDump(String path) =>
    (jsonDecode(File(path).readAsStringSync()) as Map).cast<String, Object?>();

int _count(Map<String, Object?> dump, String section) =>
    (dump[section]! as List<Object?>).length;

int _fieldCount(Map<String, Object?> dump) => [
      for (final model
          in (dump['models']! as List<Object?>).cast<Map<String, Object?>>())
        (model['fields']! as List<Object?>).length,
    ].fold(0, (a, b) => a + b);

void main() {
  // Each fixture is a schema directory with Prisma's dump committed next to
  // it as `<name>.dmmf.json`.
  for (final fixture in const ['synthetic', 'extras']) {
    group('$fixture fixture', () {
      late SchemaResult result;
      late Map<String, Object?> prisma;
      late Map<String, Object?> ours;

      setUpAll(() {
        result = loadSchemaFromPath(fixturePath(fixture));
        prisma = _readDump(fixturePath('$fixture.dmmf.json'));
        ours = normalizedDump(result.schema);
      });

      test('resolves without diagnostics', () {
        expect(
          result.diagnostics.map((d) => d.toPrettyString()).toList(),
          isEmpty,
        );
      });

      test('the committed DMMF dump comes from the pinned Prisma line', () {
        expect(prisma['prismaVersion'], startsWith('7.'));
      });

      test('has the same models, enums and field counts as Prisma', () {
        expect(_count(prisma, 'models'), greaterThan(0));
        expect(_count(ours, 'models'), _count(prisma, 'models'));
        expect(_count(ours, 'enums'), _count(prisma, 'enums'));
        expect(_count(ours, 'types'), _count(prisma, 'types'));
        expect(_fieldCount(ours), _fieldCount(prisma));
      });

      test('matches Prisma field by field', () {
        expect(diffNormalizedDumps(prisma, ours), isEmpty);
      });

      test('the dump survives a JSON round trip unchanged', () {
        final roundTripped =
            (jsonDecode(jsonEncode(ours)) as Map).cast<String, Object?>();
        expect(diffNormalizedDumps(roundTripped, ours), isEmpty);
      });
    });
  }

  group('what the dump leaves out, as DMMF does', () {
    late ResolvedSchema schema;
    late Map<String, Object?> dump;

    Map<String, Object?>? model(String name) {
      for (final model
          in (dump['models']! as List<Object?>).cast<Map<String, Object?>>()) {
        if (model['name'] == name) return model;
      }
      return null;
    }

    List<String> fieldNames(String name) => [
          for (final field in (model(name)!['fields']! as List<Object?>)
              .cast<Map<String, Object?>>())
            field['name']! as String,
        ];

    setUpAll(() {
      schema = loadSchemaFromPath(fixturePath('extras')).schema;
      dump = normalizedDump(schema);
    });

    test('models with @@ignore', () {
      expect(schema.model('Ignored')!.isIgnored, isTrue);
      expect(model('Ignored'), isNull);
    });

    test('fields with @ignore and Unsupported fields', () {
      final scalars = schema.model('Scalars')!;
      expect(scalars.field('legacy')!.isIgnored, isTrue);
      expect(scalars.field('shape'), isA<UnsupportedField>());
      expect(fieldNames('Scalars'), isNot(contains('legacy')));
      expect(fieldNames('Scalars'), isNot(contains('shape')));
      expect(fieldNames('Scalars'), contains('renamed'));
    });

    test('views are listed with the models', () {
      expect(schema.model('OwnerSummary')!.isView, isTrue);
      expect(model('OwnerSummary'), isNotNull);
    });
  });

  group('diffNormalizedDumps reports', () {
    Map<String, Object?> dumpOf(String schema) =>
        normalizedDump(resolveClean(schema));

    const base = '''
model User {
  id    Int    @id
  email String @unique
  posts Post[]
}

model Post {
  id       Int  @id
  authorId Int
  author   User @relation(fields: [authorId], references: [id])
}
''';

    test('nothing for identical schemas', () {
      expect(diffNormalizedDumps(dumpOf(base), dumpOf(base)), isEmpty);
    });

    test('a changed field property', () {
      final changed = base.replaceFirst('String @unique', 'String');
      expect(
        diffNormalizedDumps(dumpOf(base), dumpOf(changed)),
        ['models.User.fields.email.isUnique: expected true, got false'],
      );
    });

    test('a missing and an unexpected field', () {
      final changed = base.replaceFirst('email String @unique', 'name String');
      expect(
        diffNormalizedDumps(dumpOf(base), dumpOf(changed)),
        unorderedEquals([
          'models.User.fields.email: missing',
          'models.User.fields.name: unexpected',
        ]),
      );
    });

    test('a missing model', () {
      final differences = diffNormalizedDumps(
        dumpOf('$base\nmodel Tag {\n  id Int @id\n}\n'),
        dumpOf(base),
      );
      expect(differences, ['models.Tag: missing']);
    });

    test('a different relation key', () {
      final changed = base
          .replaceFirst('authorId Int', 'authorId Int\n  editorId Int')
          .replaceFirst('fields: [authorId]', 'fields: [editorId]');
      expect(
        diffNormalizedDumps(dumpOf(base), dumpOf(changed)),
        contains(
          'models.Post.fields.author.relationFromFields: '
          'expected [authorId], got [editorId]',
        ),
      );
    });

    test('a different field order', () {
      const reordered = '''
model User {
  email String @unique
  id    Int    @id
  posts Post[]
}

model Post {
  id       Int  @id
  authorId Int
  author   User @relation(fields: [authorId], references: [id])
}
''';
      expect(
        diffNormalizedDumps(dumpOf(base), dumpOf(reordered)),
        [
          'models.User.fields: order differs: expected [id, email, posts], '
              'got [email, id, posts]',
        ],
      );
    });
  });

  group('external schema', () {
    final schemaPath = Platform.environment['PFC_PARITY_SCHEMA'];
    final dmmfPath = Platform.environment['PFC_PARITY_DMMF'];
    final skip = schemaPath == null || dmmfPath == null
        ? 'set PFC_PARITY_SCHEMA and PFC_PARITY_DMMF to compare another schema'
        : null;

    test('matches Prisma field by field', () {
      final result = loadSchemaFromPath(schemaPath!);
      final prisma = _readDump(dmmfPath!);
      final ours = normalizedDump(result.schema);
      final differences = diffNormalizedDumps(prisma, ours);

      final relations = result.schema.relations;
      int kind(RelationKind k) => relations.where((r) => r.kind == k).length;
      printOnFailure('differences:\n${differences.join('\n')}');
      // ignore: avoid_print
      print(
        'parity: prisma ${prisma['prismaVersion']}; '
        'models ${_count(ours, 'models')}/${_count(prisma, 'models')}, '
        'enums ${_count(ours, 'enums')}/${_count(prisma, 'enums')}, '
        'fields ${_fieldCount(ours)}/${_fieldCount(prisma)} (ours/prisma); '
        'relations ${relations.length} '
        '(1:1 ${kind(RelationKind.oneToOne)}, '
        '1:n ${kind(RelationKind.oneToMany)}, '
        'm:n ${kind(RelationKind.manyToMany)}); '
        'diagnostics ${result.errors.length} errors, '
        '${result.warnings.length} warnings; '
        'mismatches ${differences.length}',
      );

      expect(result.errors.map((d) => '$d').toList(), isEmpty);
      expect(differences, isEmpty);
    }, skip: skip);
  });
}
