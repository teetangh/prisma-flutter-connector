import 'package:pfc_schema/pfc_schema.dart';
import 'package:test/test.dart';

ParseResult parse(String text) => Parser.parse(SourceFile('test.prisma', text));

/// Parse [text], failing the test if anything was reported.
SchemaAst parseClean(String text) {
  final result = parse(text);
  expect(
    result.diagnostics.map((d) => d.toPrettyString()).toList(),
    isEmpty,
    reason: 'expected no diagnostics',
  );
  return result.ast;
}

List<DiagnosticCode> codes(String text) =>
    [for (final d in parse(text).diagnostics) d.code];

/// The single field of the single model in `model M { <line> }`.
FieldDeclaration field(String line) =>
    parseClean('model M {\n  $line\n}\n').models.single.fields.single;

/// The value of the single argument of `@a(<expression>)`.
Expression expr(String expression) =>
    field('f Int @a($expression)').attributes.single.arguments.single.value;

void main() {
  group('blocks', () {
    test('model, view, type, enum, datasource and generator', () {
      final ast = parseClean('''
datasource db {
  provider = "postgresql"
}

generator client {
  provider = "prisma-client-js"
}

model User {
  id Int @id
}

view UserSummary {
  id Int @unique
}

type Address {
  street String
}

enum Role {
  USER
  ADMIN
}
''');

      expect(ast.declarations.map((d) => d.name.name), [
        'db',
        'client',
        'User',
        'UserSummary',
        'Address',
        'Role',
      ]);
      expect(ast.configBlocks.map((b) => b.keyword), [
        ConfigKeyword.datasource,
        ConfigKeyword.generator,
      ]);
      expect(ast.models.map((m) => m.keyword), [
        ModelKeyword.model,
        ModelKeyword.view,
        ModelKeyword.type,
      ]);
      expect(
          ast.enums.single.values.map((v) => v.name.name), ['USER', 'ADMIN']);
    });

    test('an empty file has no declarations', () {
      expect(parseClean('').declarations, isEmpty);
      expect(parseClean('\n\n// just a comment\n').declarations, isEmpty);
    });

    test('an empty model body is valid syntax', () {
      expect(parseClean('model M {\n}\n').models.single.fields, isEmpty);
      expect(parseClean('model M {}').models.single.fields, isEmpty);
    });

    test('block keywords can be used as field and model names', () {
      final ast = parseClean('''
model model {
  type  String
  enum  String
  model String
  view  String
}
''');
      expect(ast.models.single.name.name, 'model');
      expect(ast.models.single.fields.map((f) => f.name.name),
          ['type', 'enum', 'model', 'view']);
    });

    test('declaration spans cover the whole block', () {
      const text = 'model A {\n  id Int\n}\n\nmodel B {\n  id Int\n}\n';
      final ast = parseClean(text);
      expect(ast.models.first.span.text, 'model A {\n  id Int\n}');
      expect(ast.models.last.span.startLocation.line, 5);
      expect(ast.models.last.name.span.display, 'test.prisma:5:7');
    });
  });

  group('field types', () {
    test('required, optional and list', () {
      expect(field('a String').type.arity, FieldArity.required);
      expect(field('a String?').type.arity, FieldArity.optional);
      expect(field('a String[]').type.arity, FieldArity.list);
      expect(field('a String[]').type.name.name, 'String');
    });

    test('Unsupported("...") keeps the database type', () {
      final type =
          field('location Unsupported("geography(Point, 4326)")?').type;
      expect(type.isUnsupported, isTrue);
      expect(type.unsupported, 'geography(Point, 4326)');
      expect(type.arity, FieldArity.optional);
    });

    test('a field named Unsupported-like type without parentheses is a name',
        () {
      final type = field('x Unsupported').type;
      expect(type.isUnsupported, isFalse);
      expect(type.name.name, 'Unsupported');
    });

    test('the type span covers the arity marker', () {
      expect(field('tags String[]').type.span.text, 'String[]');
      expect(field('nick String?').type.span.text, 'String?');
    });
  });

  group('attributes', () {
    test('without arguments', () {
      final attribute = field('id Int @id').attributes.single;
      expect(attribute.name, 'id');
      expect(attribute.isBlockAttribute, isFalse);
      expect(attribute.hasArgumentList, isFalse);
      expect(attribute.arguments, isEmpty);
    });

    test('empty parentheses are recorded', () {
      expect(field('id Int @id()').attributes.single.hasArgumentList, isTrue);
    });

    test('several attributes in order', () {
      expect(
        field('id String @id @default(uuid()) @map("pk")')
            .attributes
            .map((a) => a.name),
        ['id', 'default', 'map'],
      );
    });

    test('dotted names', () {
      final attribute = field('name String @db.VarChar(255)').attributes.single;
      expect(attribute.name, 'db.VarChar');
      expect(attribute.path.map((p) => p.name), ['db', 'VarChar']);
      expect((attribute.arguments.single.value as NumericLiteral).text, '255');
    });

    test('positional and named arguments', () {
      final attribute = field(
        'author User @relation("Written", fields: [authorId], '
        'references: [id], onDelete: Cascade)',
      ).attributes.single;

      expect(attribute.arguments.map((a) => a.name?.name),
          [null, 'fields', 'references', 'onDelete']);
      expect(
          (attribute.firstPositional!.value as StringLiteral).value, 'Written');
      expect(attribute.named('onDelete')!.value, isA<Reference>());
      expect(attribute.named('missing'), isNull);
    });

    test('a trailing comma in an argument list', () {
      expect(
          field('f Int @a(1, 2,)').attributes.single.arguments, hasLength(2));
    });

    test('block attributes', () {
      final model = parseClean('''
model M {
  a Int
  b Int

  @@id([a, b])
  @@unique([b], name: "onlyB", map: "b_uq")
  @@index([a, b(sort: Desc)])
  @@map("m")
}
''').models.single;

      expect(model.attributes.map((a) => a.name),
          ['id', 'unique', 'index', 'map']);
      expect(
          model.attributes,
          everyElement(isA<Attribute>()
              .having((a) => a.isBlockAttribute, 'block', isTrue)));
      expect(model.fields, hasLength(2));
    });

    test('argument lists may span lines', () {
      final model = parseClean('''
model M {
  a Int
  b Int

  @@index(
    [
      a,
      b(sort: Desc), // newest first
    ],
    map: "m_a_b_idx"
  )
}
''').models.single;

      final index = model.attributes.single;
      final fields = index.arguments.first.value as ArrayExpression;
      expect(fields.elements, hasLength(2));
      expect((index.named('map')!.value as StringLiteral).value, 'm_a_b_idx');
    });

    test('attribute spans start at the @ sign', () {
      final attribute =
          field('id Int @default(autoincrement())').attributes.single;
      expect(attribute.span.text, '@default(autoincrement())');
    });
  });

  group('expressions', () {
    test('strings, with escapes decoded', () {
      expect((expr(r'"a \"quoted\" word"') as StringLiteral).value,
          'a "quoted" word');
    });

    test('numbers keep their text', () {
      expect((expr('42') as NumericLiteral).text, '42');
      expect((expr('42') as NumericLiteral).isInteger, isTrue);
      expect((expr('-1.50') as NumericLiteral).text, '-1.50');
      expect((expr('-1.50') as NumericLiteral).isInteger, isFalse);
    });

    test('booleans', () {
      expect((expr('true') as BooleanLiteral).value, isTrue);
      expect((expr('false') as BooleanLiteral).value, isFalse);
    });

    test('references, plain and dotted', () {
      expect((expr('Cascade') as Reference).name, 'Cascade');
      expect((expr('address.street') as Reference).name, 'address.street');
    });

    test('function calls with and without arguments', () {
      final now = expr('now()') as FunctionCall;
      expect(now.name, 'now');
      expect(now.arguments, isEmpty);

      final generated =
          expr('dbgenerated("(gen_random_uuid())::text")') as FunctionCall;
      expect(generated.name, 'dbgenerated');
      expect((generated.firstPositional!.value as StringLiteral).value,
          '(gen_random_uuid())::text');

      final sequence =
          expr('sequence(start: 10, increment: 5)') as FunctionCall;
      expect(
          sequence.arguments.map((a) => a.name!.name), ['start', 'increment']);
      expect(sequence.named('start')!.value, isA<NumericLiteral>());
    });

    test('arrays, including empty and nested', () {
      expect((expr('[]') as ArrayExpression).elements, isEmpty);
      final array = expr('["a", 1, true, B, [c]]') as ArrayExpression;
      expect(array.elements.map((e) => e.runtimeType), [
        StringLiteral,
        NumericLiteral,
        BooleanLiteral,
        Reference,
        ArrayExpression,
      ]);
    });

    test('a field reference with options is a function call', () {
      final array = expr('[a, b(sort: Desc, length: 10)]') as ArrayExpression;
      final b = array.elements.last as FunctionCall;
      expect(b.name, 'b');
      expect((b.named('sort')!.value as Reference).name, 'Desc');
    });
  });

  group('configuration blocks', () {
    test('key = value lines', () {
      final block = parseClean('''
generator client {
  provider        = "prisma-client-js"
  previewFeatures = ["relationJoins", "views"]
  binaryTargets   = ["native", "linux-musl-openssl-3.0.x"]
  output          = "../generated"
}
''').configBlocks.single;

      expect(block.properties.map((p) => p.name.name),
          ['provider', 'previewFeatures', 'binaryTargets', 'output']);
      final preview = block.properties[1].value as ArrayExpression;
      expect(preview.elements.map((e) => (e as StringLiteral).value),
          ['relationJoins', 'views']);
    });

    test('env("...") is a function call', () {
      final block = parseClean('''
datasource db {
  provider = "postgresql"
  url      = env("DATABASE_URL")
}
''').configBlocks.single;
      final url = block.properties.last.value as FunctionCall;
      expect(url.name, 'env');
    });
  });

  group('comments and documentation', () {
    test('/// lines directly above are attached, joined by newlines', () {
      final ast = parseClean('''
/// A person.
/// Second line.
model User {
  /// The key.
  id Int @id
}
''');
      expect(ast.models.single.documentation, 'A person.\nSecond line.');
      expect(ast.models.single.fields.single.documentation, 'The key.');
    });

    test('a blank line detaches documentation', () {
      final ast = parseClean('''
/// Not about the model.

model User {
  /// Not about the field.

  id Int @id
}
''');
      expect(ast.models.single.documentation, isNull);
      expect(ast.models.single.fields.single.documentation, isNull);
    });

    test('a trailing /// documents the field on its line', () {
      expect(field('id Int @id /// the key').documentation, 'the key');
    });

    test('// comments are not documentation', () {
      final ast = parseClean('''
// just a note
model User {
  // another note
  id Int @id // trailing note
}
''');
      expect(ast.models.single.documentation, isNull);
      expect(ast.models.single.fields.single.documentation, isNull);
    });

    test('a // line between documentation and declaration keeps the docs', () {
      final ast = parseClean('''
/// Documented.
// implementation note
model User {
  id Int @id
}
''');
      expect(ast.models.single.documentation, 'Documented.');
    });

    test('enum values and enums carry documentation', () {
      final declaration = parseClean('''
/// Roles.
enum Role {
  /// Ordinary.
  USER
  ADMIN /// Can do anything.
}
''').enums.single;
      expect(declaration.documentation, 'Roles.');
      expect(declaration.values.first.documentation, 'Ordinary.');
      expect(declaration.values.last.documentation, 'Can do anything.');
    });

    test('comments with braces, quotes and @@ do not disturb parsing', () {
      final ast = parseClean('''
model User {
  id   Int    @id // { not a block
  name String // } "unterminated
  // @@map("ignored")
  bio  String? /* inline { block } */ @map("biography")
}

model Next {
  id Int @id
}
''');
      expect(ast.models.map((m) => m.name.name), ['User', 'Next']);
      expect(ast.models.first.fields.map((f) => f.name.name),
          ['id', 'name', 'bio']);
      expect(ast.models.first.attributes, isEmpty);
      expect(ast.models.first.fields.last.attributes.single.name, 'map');
    });

    test('a commented-out field is not a field', () {
      final model = parseClean('''
model User {
  id Int @id
  // legacy String
}
''').models.single;
      expect(model.fields, hasLength(1));
    });
  });

  group('enums', () {
    test('values with @map and a block @@map', () {
      final declaration = parseClean('''
enum Status {
  ACTIVE   @map("active")
  INACTIVE

  @@map("status_enum")
}
''').enums.single;

      expect(
          declaration.values.map((v) => v.name.name), ['ACTIVE', 'INACTIVE']);
      expect(declaration.values.first.attributes.single.name, 'map');
      expect(declaration.attributes.single.name, 'map');
      expect(declaration.attributes.single.isBlockAttribute, isTrue);
    });
  });

  group('line endings and layout', () {
    test(r'\r\n line endings', () {
      final ast =
          parseClean('model M {\r\n  id Int @id\r\n  n  String\r\n}\r\n');
      expect(ast.models.single.fields, hasLength(2));
    });

    test('no trailing newline', () {
      expect(parseClean('model M {\n  id Int @id\n}').models, hasLength(1));
    });

    test('a field on the same line as the closing brace', () {
      expect(parseClean('model M { id Int @id }').models.single.fields,
          hasLength(1));
    });

    test('tabs and odd spacing', () {
      final model =
          parseClean('model\tM\t{\n\tid\t\tInt\t@id\n\n\n\tname String\n}')
              .models
              .single;
      expect(model.fields.map((f) => f.name.name), ['id', 'name']);
    });
  });

  group('errors', () {
    test('diagnostics carry file, line and column', () {
      final result = parse('model User {\n  id\n}\n');
      final diagnostic = result.diagnostics.single;
      expect(diagnostic.code, DiagnosticCode.expectedType);
      expect(diagnostic.isError, isTrue);
      expect(diagnostic.span.display, 'test.prisma:2:3');
      expect('$diagnostic',
          startsWith('test.prisma:2:3: error: Field "id" has no type'));
      expect(diagnostic.toPrettyString(), contains('   2 |   id\n     |   ^^'));
    });

    test('a field without a type is reported, the next field still parses', () {
      final result = parse('model M {\n  broken\n  ok Int\n}\n');
      expect(
          result.diagnostics.map((d) => d.code), [DiagnosticCode.expectedType]);
      expect(result.ast.models.single.fields.single.name.name, 'ok');
    });

    test('a missing closing brace is reported at the opening brace', () {
      final result = parse('model User {\n  id Int @id\n');
      final diagnostic = result.diagnostics.single;
      expect(diagnostic.code, DiagnosticCode.unclosedBlock);
      expect(diagnostic.span.display, 'test.prisma:1:12');
      expect(result.ast.models.single.fields, hasLength(1));
    });

    test('a missing closing brace does not swallow the next block', () {
      final result = parse('''
model A {
  id Int @id

model B {
  id Int @id
}
''');
      expect(result.diagnostics.map((d) => d.code),
          [DiagnosticCode.unclosedBlock]);
      expect(result.ast.models.map((m) => m.name.name), ['A', 'B']);
      expect(result.ast.models.first.fields, hasLength(1));
    });

    test('a stray closing brace', () {
      expect(codes('}\nmodel M {\n  id Int\n}\n'),
          [DiagnosticCode.unexpectedToken]);
    });

    test('text that is not a block is reported once', () {
      final result = parse('hello world\nmodel M {\n  id Int\n}\n');
      expect(result.diagnostics.map((d) => d.code),
          [DiagnosticCode.unexpectedToken]);
      expect(result.ast.models, hasLength(1));
    });

    test('an unknown block keyword skips its body with one diagnostic', () {
      final result = parse('''
table Legacy {
  id Int
  other String
}

model M {
  id Int
}
''');
      expect(result.diagnostics, hasLength(1));
      expect(result.ast.models.single.name.name, 'M');
    });

    test('a block without a name', () {
      expect(codes('model {\n  id Int\n}\n'),
          contains(DiagnosticCode.expectedIdentifier));
    });

    test('a block without a body', () {
      expect(codes('model User\n'), [DiagnosticCode.unexpectedToken]);
    });

    test('an unclosed argument list stays within its line', () {
      final result = parse('model M {\n  a Int @default(1\n  b Int\n}\n');
      expect(result.diagnostics.map((d) => d.code),
          [DiagnosticCode.unclosedDelimiter]);
      expect(
          result.ast.models.single.fields.map((f) => f.name.name), ['a', 'b']);
    });

    test('an unclosed list', () {
      expect(codes('model M {\n  a Int\n  @@index([a\n}\n'),
          contains(DiagnosticCode.unclosedDelimiter));
    });

    test('a missing value in an argument list', () {
      final result = parse('model M {\n  a Int @default()\n  b Int @x(,)\n}\n');
      expect(result.diagnostics.map((d) => d.code),
          [DiagnosticCode.expectedExpression]);
      expect(result.ast.models.single.fields, hasLength(2));
    });

    test('a missing comma between arguments', () {
      expect(codes('model M {\n  a Int @x(1 2)\n}\n'),
          [DiagnosticCode.unexpectedToken]);
    });

    test('an attribute without a name', () {
      expect(codes('model M {\n  a Int @\n}\n'),
          [DiagnosticCode.expectedIdentifier]);
    });

    test('a dangling dot in an attribute name', () {
      expect(codes('model M {\n  a String @db.\n}\n'),
          [DiagnosticCode.expectedIdentifier]);
    });

    test('an optional list', () {
      final result = parse('model M {\n  a String[]?\n}\n');
      expect(result.diagnostics.single.code, DiagnosticCode.optionalList);
      expect(
          result.ast.models.single.fields.single.type.arity, FieldArity.list);
    });

    test('a list type without its closing bracket', () {
      expect(codes('model M {\n  a String[\n}\n'),
          [DiagnosticCode.unclosedDelimiter]);
    });

    test('legacy syntax: colon, bang and type aliases', () {
      expect(
          codes('model M {\n  a: String\n}\n'), [DiagnosticCode.legacySyntax]);
      expect(
          codes('model M {\n  a String!\n}\n'), [DiagnosticCode.legacySyntax]);
      expect(codes('type Id = String @id\n'), [DiagnosticCode.legacySyntax]);
    });

    test('two fields on one line', () {
      final result = parse('model M {\n  a Int b Int\n  c Int\n}\n');
      expect(result.diagnostics.map((d) => d.code),
          [DiagnosticCode.unexpectedToken]);
      expect(
          result.ast.models.single.fields.map((f) => f.name.name), ['a', 'c']);
    });

    test('a block attribute written on a field line', () {
      expect(codes('model M {\n  a Int @@id\n}\n'),
          [DiagnosticCode.unexpectedToken]);
    });

    test('a configuration line without "="', () {
      final result =
          parse('datasource db {\n  provider "postgresql"\n  url = "x"\n}\n');
      expect(result.diagnostics.map((d) => d.code),
          [DiagnosticCode.unexpectedToken]);
      expect(result.ast.configBlocks.single.properties.single.name.name, 'url');
    });

    test('a lexer error does not produce a second parser error', () {
      final result = parse('model M {\n  a Int # oops\n  b Int\n}\n');
      expect(result.diagnostics.map((d) => d.code),
          [DiagnosticCode.unexpectedCharacter]);
      expect(result.ast.models.single.fields, hasLength(2));
    });

    test('several independent errors are all reported', () {
      final result = parse('''
model A {
  first
  id Int @id
}

model B {
  second
  id Int @id
}
''');
      expect(result.diagnostics.map((d) => d.span.startLocation.line), [2, 7]);
      expect(result.ast.models, hasLength(2));
    });

    test('garbage input never throws', () {
      for (final text in [
        '{{{{',
        '}}}}',
        '@@@@',
        'model',
        'model M {',
        'model M { a',
        'model M { a Int @',
        'model M { a Int @x(',
        'model M { a Int @x([',
        'enum E { @@',
        'datasource db { a = ',
        '"',
        '/*',
        'model M {\n a Int @default("\n}',
        'model M { a Unsupported( }',
        'model M { a Unsupported("x" }',
        '((((]]]]',
        'model M {\n  @@index([a(sort: )])\n}',
      ]) {
        final result = parse(text);
        expect(result.hasErrors, isTrue, reason: 'input: $text');
      }
    });
  });
}
