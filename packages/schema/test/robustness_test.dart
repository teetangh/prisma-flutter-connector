/// Bad input is reported, never thrown and never silently dropped.
library;

import 'dart:io';

import 'package:pfc_schema/io.dart';
import 'package:pfc_schema/pfc_schema.dart';
import 'package:test/test.dart';

import 'support/fixtures.dart';

void main() {
  test('garbage input resolves to diagnostics without throwing', () {
    for (final text in [
      '{{{{',
      '}}}}',
      '@@@@',
      'model',
      'model M {',
      'model M { a',
      'model M { a Int @',
      'model M { a Int @x(',
      'model M { a Int @relation(fields: [',
      'model M {\n  a M @relation(fields: , references: [a])\n}',
      'model M {\n  a Int @default(\n}',
      'model M {\n  a Int\n  @@id(\n}',
      'model M {\n  a Int\n  @@index([a(sort: )])\n}',
      'enum E { @@',
      'enum E {\n  A @map(\n}',
      'datasource db { provider = ',
      'datasource db {\n  provider = env(\n}',
      'generator g {\n  previewFeatures = [\n}',
      'type T = String',
      'model M {\n  a Unsupported(\n}',
      '"',
      '/*',
      '\u0000\u0001\u0002',
    ]) {
      final result = loadSchemaString(text);
      expect(result.hasErrors, isTrue, reason: 'input: $text');
      for (final diagnostic in result.diagnostics) {
        // Every diagnostic can be rendered with its source line.
        expect(diagnostic.toPrettyString(), contains('schema.prisma:'));
      }
    }
  });

  test('every truncation of the fixture resolves without throwing', () {
    // Cutting a valid schema at an arbitrary point produces every kind of
    // half-written construct. None of them may crash the loader.
    for (final source in readSchemaSources(fixturePath('synthetic'))) {
      final text = source.text;
      for (var end = 0; end < text.length; end += 7) {
        final result = loadSchemaString(text.substring(0, end));
        expect(result.schema, isNotNull);
      }
    }
  });

  test('every single-line deletion of the fixture resolves without throwing',
      () {
    final sources = readSchemaSources(fixturePath('synthetic'));
    for (var index = 0; index < sources.length; index++) {
      final lines = sources[index].text.split('\n');
      for (var removed = 0; removed < lines.length; removed++) {
        final text = [
          for (var i = 0; i < lines.length; i++)
            if (i != removed) lines[i],
        ].join('\n');
        final result = loadSchema([
          for (var i = 0; i < sources.length; i++)
            i == index ? SchemaSource(sources[i].path, text) : sources[i],
        ]);
        expect(result.schema, isNotNull);
      }
    }
  });

  test('a line the parser cannot read is always reported', () {
    // 1.x skipped lines it did not understand. Here each one is an error
    // that names its line.
    final result = loadSchemaString('''
model M {
  id Int @id
  ??? what is this
  name String
  12 34
}
''');
    expect(result.errors.map((d) => d.span.startLocation.line), [3, 5]);
    expect(result.schema.model('M')!.fields.map((f) => f.name), ['id', 'name']);
  });

  test('diagnostics are ordered: lexing and parsing, then resolution', () {
    final result = loadSchemaString('''
model A {
  id Int @id
  x  Missing
}

model B {
  id Int @id
  broken
}
''');
    expect(result.diagnostics.map((d) => d.code),
        [DiagnosticCode.expectedType, DiagnosticCode.unknownType]);
  });

  test('the fixture files exist where the tests expect them', () {
    expect(Directory(fixturePath('synthetic')).existsSync(), isTrue);
    expect(File(fixturePath('synthetic.dmmf.json')).existsSync(), isTrue);
  });
}
