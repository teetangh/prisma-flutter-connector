/// 1.0.2: a filter that compiles to no condition is refused.
library;

import 'package:prisma_flutter_connector/runtime_server.dart';
import 'package:prisma_flutter_connector/src/generator/cb_delegate_generator.dart';
import 'package:prisma_flutter_connector/src/generator/prisma_parser.dart';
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

SchemaRegistry _schema() => SchemaRegistry()
  ..registerModel(const ModelSchema(
    name: 'Nursery',
    tableName: 'Nursery',
    fields: {
      'id': FieldInfo(name: 'id', columnName: 'id', type: 'String', isId: true),
      'name': FieldInfo(name: 'name', columnName: 'name', type: 'String'),
    },
    relations: {
      'plants': RelationInfo(
        name: 'plants',
        type: RelationType.oneToMany,
        targetModel: 'Plant',
        foreignKey: 'nurseryId',
        references: ['id'],
      ),
    },
  ))
  ..registerModel(const ModelSchema(
    name: 'Plant',
    tableName: 'Plant',
    fields: {
      'id': FieldInfo(name: 'id', columnName: 'id', type: 'String', isId: true),
      'nurseryId':
          FieldInfo(name: 'nurseryId', columnName: 'nurseryId', type: 'String'),
    },
    relations: {
      'nursery': RelationInfo(
        name: 'nursery',
        type: RelationType.manyToOne,
        targetModel: 'Nursery',
        foreignKey: 'nurseryId',
        references: ['id'],
      ),
    },
  ));

void main() {
  Matcher refuses(String field) => throwsA(
        isA<EmptyFilterException>().having((e) => e.field, 'field', field),
      );

  JsonQuery query(
    QueryAction action,
    Map<String, dynamic> where, {
    String model = 'Plant',
  }) {
    final builder = JsonQueryBuilder().model(model).action(action).where(where);
    if (action == QueryAction.updateMany) builder.data({'stock': 0});
    if (action == QueryAction.aggregate) builder.aggregation({'_count': true});
    if (action == QueryAction.groupBy) builder.groupByFields(['nurseryId']);
    return builder.build();
  }

  const none = <String, dynamic>{};

  for (final provider in ['postgresql', 'supabase', 'sqlite', 'mysql']) {
    group('SqlCompiler ($provider)', () {
      final compiler = SqlCompiler(provider: provider, schema: _schema());

      for (final action in [
        QueryAction.deleteMany,
        QueryAction.updateMany,
        QueryAction.findMany,
        QueryAction.findFirst,
        QueryAction.count,
        QueryAction.aggregate,
        QueryAction.groupBy,
      ]) {
        test('${action.value} refuses a filter with no value', () {
          expect(() => compiler.compile(query(action, {'nurseryId': none})),
              refuses('nurseryId'));
          expect(
              () => compiler
                  .compile(query(action, {'id': 'p1', 'nurseryId': none})),
              refuses('nurseryId'));
        });

        test('${action.value} with an empty where still means every row', () {
          final sql = compiler.compile(query(action, none)).sql;
          expect(sql, isNot(contains('WHERE')));
        });
      }

      final refused = <String, (Map<String, dynamic>, String)>{
        'mode alone': (
          {
            'nurseryId': {'mode': 'insensitive'}
          },
          'nurseryId'
        ),
        'a null hasEvery': (
          {
            'tags': {'hasEvery': null}
          },
          'tags'
        ),
        'an empty AND': ({'AND': <dynamic>[]}, 'AND'),
        'an empty OR': ({'OR': <dynamic>[]}, 'OR'),
        'an AND entry with no filters': (
          {
            'AND': [
              {'id': 'p1'},
              none
            ]
          },
          'AND'
        ),
        'an OR entry with no filters': (
          {
            'OR': [
              {'id': 'p1'},
              none
            ]
          },
          'OR'
        ),
        'a NOT with no filters': ({'NOT': none}, 'NOT'),
        'a valueless filter in AND, OR and NOT': (
          {
            'AND': [
              {
                'OR': [
                  {
                    'NOT': {'nurseryId': none}
                  }
                ]
              }
            ]
          },
          'nurseryId'
        ),
        'a relation filter without an operator': ({'nursery': none}, 'nursery'),
        'a valueless filter inside a relation filter': (
          {
            'nursery': {
              'is': {'name': none}
            }
          },
          'name'
        ),
        'a relation path that does not exist': (
          FilterOperators.relationPath('nursery.owner', {'id': 'o1'}),
          'nursery.owner'
        ),
        'a valueless filter behind a relation path': (
          FilterOperators.relationPath('nursery', {'name': none}),
          'name'
        ),
      };
      for (final MapEntry(key: name, value: (where, field))
          in refused.entries) {
        test('refuses $name', () {
          expect(() => compiler.compile(query(QueryAction.deleteMany, where)),
              refuses(field));
        });
      }

      test('refuses a null target of some, every and none', () {
        for (final operator in ['some', 'every', 'none']) {
          expect(
              () => compiler.compile(query(
                  QueryAction.deleteMany,
                  {
                    'plants': {operator: null}
                  },
                  model: 'Nursery')),
              refuses('plants.$operator'));
        }
      });

      test('keeps the filters that need no value', () {
        String sql(Map<String, dynamic> where, [String model = 'Plant']) =>
            compiler
                .compile(query(QueryAction.deleteMany, where, model: model))
                .sql;
        expect(sql({'id': FilterOperators.isNull()}), contains('IS NULL'));
        expect(sql({'id': null}), contains(' = '));
        expect(sql({'id': FilterOperators.in_([])}), contains('(1=0)'));
        expect(sql({'id': FilterOperators.notIn([])}), contains('(1=1)'));
        expect(
            sql({
              'nursery': {'is': null}
            }),
            contains('NOT EXISTS'));
        expect(sql({'plants': FilterOperators.isNotEmpty()}, 'Nursery'),
            contains('WHERE EXISTS'));
        expect(sql({'plants': FilterOperators.isEmpty()}, 'Nursery'),
            contains('WHERE NOT EXISTS'));
      });
    });
  }

  test('a JSON path without an operator is refused', () {
    expect(
        () => SqlCompiler(provider: 'postgresql')
                .compile(query(QueryAction.deleteMany, {
              'notes': {
                'path': ['light']
              }
            })),
        refuses('notes'));
  });

  test('a computed field refuses a filter it cannot compile', () {
    SqlQuery compile(Map<String, dynamic> where) =>
        SqlCompiler(provider: 'postgresql').compile(JsonQueryBuilder()
            .model('Nursery')
            .action(QueryAction.findMany)
            .computed({
          'plantCount': ComputedField.count(from: 'Plant', where: where)
        }).build());

    expect(() => compile({'stock': none}), refuses('stock'));
    expect(() => compile({'stock': FilterOperators.gt(1)}), refuses('stock'));
    expect(compile({'nurseryId': const FieldRef('id'), 'stock': 1}).sql,
        contains('"nurseryId" = "t0"."id" AND "stock" = '));
  });

  test('nothing reaches the driver', () async {
    final adapter = _RecordingAdapter();
    final executor = QueryExecutor(adapter: adapter, schema: _schema());
    const where = {'nurseryId': none};
    await expectLater(
        executor.executeMutation(query(QueryAction.deleteMany, where)),
        refuses('nurseryId'));
    await expectLater(
        executor.executeMutation(query(QueryAction.updateMany, where)),
        refuses('nurseryId'));
    await expectLater(
        executor.executeQueryAsMaps(query(QueryAction.findMany, where)),
        refuses('nurseryId'));
    await expectLater(executor.executeCount(query(QueryAction.count, where)),
        refuses('nurseryId'));
    expect(adapter.executed, isEmpty);
  });

  test('EmptyFilterException names the filter and stays a PrismaException', () {
    final e = EmptyFilterException.forFilter('nurseryId', model: 'Plant');
    expect(e, isA<RequiredFieldException>());
    expect(e.model, 'Plant');
    expect(e.code, 'P2012');
    expect(e.toString(), contains('"nurseryId" on model "Plant"'));
  });

  test('generated delegates pass a filter with no value on', () {
    final parsed = PrismaParser().parse('''
model Plant {
  id        String @id
  nurseryId String
}
''');
    final code = CbDelegateGenerator(parsed, serverMode: true)
        .generateDelegate(parsed.models.single)
        .replaceAll(RegExp(r'\s+'), ' ');
    expect(
        code,
        contains('Map<String, dynamic> _whereToJson(PlantWhereInput where) '
            '{ return where.toJson(); }'));
  });
}
