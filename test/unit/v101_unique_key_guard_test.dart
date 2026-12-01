/// 1.0.1: unique-keyed operations must never run without a predicate.
///
/// Before this release `update` / `delete` with an empty unique key compiled
/// to `UPDATE t SET ...` / `DELETE FROM t` with no `WHERE` clause.
library;

import 'package:prisma_flutter_connector/src/generator/cb_delegate_generator.dart';
import 'package:prisma_flutter_connector/src/generator/prisma_parser.dart';
import 'package:prisma_flutter_connector/src/runtime/adapters/types.dart';
import 'package:prisma_flutter_connector/src/runtime/errors/prisma_exceptions.dart';
import 'package:prisma_flutter_connector/src/runtime/query/json_protocol.dart';
import 'package:prisma_flutter_connector/src/runtime/query/query_executor.dart';
import 'package:prisma_flutter_connector/src/runtime/query/sql_compiler.dart';
import 'package:test/test.dart';

/// Records every statement that reaches the driver.
class _RecordingAdapter implements SqlDriverAdapter {
  final List<SqlQuery> executed = [];

  @override
  String get provider => 'postgresql';

  @override
  String get adapterName => 'recording';

  @override
  Future<SqlResultSet> queryRaw(SqlQuery query) async {
    executed.add(query);
    return const SqlResultSet(columnNames: [], columnTypes: [], rows: []);
  }

  @override
  Future<int> executeRaw(SqlQuery query) async {
    executed.add(query);
    return 0;
  }

  @override
  Future<void> executeScript(String script) async {}

  @override
  Future<Transaction> startTransaction([IsolationLevel? isolationLevel]) =>
      throw UnimplementedError();

  @override
  ConnectionInfo? getConnectionInfo() => null;

  @override
  Future<void> dispose() async {}
}

/// Collapse whitespace and drop the formatter's argument-list layout
/// (`( a, [ b, ])` -> `(a, [b])`) so assertions do not depend on wrapping.
String _flatten(String code) => code
    .replaceAll(RegExp(r'\s+'), ' ')
    .replaceAll('( ', '(')
    .replaceAll('[ ', '[')
    .replaceAll(', )', ')')
    .replaceAll(', ]', ']');

void main() {
  final throwsInvalidKey = throwsA(isA<InvalidWhereUniqueException>());

  JsonQuery query(
    QueryAction action, {
    Map<String, dynamic>? where,
    Map<String, dynamic>? data,
  }) {
    final builder = JsonQueryBuilder().model('User').action(action);
    if (where != null) builder.where(where);
    if (data != null) builder.data(data);
    return builder.build();
  }

  for (final provider in ['postgresql', 'sqlite', 'mysql']) {
    group('SqlCompiler ($provider) refuses an empty unique key', () {
      final compiler = SqlCompiler(provider: provider);

      test('update without where', () {
        expect(
          () => compiler
              .compile(query(QueryAction.update, data: {'status': 'inactive'})),
          throwsInvalidKey,
        );
      });

      test('update with an empty where map', () {
        expect(
          () => compiler.compile(query(QueryAction.update,
              where: {}, data: {'status': 'inactive'})),
          throwsInvalidKey,
        );
      });

      test('delete without where', () {
        expect(
          () => compiler.compile(query(QueryAction.delete)),
          throwsInvalidKey,
        );
      });

      test('delete with an empty where map', () {
        expect(
          () => compiler.compile(query(QueryAction.delete, where: {})),
          throwsInvalidKey,
        );
      });

      test('upsert without where', () {
        expect(
          () => compiler.compile(query(QueryAction.upsert, data: {
            'create': {'email': 'a@b.c'},
            'update': {'name': 'A'},
          })),
          throwsInvalidKey,
        );
      });

      test('findUnique without where', () {
        expect(
          () => compiler.compile(query(QueryAction.findUnique)),
          throwsInvalidKey,
        );
        expect(
          () => compiler.compile(query(QueryAction.findUnique, where: {})),
          throwsInvalidKey,
        );
      });

      test('a key keeps working', () {
        final update = compiler.compile(query(QueryAction.update,
            where: {'id': 'u1'}, data: {'status': 'inactive'}));
        expect(
          update.sql,
          anyOf(contains('WHERE "id" = '), contains('WHERE `id` = ')),
        );

        final delete =
            compiler.compile(query(QueryAction.delete, where: {'id': 'u1'}));
        expect(delete.sql, contains('WHERE'));

        final find = compiler
            .compile(query(QueryAction.findUnique, where: {'id': 'u1'}));
        expect(find.sql, contains('WHERE'));
      });

      test('updateMany and deleteMany may still omit the predicate', () {
        final updateMany = compiler.compile(
            query(QueryAction.updateMany, data: {'status': 'inactive'}));
        expect(updateMany.sql, isNot(contains('WHERE')));
        expect(updateMany.sql, startsWith('UPDATE '));

        final deleteMany = compiler.compile(query(QueryAction.deleteMany));
        expect(deleteMany.sql, isNot(contains('WHERE')));
        expect(deleteMany.sql, startsWith('DELETE FROM '));
      });

      test('findFirst without where is still allowed', () {
        final find = compiler.compile(query(QueryAction.findFirst));
        expect(find.sql, isNot(contains('WHERE')));
      });
    });
  }

  group('InvalidWhereUniqueException', () {
    test('is a typed PrismaException carrying model and operation', () {
      final compiler = SqlCompiler(provider: 'postgresql');
      try {
        compiler.compile(query(QueryAction.delete));
        fail('expected InvalidWhereUniqueException');
      } on InvalidWhereUniqueException catch (e) {
        expect(e, isA<PrismaException>());
        expect(e, isA<RequiredFieldException>());
        expect(e.model, 'User');
        expect(e.operation, 'delete');
        expect(e.field, 'where');
        expect(e.code, 'P2012');
        expect(e.message, contains('User.delete'));
        expect(e.message, contains('deleteMany'));
      }
    });
  });

  group('QueryExecutor sends nothing to the driver for an empty key', () {
    late _RecordingAdapter adapter;
    late QueryExecutor executor;

    setUp(() {
      adapter = _RecordingAdapter();
      executor = QueryExecutor(adapter: adapter);
    });

    test('executeMutation(update)', () async {
      await expectLater(
        executor.executeMutation(
            query(QueryAction.update, data: {'status': 'inactive'})),
        throwsInvalidKey,
      );
      expect(adapter.executed, isEmpty);
    });

    test('executeMutation(delete)', () async {
      await expectLater(
        executor.executeMutation(query(QueryAction.delete, where: {})),
        throwsInvalidKey,
      );
      expect(adapter.executed, isEmpty);
    });

    test('executeMutationAsMap(update)', () async {
      await expectLater(
        executor.executeMutationAsMap(
            query(QueryAction.update, where: {}, data: {'name': 'x'})),
        throwsInvalidKey,
      );
      expect(adapter.executed, isEmpty);
    });

    test('executeQueryAsSingleMap(findUnique)', () async {
      await expectLater(
        executor.executeQueryAsSingleMap(query(QueryAction.findUnique)),
        throwsInvalidKey,
      );
      expect(adapter.executed, isEmpty);
    });
  });

  group('Generated delegates validate the key before building the query', () {
    const schema = '''
datasource db {
  provider = "postgresql"
}

model User {
  id    String @id @default(uuid())
  email String @unique
  name  String?
}
''';

    late String code;

    setUpAll(() {
      final parsed = PrismaParser().parse(schema);
      code = _flatten(CbDelegateGenerator(parsed, serverMode: true)
          .generateDelegate(parsed.models.single));
    });

    test('_whereUniqueToJson throws InvalidWhereUniqueException when empty',
        () {
      expect(
        code,
        contains('Map<String, dynamic> _whereUniqueToJson('
            'UserWhereUniqueInput where, [String? operation])'),
      );
      expect(code, contains('if (operation != null && json.isEmpty) {'));
      expect(
        code,
        contains('throw InvalidWhereUniqueException.emptyKey('
            "operation: operation, model: 'User');"),
      );
    });

    test('findUnique, update, upsert and delete name their operation', () {
      expect(code, contains(".where(_whereUniqueToJson(where, 'findUnique'))"));
      expect(code, contains(".where(_whereUniqueToJson(where, 'update'))"));
      expect(code, contains(".where(_whereUniqueToJson(where, 'upsert'))"));
      expect(code, contains("_whereUniqueToJson(where, 'delete')"));
    });

    test('delete validates the key before it reads the row', () {
      final validate = code.indexOf("_whereUniqueToJson(where, 'delete')");
      final read = code.indexOf(
          'final existing = await findUniqueOrThrow(where: where);', validate);
      expect(validate, isNonNegative);
      expect(read, greaterThan(validate));
    });

    test('a cursor keeps its lenient conversion', () {
      expect(code, contains('queryBuilder.cursor(_whereUniqueToJson(cursor))'));
    });
  });
}
