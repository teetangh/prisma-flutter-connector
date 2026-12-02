/// A schema spread over several files resolves as one schema.
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:pfc_schema/io.dart';
import 'package:pfc_schema/pfc_schema.dart';
import 'package:test/test.dart';

void main() {
  group('merging sources', () {
    const config = SchemaSource('config.prisma', '''
datasource db {
  provider = "postgresql"
}
''');
    const users = SchemaSource('users.prisma', '''
model User {
  id    Int    @id
  role  Role   @default(USER)
  posts Post[]
}
''');
    const posts = SchemaSource('posts.prisma', '''
model Post {
  id       Int    @id
  title    String @db.VarChar(200)
  authorId Int
  author   User   @relation(fields: [authorId], references: [id])
}
''');
    const enums = SchemaSource('enums.prisma', '''
enum Role {
  USER
  ADMIN
}
''');

    test('types, enums and relations resolve across files', () {
      final result = loadSchema([config, users, posts, enums]);
      expect(result.diagnostics, isEmpty);
      expect(result.asts, hasLength(4));

      final schema = result.schema;
      expect(schema.models.map((m) => m.name), ['User', 'Post']);
      expect(schema.model('User')!.field('role'), isA<EnumField>());

      final relation = schema.relations.single;
      expect(relation.a, const RelationSide(model: 'Post', field: 'author'));
      expect(relation.b, const RelationSide(model: 'User', field: 'posts'));
    });

    test('the datasource of one file applies to native types in another', () {
      final schema = loadSchema([config, users, posts, enums]).schema;
      final title = schema.model('Post')!.field('title')! as StoredField;
      expect(title.nativeType!.name, 'VarChar');
    });

    test('the result does not depend on the order of the files', () {
      final forward = loadSchema([config, users, posts, enums]);
      final backward = loadSchema([enums, posts, users, config]);
      expect(backward.diagnostics, isEmpty);
      expect(
        diffNormalizedDumps(
          normalizedDump(forward.schema),
          normalizedDump(backward.schema),
        ),
        isEmpty,
      );
      // Declaration order follows the order the files are given in.
      expect(backward.schema.models.map((m) => m.name), ['Post', 'User']);
    });

    test('spans point into the file each declaration came from', () {
      final schema = loadSchema([config, users, posts, enums]).schema;
      expect(schema.model('User')!.span.file.path, 'users.prisma');
      expect(schema.model('Post')!.span.file.path, 'posts.prisma');
      expect(schema.enumDefinition('Role')!.span.file.path, 'enums.prisma');
      expect(schema.model('Post')!.field('author')!.span.display,
          'posts.prisma:5:3');
    });

    test('a duplicate across files names both files', () {
      final result = loadSchema([
        users,
        enums,
        posts,
        const SchemaSource('again.prisma', 'model User {\n  id Int @id\n}\n'),
      ]);
      final diagnostic = result.diagnostics.single;
      expect(diagnostic.code, DiagnosticCode.duplicateDeclaration);
      expect(diagnostic.span.display, 'again.prisma:1:7');
      expect(diagnostic.message, contains('users.prisma:1:7'));
    });

    test('two datasources in different files', () {
      final result = loadSchema([
        config,
        const SchemaSource(
            'other.prisma', 'datasource db2 {\n  provider = "mysql"\n}\n'),
      ]);
      expect(
          result.diagnostics.single.code, DiagnosticCode.duplicateDatasource);
      expect(result.diagnostics.single.span.file.path, 'other.prisma');
    });

    test('errors from every file are reported, each with its own path', () {
      final result = loadSchema([
        const SchemaSource('a.prisma', 'model A {\n  id\n}\n'),
        const SchemaSource(
            'b.prisma', 'model B {\n  id Int @id\n  x Nope\n}\n'),
      ]);
      expect(result.diagnostics.map((d) => '${d.span}'), [
        'a.prisma:2:3',
        'b.prisma:3:5',
      ]);
    });

    test('a missing opposite relation field in another file', () {
      final result = loadSchema([
        const SchemaSource('user.prisma', 'model User {\n  id Int @id\n}\n'),
        posts,
      ]);
      expect(result.diagnostics.single.code,
          DiagnosticCode.missingOppositeRelationField);
      expect(result.diagnostics.single.span.file.path, 'posts.prisma');
    });

    test('an empty list of sources is an empty schema', () {
      final result = loadSchema(const []);
      expect(result.diagnostics, isEmpty);
      expect(result.schema.models, isEmpty);
      expect(result.schema.datasource, isNull);
    });

    test('a file with only comments contributes nothing', () {
      final result = loadSchema([
        const SchemaSource('notes.prisma', '// nothing here\n\n/// or here\n'),
        enums,
      ]);
      expect(result.diagnostics, isEmpty);
      expect(result.schema.enums.single.name, 'Role');
    });
  });

  group('reading from disk', () {
    late Directory directory;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('pfc_schema_test_');
    });

    tearDown(() {
      directory.deleteSync(recursive: true);
    });

    void write(String relative, String text) {
      final file = File(p.join(directory.path, relative));
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(text);
    }

    test('a single file', () {
      write('schema.prisma', 'model M {\n  id Int @id\n}\n');
      final path = p.join(directory.path, 'schema.prisma');
      final sources = readSchemaSources(path);
      expect(sources.single.path, path);
      expect(loadSchemaFromPath(path).schema.models.single.name, 'M');
    });

    test('a directory: every .prisma file, recursively, sorted by path', () {
      write('b.prisma', 'model B {\n  id Int @id\n  a  A[]\n}\n');
      write('a.prisma',
          'model A {\n  id Int @id\n  bId Int\n  b B @relation(fields: [bId], references: [id])\n}\n');
      write('nested/c.prisma', 'enum C {\n  X\n}\n');
      write('notes.txt', 'not a schema');
      write('schema.prisma.bak', 'model Broken {');

      final sources = readSchemaSources(directory.path);
      expect(sources.map((s) => p.relative(s.path, from: directory.path)), [
        'a.prisma',
        'b.prisma',
        p.join('nested', 'c.prisma'),
      ]);

      final result = loadSchemaFromPath(directory.path);
      expect(result.diagnostics, isEmpty);
      expect(result.schema.models.map((m) => m.name), ['A', 'B']);
      expect(result.schema.enums.single.name, 'C');
      expect(result.schema.relations, hasLength(1));
    });

    test('diagnostics show the path of the file on disk', () {
      write('bad.prisma', 'model M {\n  id\n}\n');
      final result = loadSchemaFromPath(directory.path);
      expect('${result.diagnostics.single}',
          startsWith('${p.join(directory.path, 'bad.prisma')}:2:3: error:'));
    });

    test('a directory without .prisma files', () {
      write('readme.md', '# nothing');
      expect(() => readSchemaSources(directory.path),
          throwsA(isA<FileSystemException>()));
    });

    test('a path that does not exist', () {
      expect(() => readSchemaSources(p.join(directory.path, 'missing.prisma')),
          throwsA(isA<FileSystemException>()));
    });
  });
}
