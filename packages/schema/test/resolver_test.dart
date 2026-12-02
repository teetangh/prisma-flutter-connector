/// Resolution of everything except relations: configuration, enums, field
/// kinds, keys, indexes, names, defaults, native types and the rules that
/// are checked on the way.
///
/// The basic cases are carried over from the 1.x suite
/// (`test/unit/prisma_parser_test.dart` at the repository root): providers,
/// every scalar type, optional and list fields, the default functions,
/// enums, `@map` / `@@map`, composite ids, comments and odd whitespace.
library;

import 'package:pfc_schema/pfc_schema.dart';
import 'package:test/test.dart';

import 'support/fixtures.dart';

/// The single model of `model M { id Int @id \n <lines> }`.
Model modelWith(String lines, {String prelude = ''}) =>
    resolveClean('$prelude\nmodel M {\n  id Int @id\n$lines\n}\n').model('M')!;

/// The field `f` declared as `f <declaration>` on a model with an id.
StoredField storedField(String declaration, {String prelude = ''}) =>
    modelWith('  f $declaration', prelude: prelude).field('f')! as StoredField;

/// Codes reported for a model with an id and the given extra lines.
List<DiagnosticCode> codesWith(String lines, {String prelude = ''}) =>
    codesOf('$prelude\nmodel M {\n  id Int @id\n$lines\n}\n');

void main() {
  group('datasource', () {
    test('provider, name and extra properties', () {
      final schema = resolveClean('''
datasource db {
  provider     = "postgresql"
  url          = env("DATABASE_URL")
  directUrl    = env("DIRECT_URL")
  relationMode = "prisma"
  schemas      = ["public", "audit"]
}
''');
      final datasource = schema.datasource!;
      expect(datasource.name, 'db');
      expect(datasource.provider, 'postgresql');
      expect((datasource.url! as ConfigEnv).variable, 'DATABASE_URL');
      expect((datasource.directUrl! as ConfigEnv).variable, 'DIRECT_URL');
      expect(datasource.relationMode, 'prisma');
      expect(datasource.schemas, ['public', 'audit']);
      expect(datasource.properties.keys,
          ['provider', 'url', 'directUrl', 'relationMode', 'schemas']);
    });

    test('other providers', () {
      for (final provider in ['mysql', 'sqlite', 'sqlserver', 'cockroachdb']) {
        final schema =
            resolveClean('datasource db {\n  provider = "$provider"\n}\n');
        expect(schema.datasource!.provider, provider);
      }
    });

    test('a schema without a datasource has none (no default is assumed)', () {
      expect(resolveClean('model M {\n  id Int @id\n}\n').datasource, isNull);
    });

    test('the url may be left out (Prisma 7 keeps it in prisma.config.ts)', () {
      expect(resolveClean(postgres).datasource!.url, isNull);
    });

    test('a literal url is a string value', () {
      final schema = resolveClean(
          'datasource db {\n  provider = "sqlite"\n  url = "file:./dev.db"\n}\n');
      expect((schema.datasource!.url! as ConfigString).value, 'file:./dev.db');
    });

    test('errors: no provider, two datasources, bad env()', () {
      expect(codesOf('datasource db {\n}\n'), [DiagnosticCode.missingProvider]);
      expect(codesOf('datasource db {\n  provider = postgresql\n}\n'),
          [DiagnosticCode.missingProvider]);
      expect(
        codesOf('$postgres\ndatasource other {\n  provider = "mysql"\n}\n'),
        [DiagnosticCode.duplicateDatasource],
      );
      expect(
        codesOf(
            'datasource db {\n  provider = "sqlite"\n  url = env(URL)\n}\n'),
        [DiagnosticCode.invalidConfigValue],
      );
      expect(
        codesOf('datasource db {\n  provider = "a"\n  provider = "b"\n}\n'),
        [DiagnosticCode.duplicateField],
      );
    });
  });

  group('generator', () {
    test('provider, output and preview features', () {
      final schema = resolveClean('''
generator client {
  provider        = "prisma-client-js"
  output          = "../generated"
  previewFeatures = ["relationJoins", "views"]
  engineType      = "client"
}

generator docs {
  provider = "prisma-docs-generator"
}
''');
      expect(schema.generators.map((g) => g.name), ['client', 'docs']);
      final client = schema.generators.first;
      expect(client.provider, 'prisma-client-js');
      expect((client.output! as ConfigString).value, '../generated');
      expect(client.previewFeatures, ['relationJoins', 'views']);
      expect('${client.properties['engineType']}', 'client');
      expect(schema.generators.last.previewFeatures, isEmpty);
    });

    test('errors: no provider, duplicate name', () {
      expect(
          codesOf('generator client {\n}\n'), [DiagnosticCode.missingProvider]);
      expect(
        codesOf('generator g {\n  provider = "a"\n}\n'
            'generator g {\n  provider = "b"\n}\n'),
        [DiagnosticCode.duplicateDeclaration],
      );
    });
  });

  group('enums', () {
    test('values in order, with documentation', () {
      final schema = resolveClean('''
/// Who a user is.
enum Role {
  USER
  /// Staff.
  ADMIN
  MODERATOR // not documentation
}
''');
      final role = schema.enumDefinition('Role')!;
      expect(role.documentation, 'Who a user is.');
      expect(role.values.map((v) => v.name), ['USER', 'ADMIN', 'MODERATOR']);
      expect(role.value('ADMIN')!.documentation, 'Staff.');
      expect(role.value('MISSING'), isNull);
      expect(role.dbName, isNull);
      expect(role.databaseName, 'Role');
    });

    test('@@map on the enum and @map on values', () {
      final schema = resolveClean('''
enum AppointmentStatus {
  PENDING
  IN_PROGRESS @map("in-progress")

  @@map("RequestStatus")
}
''');
      final status = schema.enumDefinition('AppointmentStatus')!;
      expect(status.dbName, 'RequestStatus');
      expect(status.databaseName, 'RequestStatus');
      expect(status.values.map((v) => v.name), ['PENDING', 'IN_PROGRESS']);
      expect(status.value('PENDING')!.dbName, isNull);
      expect(status.value('PENDING')!.databaseValue, 'PENDING');
      expect(status.value('IN_PROGRESS')!.dbName, 'in-progress');
      expect(status.value('IN_PROGRESS')!.databaseValue, 'in-progress');
    });

    test('@@schema on an enum', () {
      final schema = resolveClean('enum E {\n  A\n\n  @@schema("audit")\n}\n');
      expect(schema.enumDefinition('E')!.schemaName, 'audit');
    });

    test('a field of an enum type is an EnumField', () {
      final field = storedField(
        'Role @default(USER)',
        prelude: 'enum Role {\n  USER\n  ADMIN\n}\n',
      );
      expect(field, isA<EnumField>());
      expect((field as EnumField).enumName, 'Role');
      expect(field.typeName, 'Role');
      expect((field.defaultValue! as EnumDefault).value, 'USER');
    });

    test('errors: empty, duplicate value, unknown attributes', () {
      expect(codesOf('enum E {\n}\n'), [DiagnosticCode.emptyEnum]);
      expect(codesOf('enum E {\n  A\n  A\n}\n'),
          [DiagnosticCode.duplicateEnumValue]);
      expect(
          codesOf('enum E {\n  A @id\n}\n'), [DiagnosticCode.unknownAttribute]);
      expect(codesOf('enum E {\n  A\n  @@index([A])\n}\n'),
          [DiagnosticCode.unknownAttribute]);
      expect(codesOf('enum E {\n  A @map(1)\n}\n'),
          [DiagnosticCode.invalidAttributeArgument]);
    });
  });

  group('field kinds and arity', () {
    test('every scalar type', () {
      const types = {
        'String': ScalarType.string,
        'Boolean': ScalarType.boolean,
        'Int': ScalarType.int,
        'BigInt': ScalarType.bigInt,
        'Float': ScalarType.float,
        'Decimal': ScalarType.decimal,
        'DateTime': ScalarType.dateTime,
        'Json': ScalarType.json,
        'Bytes': ScalarType.bytes,
      };
      for (final entry in types.entries) {
        final field = storedField(entry.key) as ScalarField;
        expect(field.type, entry.value, reason: entry.key);
        expect(field.typeName, entry.key);
        expect(ScalarType.fromPrismaName(entry.key), entry.value);
      }
    });

    test('Decimal stays Decimal and BigInt stays BigInt', () {
      // 1.x mapped Decimal to a Dart double at this stage.
      expect((storedField('Decimal') as ScalarField).type, ScalarType.decimal);
      expect((storedField('BigInt') as ScalarField).type, ScalarType.bigInt);
    });

    test('required, optional and list', () {
      final required = storedField('String');
      expect(required.arity, FieldArity.required);
      expect(required.isRequired, isTrue);

      final optional = storedField('String?');
      expect(optional.isOptional, isTrue);
      expect(optional.isRequired, isFalse);

      final list = storedField('String[]');
      expect(list.isList, isTrue);
      expect(list.isRequired, isFalse);
      expect(list.isOptional, isFalse);
    });

    test('Unsupported fields keep their database type', () {
      final field = storedField('Unsupported("circle")?');
      expect(field, isA<UnsupportedField>());
      expect((field as UnsupportedField).databaseType, 'circle');
      expect(field.typeName, 'Unsupported("circle")');
      expect(field.isOptional, isTrue);
    });

    test('composite types', () {
      final schema = resolveClean('''
type Address {
  street String
  zip    String @map("postal_code")
}

model M {
  id      Int      @id
  address Address
  past    Address[]
}
''');
      final address = schema.compositeType('Address')!;
      expect(address.fields.map((f) => f.name), ['street', 'zip']);
      expect((address.field('zip')! as StoredField).dbName, 'postal_code');
      final field = schema.model('M')!.field('address')!;
      expect(field, isA<CompositeField>());
      expect((field as CompositeField).compositeTypeName, 'Address');
      expect(schema.model('M')!.field('past')!.isList, isTrue);
      expect(schema.relations, isEmpty);
    });

    test('views are models of kind view', () {
      final schema = resolveClean('''
view Summary {
  userId Int    @unique
  total  BigInt
}
''');
      final view = schema.model('Summary')!;
      expect(view.kind, ModelKind.view);
      expect(view.isView, isTrue);
      expect('$view', 'view Summary');
    });

    test('a view does not need a unique key', () {
      expect(codesOf('view V {\n  total Int\n}\n'), isEmpty);
    });

    test('errors: unknown type, with a hint for wrong case', () {
      final result =
          loadSchemaString('model M {\n  id Int @id\n  n string\n}\n');
      expect(result.diagnostics.single.code, DiagnosticCode.unknownType);
      expect(result.diagnostics.single.message,
          contains('Did you mean "String"?'));
      expect(result.diagnostics.single.span.display, 'schema.prisma:3:5');
      // The field is left out; the rest of the model is still there.
      expect(result.schema.model('M')!.fields.map((f) => f.name), ['id']);
    });

    test('errors: a relation inside a composite type', () {
      expect(
        codesOf('model U {\n  id Int @id\n}\n\ntype T {\n  user U\n}\n'),
        [DiagnosticCode.invalidRelation],
      );
    });
  });

  group('names', () {
    test('@map on fields and @@map on models', () {
      final schema = resolveClean('''
model User {
  id     Int    @id
  status String @map("requestStatus")

  @@map("users")
}
''');
      final user = schema.model('User')!;
      expect(user.name, 'User');
      expect(user.dbName, 'users');
      expect(user.tableName, 'users');
      final status = user.field('status')! as StoredField;
      expect(status.dbName, 'requestStatus');
      expect(status.columnName, 'requestStatus');
      final id = user.field('id')! as StoredField;
      expect(id.dbName, isNull);
      expect(id.columnName, 'id');
    });

    test('without @@map the table is the model name', () {
      final model = modelWith('');
      expect(model.dbName, isNull);
      expect(model.tableName, 'M');
    });

    test('@map can be written with a named argument', () {
      expect(storedField('String @map(name: "col")').dbName, 'col');
    });

    test('PascalCase and reserved-word field names are kept as written', () {
      final model = modelWith('  Payment String\n  class String');
      expect(model.fields.map((f) => f.name), ['id', 'Payment', 'class']);
    });

    test('@@schema on a model', () {
      final schema =
          resolveClean('model M {\n  id Int @id\n\n  @@schema("audit")\n}\n');
      expect(schema.model('M')!.schemaName, 'audit');
    });

    test('@ignore and @@ignore', () {
      final schema = resolveClean('''
model Kept {
  id     Int    @id
  legacy String @ignore
}

model Skipped {
  data String

  @@ignore
}
''');
      expect(schema.model('Kept')!.isIgnored, isFalse);
      expect(schema.model('Kept')!.field('legacy')!.isIgnored, isTrue);
      expect(schema.model('Kept')!.field('id')!.isIgnored, isFalse);
      // An ignored model does not need a unique key.
      expect(schema.model('Skipped')!.isIgnored, isTrue);
    });

    test('documentation on models and fields', () {
      final schema = resolveClean('''
/// A person.
model User {
  /// The key.
  id Int @id
}
''');
      expect(schema.model('User')!.documentation, 'A person.');
      expect(schema.model('User')!.field('id')!.documentation, 'The key.');
    });

    test('errors: duplicates and invalid names', () {
      expect(
        codesOf('model A {\n  id Int @id\n}\nmodel A {\n  id Int @id\n}\n'),
        [DiagnosticCode.duplicateDeclaration],
      );
      expect(
        codesOf('model A {\n  id Int @id\n}\nenum A {\n  X\n}\n'),
        [DiagnosticCode.duplicateDeclaration],
      );
      expect(codesWith('  n String\n  n Int'), [DiagnosticCode.duplicateField]);
      expect(codesWith('  _n String'), [DiagnosticCode.invalidName]);
      expect(codesOf('model String {\n  id Int @id\n}\n'),
          [DiagnosticCode.invalidName]);
      expect(codesOf('model 1st {\n  id Int @id\n}\n'),
          [DiagnosticCode.invalidName]);
    });

    test('a duplicate declaration names where the first one is', () {
      final result = loadSchemaString(
          'model A {\n  id Int @id\n}\n\nmodel A {\n  id Int @id\n}\n');
      expect(result.diagnostics.single.message, contains('schema.prisma:1:7'));
      expect(result.diagnostics.single.span.display, 'schema.prisma:5:7');
      expect(result.schema.models, hasLength(1));
    });

    test('errors: unknown and repeated attributes', () {
      expect(codesWith('  n String @nope'), [DiagnosticCode.unknownAttribute]);
      expect(codesWith('  n String @unique @unique'),
          [DiagnosticCode.duplicateAttribute]);
      expect(codesWith('  n String\n  @@nope([n])'),
          [DiagnosticCode.unknownAttribute]);
      expect(codesWith('  n String\n  @@map("a")\n  @@map("b")'),
          [DiagnosticCode.duplicateAttribute]);
      expect(codesWith('  n String @map("a", "b")'),
          [DiagnosticCode.unknownArgument]);
      expect(codesWith('  n String @map'),
          [DiagnosticCode.missingAttributeArgument]);
      expect(codesWith('  n String @map(name: "a", name: "b")'),
          [DiagnosticCode.duplicateArgument]);
      expect(codesWith('  n String @ignore(true)'),
          [DiagnosticCode.unknownArgument]);
    });
  });

  group('primary keys', () {
    test('@id on a field', () {
      final model =
          resolveClean('model M {\n  id Int @id\n  n String\n}\n').model('M')!;
      final key = model.primaryKey!;
      expect(key.fieldNames, ['id']);
      expect(key.isDefinedOnField, isTrue);
      expect(key.isComposite, isFalse);
      expect((model.field('id')! as StoredField).isId, isTrue);
      expect((model.field('n')! as StoredField).isId, isFalse);
    });

    test('@@id over several fields', () {
      final model = resolveClean('''
model Counter {
  organizationId String
  fiscalYear     Int
  next           Int

  @@id([organizationId, fiscalYear], name: "orgYear", map: "counter_pk")
}
''').model('Counter')!;
      final key = model.primaryKey!;
      expect(key.fieldNames, ['organizationId', 'fiscalYear']);
      expect(key.isDefinedOnField, isFalse);
      expect(key.isComposite, isTrue);
      expect(key.name, 'orgYear');
      expect(key.dbName, 'counter_pk');
      // No single field is "the id" of a compound key.
      expect(model.storedFields.where((f) => f.isId), isEmpty);
    });

    test('@@id over one field makes that field the id', () {
      final model =
          resolveClean('model M {\n  k String\n\n  @@id([k])\n}\n').model('M')!;
      expect(model.primaryKey!.isDefinedOnField, isFalse);
      expect((model.field('k')! as StoredField).isId, isTrue);
    });

    test('@id options', () {
      final model = resolveClean(
              'model M {\n  id String @id(map: "m_pk", length: 20, sort: Desc)\n}\n')
          .model('M')!;
      expect(model.primaryKey!.dbName, 'm_pk');
      expect(model.primaryKey!.fields.single.length, 20);
      expect(model.primaryKey!.fields.single.sort, IndexSortOrder.desc);
    });

    test('an id without a default has none', () {
      final model =
          resolveClean('model M {\n  email String @id\n}\n').model('M')!;
      expect((model.field('email')! as StoredField).hasDefault, isFalse);
    });

    test('errors: two ids, unknown or relation fields in @@id', () {
      expect(codesOf('model M {\n  a Int @id\n  b Int @id\n}\n'),
          [DiagnosticCode.multipleIds]);
      expect(codesOf('model M {\n  a Int @id\n  b Int\n\n  @@id([a, b])\n}\n'),
          [DiagnosticCode.multipleIds]);
      expect(
        codesOf('model M {\n  a Int\n\n  @@id([a, missing])\n}\n'),
        containsAll([DiagnosticCode.unknownField]),
      );
      expect(
        codesOf('model M {\n  a Int\n\n  @@id([])\n}\n'),
        containsAll([DiagnosticCode.invalidAttributeArgument]),
      );
      expect(
        codesOf('model M {\n  a Int\n\n  @@id(a)\n}\n'),
        containsAll([DiagnosticCode.invalidAttributeArgument]),
      );
    });

    test('errors: a relation field in a key', () {
      final result = loadSchemaString('''
model User {
  id    Int    @id
  posts Post[]
}

model Post {
  authorId Int
  author   User @relation(fields: [authorId], references: [id])
  title    String

  @@id([author, title])
}
''');
      expect(result.diagnostics.map((d) => d.code),
          contains(DiagnosticCode.invalidKeyField));
    });

    test('errors: a model nobody can address', () {
      final result = loadSchemaString('model Log {\n  message String\n}\n');
      final diagnostic = result.diagnostics.single;
      expect(diagnostic.code, DiagnosticCode.missingUniqueCriteria);
      expect(diagnostic.span.text, 'Log');
      expect(diagnostic.span.display, 'schema.prisma:1:7');
    });

    test('no follow-on error when the key field itself is broken', () {
      // The only problem to fix is the one on the id line.
      expect(codesOf('model M {\n  id\n}\n'), [DiagnosticCode.expectedType]);
      expect(codesOf('model M {\n  id Itn @id\n}\n'),
          [DiagnosticCode.unknownType]);
      expect(codesOf('model M {\n  id Int @id(\n}\n'),
          [DiagnosticCode.unclosedDelimiter]);
    });

    test('a unique key over optional fields does not count', () {
      expect(
        codesOf('model M {\n  a Int? @unique\n}\n'),
        [DiagnosticCode.missingUniqueCriteria],
      );
      expect(codesOf('model M {\n  a Int @unique\n}\n'), isEmpty);
      expect(
        codesOf('model M {\n  a Int\n  b Int\n\n  @@unique([a, b])\n}\n'),
        isEmpty,
      );
    });
  });

  group('unique constraints and indexes', () {
    test('@unique on a field', () {
      final model = modelWith('  email String @unique(map: "m_email_key")');
      final unique = model.uniques.single;
      expect(unique.fieldNames, ['email']);
      expect(unique.isDefinedOnField, isTrue);
      expect(unique.dbName, 'm_email_key');
      expect((model.field('email')! as StoredField).isUnique, isTrue);
      expect((model.field('id')! as StoredField).isUnique, isFalse);
    });

    test('@@unique over several fields, with names', () {
      final model = modelWith(
          '  a Int\n  b Int\n\n  @@unique([a, b], name: "ab", map: "m_a_b_key")');
      final unique = model.uniques.single;
      expect(unique.fieldNames, ['a', 'b']);
      expect(unique.isDefinedOnField, isFalse);
      expect(unique.isComposite, isTrue);
      expect(unique.name, 'ab');
      expect(unique.dbName, 'm_a_b_key');
      expect((model.field('a')! as StoredField).isUnique, isFalse);
    });

    test('@@unique over one field makes that field unique', () {
      final model = modelWith('  a Int\n\n  @@unique([a])');
      expect((model.field('a')! as StoredField).isUnique, isTrue);
      expect(model.uniques.single.isDefinedOnField, isFalse);
    });

    test('several unique constraints keep their order, fields first', () {
      final model = modelWith(
          '  a Int\n  b Int @unique\n\n  @@unique([a, b])\n  @@unique([a])');
      expect(model.uniques.map((u) => u.fieldNames), [
        ['b'],
        ['a', 'b'],
        ['a'],
      ]);
    });

    test('uniqueCriteria lists the primary key first', () {
      final model = modelWith('  a Int\n  b Int @unique\n\n  @@unique([a, b])');
      expect(model.uniqueCriteria, [
        ['id'],
        ['b'],
        ['a', 'b'],
      ]);
    });

    test('@@index with per-field options, type and names', () {
      final model = modelWith('''
  userId    Int
  createdAt DateTime
  tags      String[]

  @@index([userId, createdAt(sort: Desc)])
  @@index([tags], type: Gin, map: "m_tags_idx")
  @@index(fields: [createdAt], name: "byDate")''');

      expect(model.indexes, hasLength(3));
      final first = model.indexes[0];
      expect(first.fieldNames, ['userId', 'createdAt']);
      expect(first.fields[0].sort, isNull);
      expect(first.fields[1].sort, IndexSortOrder.desc);
      expect(first.isFulltext, isFalse);
      expect(model.indexes[1].algorithm, 'Gin');
      expect(model.indexes[1].dbName, 'm_tags_idx');
      expect(model.indexes[2].name, 'byDate');
    });

    test('operator classes and lengths', () {
      final model = modelWith('''
  title String
  body  String

  @@index([title(ops: raw("gin_trgm_ops")), body(length: 100, ops: TextPatternOps)], type: Gin)''');
      final fields = model.indexes.single.fields;
      expect(fields[0].operatorClass, 'gin_trgm_ops');
      expect(fields[1].operatorClass, 'TextPatternOps');
      expect(fields[1].length, 100);
    });

    test('@@fulltext', () {
      final model = modelWith('  title String\n\n  @@fulltext([title])');
      expect(model.indexes.single.isFulltext, isTrue);
    });

    test('indexes do not make fields unique', () {
      final model = modelWith('  a Int\n\n  @@index([a])');
      expect((model.field('a')! as StoredField).isUnique, isFalse);
      expect(model.uniques, isEmpty);
    });

    test('errors', () {
      expect(codesWith('  a Int\n\n  @@index([missing])'),
          [DiagnosticCode.unknownField]);
      expect(codesWith('  a Int\n\n  @@index([a(sort: Sideways)])'),
          [DiagnosticCode.invalidAttributeArgument]);
      expect(codesWith('  a Int\n\n  @@index([a(order: Desc)])'),
          [DiagnosticCode.unknownArgument]);
      expect(codesWith('  a Int\n\n  @@index'),
          [DiagnosticCode.missingAttributeArgument]);
      expect(codesWith('  a Int\n\n  @@unique([a], sort: Desc)'),
          [DiagnosticCode.unknownArgument]);
    });
  });

  group('defaults', () {
    FunctionDefault function(String declaration) =>
        storedField(declaration).defaultValue! as FunctionDefault;

    test('functions', () {
      expect(
          function('DateTime @default(now())').function, DefaultFunction.now);
      expect(
          function('String @default(uuid())').function, DefaultFunction.uuid);
      expect(
          function('String @default(cuid())').function, DefaultFunction.cuid);
      expect(function('String @default(nanoid())').function,
          DefaultFunction.nanoid);
      expect(
          function('String @default(ulid())').function, DefaultFunction.ulid);
      expect(function('Int @default(autoincrement())').function,
          DefaultFunction.autoincrement);
      expect(function('BigInt @default(autoincrement())').function,
          DefaultFunction.autoincrement);
    });

    test('versions and lengths', () {
      expect(function('String @default(uuid())').version, isNull);
      expect(function('String @default(uuid(7))').version, 7);
      expect(function('String @default(uuid(4))').version, 4);
      expect(function('String @default(cuid(2))').version, 2);
      expect(function('String @default(nanoid(12))').arguments, ['12']);
    });

    test('dbgenerated keeps its SQL expression', () {
      final value =
          function('String @default(dbgenerated("(gen_random_uuid())::text"))');
      expect(value.function, DefaultFunction.dbgenerated);
      expect(value.expression, '(gen_random_uuid())::text');
      expect(function('String @default(dbgenerated())').expression, isNull);
      expect(
        function('Unsupported("circle") @default(dbgenerated("circle(0,0)"))')
            .expression,
        'circle(0,0)',
      );
    });

    test('which defaults the database generates', () {
      expect(function('Int @default(autoincrement())').isDatabaseGenerated,
          isTrue);
      expect(function('String @default(dbgenerated("x"))').isDatabaseGenerated,
          isTrue);
      expect(function('String @default(uuid())').isDatabaseGenerated, isFalse);
      expect(function('String @default(cuid())').isDatabaseGenerated, isFalse);
      expect(function('DateTime @default(now())').isDatabaseGenerated, isFalse);
      expect(storedField('Int @default(1)').defaultValue!.isDatabaseGenerated,
          isFalse);
    });

    test('literals are typed by the field', () {
      expect(
          (storedField('String @default("guest")').defaultValue!
                  as StringDefault)
              .value,
          'guest');
      expect(
          (storedField('Boolean @default(true)').defaultValue!
                  as BooleanDefault)
              .value,
          isTrue);
      expect(
          (storedField('Int @default(-5)').defaultValue! as NumberDefault).text,
          '-5');
      expect(
          (storedField('Float @default(1.5)').defaultValue! as NumberDefault)
              .asDouble,
          1.5);
      expect(
          (storedField('Float @default(2)').defaultValue! as NumberDefault)
              .isInteger,
          isTrue);
      expect(
          (storedField(r'Json @default("{\"a\":1}")').defaultValue!
                  as StringDefault)
              .value,
          '{"a":1}');
      expect(
          (storedField('DateTime @default("2024-01-01T00:00:00Z")')
                  .defaultValue! as StringDefault)
              .value,
          '2024-01-01T00:00:00Z');
    });

    test('BigInt and Decimal defaults keep full precision', () {
      final big = storedField('BigInt @default(9007199254740993)').defaultValue!
          as NumberDefault;
      expect(big.text, '9007199254740993');
      expect(big.asBigInt, BigInt.parse('9007199254740993'));

      final decimal =
          storedField('Decimal @default(0.10)').defaultValue! as NumberDefault;
      expect(decimal.text, '0.10');
      final quoted = storedField('Decimal @default("12345678901234567890.5")')
          .defaultValue! as NumberDefault;
      expect(quoted.text, '12345678901234567890.5');
    });

    test('list defaults', () {
      final empty =
          storedField('String[] @default([])').defaultValue! as ListDefault;
      expect(empty.values, isEmpty);

      final strings = storedField('String[] @default(["a", "b"])').defaultValue!
          as ListDefault;
      expect(strings.values.map((v) => (v as StringDefault).value), ['a', 'b']);

      final enums = storedField(
        'Role[] @default([USER, ADMIN])',
        prelude: 'enum Role {\n  USER\n  ADMIN\n}\n',
      ).defaultValue! as ListDefault;
      expect(
          enums.values.map((v) => (v as EnumDefault).value), ['USER', 'ADMIN']);
    });

    test('@default(value: ...) and @default(..., map: ...)', () {
      expect(
          (storedField('Int @default(value: 3)').defaultValue! as NumberDefault)
              .text,
          '3');
      expect(storedField('Int @default(3, map: "df_m_f")').hasDefault, isTrue);
    });

    test('no default', () {
      expect(storedField('String').defaultValue, isNull);
      expect(storedField('String').hasDefault, isFalse);
    });

    test('errors: wrong literal for the type', () {
      for (final declaration in [
        'String @default(1)',
        'Int @default("1")',
        'Int @default(1.5)',
        'Boolean @default(1)',
        'Float @default("x")',
        'DateTime @default(5)',
        'Decimal @default("abc")',
        'String @default(GUEST)',
        'String @default([])',
        'String[] @default("a")',
        'String[] @default([1])',
        'String[] @default([uuid()])',
      ]) {
        expect(codesWith('  f $declaration'), [DiagnosticCode.invalidDefault],
            reason: declaration);
      }
    });

    test('errors: functions on the wrong type or with bad arguments', () {
      for (final declaration in [
        'String @default(now())',
        'Int @default(uuid())',
        'DateTime @default(cuid())',
        'String @default(autoincrement())',
        'String[] @default(uuid())',
        'String @default(random())',
        'String @default(uuid(5))',
        'String @default(cuid(3))',
        'String @default(nanoid(1))',
        'String @default(uuid("7"))',
        'DateTime @default(now(1))',
        'String @default(dbgenerated(1))',
        'String @default(dbgenerated("a", "b"))',
      ]) {
        expect(codesWith('  f $declaration'), [DiagnosticCode.invalidDefault],
            reason: declaration);
      }
    });

    test('errors: an enum default that is not a value of the enum', () {
      final result = loadSchemaString(
          'enum Role {\n  USER\n  ADMIN\n}\n\nmodel M {\n  id Int @id\n  r Role @default(OWNER)\n}\n');
      expect(result.diagnostics.single.code, DiagnosticCode.invalidDefault);
      expect(result.diagnostics.single.message, contains('USER, ADMIN'));
      expect(result.diagnostics.single.span.text, 'OWNER');
    });

    test('errors: @default without a value', () {
      expect(codesWith('  f Int @default'),
          [DiagnosticCode.missingAttributeArgument]);
    });
  });

  group('@updatedAt', () {
    test('marks a DateTime field', () {
      final field = storedField('DateTime @updatedAt');
      expect(field.isUpdatedAt, isTrue);
      expect(field.hasDefault, isFalse);
      expect(storedField('DateTime').isUpdatedAt, isFalse);
    });

    test('errors: only on DateTime, no arguments', () {
      expect(codesWith('  f String @updatedAt'),
          [DiagnosticCode.attributeNotAllowed]);
      expect(codesWith('  f DateTime[] @updatedAt'),
          [DiagnosticCode.attributeNotAllowed]);
      expect(codesWith('  f DateTime @updatedAt(true)'),
          [DiagnosticCode.unknownArgument]);
    });
  });

  group('native types', () {
    test('name and arguments are kept', () {
      final varchar = storedField('String @db.VarChar(160)', prelude: postgres);
      expect(varchar.nativeType!.name, 'VarChar');
      expect(varchar.nativeType!.arguments, ['160']);
      expect(varchar.nativeType!.intArgument(0), 160);
      expect(varchar.nativeType!.intArgument(1), isNull);
      expect('${varchar.nativeType}', 'VarChar(160)');

      final decimal =
          storedField('Decimal @db.Decimal(18, 6)', prelude: postgres);
      expect(decimal.nativeType!.arguments, ['18', '6']);
      expect('${decimal.nativeType}', 'Decimal(18, 6)');

      final timestamp =
          storedField('DateTime @db.Timestamptz', prelude: postgres);
      expect(timestamp.nativeType!.name, 'Timestamptz');
      expect(timestamp.nativeType!.arguments, isEmpty);
      expect(
        storedField('DateTime @db.Timestamptz(3)', prelude: postgres)
            .nativeType!
            .arguments,
        ['3'],
      );
    });

    test('distinguishes types the schema type alone cannot', () {
      String? native(String declaration) =>
          storedField(declaration, prelude: postgres).nativeType?.name;
      expect(native('DateTime'), isNull);
      expect(native('DateTime @db.Date'), 'Date');
      expect(native('DateTime @db.Timestamp(6)'), 'Timestamp');
      expect(native('Int @db.SmallInt'), 'SmallInt');
      expect(native('String @db.Text'), 'Text');
      expect(native('String @db.Uuid'), 'Uuid');
      expect(native('Json @db.JsonB'), 'JsonB');
      expect(native('Bytes @db.ByteA'), 'ByteA');
    });

    test('equality is by name and arguments', () {
      final a = storedField('String @db.VarChar(10)', prelude: postgres);
      final b = storedField('String @db.VarChar(10)', prelude: postgres);
      final c = storedField('String @db.VarChar(11)', prelude: postgres);
      expect(a.nativeType, b.nativeType);
      expect(a.nativeType, isNot(c.nativeType));
    });

    test('the prefix is the datasource name', () {
      const datasource = 'datasource pg {\n  provider = "postgresql"\n}\n';
      expect(
        storedField('String @pg.Text', prelude: datasource).nativeType!.name,
        'Text',
      );
      expect(codesWith('  f String @db.Text', prelude: datasource),
          [DiagnosticCode.unknownAttribute]);
    });

    test('without a datasource native types are recorded unchecked', () {
      expect(storedField('String @db.Whatever(1, 2)').nativeType!.arguments,
          ['1', '2']);
    });

    test('for other providers native types are recorded unchecked', () {
      const mysql = 'datasource db {\n  provider = "mysql"\n}\n';
      expect(
        storedField('String @db.LongText', prelude: mysql).nativeType!.name,
        'LongText',
      );
    });

    test('errors: wrong scalar type or argument count', () {
      expect(codesWith('  f Int @db.VarChar(10)', prelude: postgres),
          [DiagnosticCode.invalidNativeType]);
      expect(codesWith('  f String @db.Text(10)', prelude: postgres),
          [DiagnosticCode.invalidNativeType]);
      expect(codesWith('  f Decimal @db.Decimal(1, 2, 3)', prelude: postgres),
          [DiagnosticCode.invalidNativeType]);
      expect(codesWith('  f String @db.VarChar(n: 10)', prelude: postgres),
          [DiagnosticCode.invalidNativeType]);
    });

    test('an unknown PostgreSQL native type is a warning, not an error', () {
      final result = loadSchemaString(
          '$postgres\nmodel M {\n  id Int @id\n  f String @db.Hstore\n}\n');
      expect(result.hasErrors, isFalse);
      expect(result.warnings.single.code, DiagnosticCode.invalidNativeType);
      expect(
        (result.schema.model('M')!.field('f')! as StoredField).nativeType!.name,
        'Hstore',
      );
    });
  });

  group('lookup and immutability', () {
    test('lookups by name', () {
      final schema = resolveClean('''
enum Role {
  USER
}

model User {
  id   Int  @id
  role Role
}
''');
      expect(schema.model('User')!.name, 'User');
      expect(schema.model('Missing'), isNull);
      expect(schema.enumDefinition('Role')!.name, 'Role');
      expect(schema.enumDefinition('User'), isNull);
      expect(schema.compositeType('User'), isNull);
      expect(schema.model('User')!.field('missing'), isNull);
    });

    test('collections cannot be modified', () {
      final schema = resolveClean('model M {\n  id Int @id\n}\n');
      expect(() => schema.models.clear(), throwsUnsupportedError);
      expect(() => schema.model('M')!.fields.clear(), throwsUnsupportedError);
      expect(() => schema.relations.clear(), throwsUnsupportedError);
      expect(() => schema.model('M')!.primaryKey!.fields.clear(),
          throwsUnsupportedError);
    });

    test('models, enums and fields keep declaration order', () {
      final schema = resolveClean('''
model Zebra {
  z  Int @id
  a  Int
  m  Int
}

enum Late {
  X
}

model Apple {
  id Int @id
}

enum Early {
  Y
}
''');
      expect(schema.models.map((m) => m.name), ['Zebra', 'Apple']);
      expect(schema.enums.map((e) => e.name), ['Late', 'Early']);
      expect(schema.model('Zebra')!.fields.map((f) => f.name), ['z', 'a', 'm']);
    });
  });

  group('entry points', () {
    test('loadSchemaOrThrow returns the schema or throws with diagnostics', () {
      final schema = loadSchemaOrThrow(
          [const SchemaSource.inline('model M {\n  id Int @id\n}\n')]);
      expect(schema.models.single.name, 'M');

      expect(
        () => loadSchemaOrThrow(
            [const SchemaSource('bad.prisma', 'model M {\n  id\n}\n')]),
        throwsA(isA<SchemaException>()
            .having((e) => e.errors, 'errors', isNotEmpty)
            .having((e) => '$e', 'text',
                contains('bad.prisma:2:3: error: Field "id" has no type'))),
      );
    });

    test('warnings alone do not throw', () {
      final schema = loadSchemaOrThrow([
        const SchemaSource.inline(
            '$postgres\nmodel M {\n  id Int @id\n  f String @db.Hstore\n}\n'),
      ]);
      expect(schema.models, hasLength(1));
    });

    test('parse errors and resolution errors are reported together', () {
      final result = loadSchemaString('''
model A {
  id Int @id
  broken
}

model B {
  id Int @id
  x  Missing
}
''');
      expect(result.diagnostics.map((d) => d.code),
          [DiagnosticCode.expectedType, DiagnosticCode.unknownType]);
      expect(result.schema.models.map((m) => m.name), ['A', 'B']);
    });
  });
}
