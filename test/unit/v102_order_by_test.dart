/// 1.0.2: `orderBy`, `select`, `include` and `cursor` are applied or refused,
/// never skipped.
library;

import 'package:prisma_flutter_connector/runtime_server.dart';
import 'package:prisma_flutter_connector/src/generator/cb_delegate_generator.dart';
import 'package:prisma_flutter_connector/src/generator/prisma_parser.dart';
import 'package:test/test.dart';

/// Stands in for a generated `PlantOrderByInput`: only `toJson` is known.
class _PlantOrder {
  final Map<String, dynamic> json;
  const _PlantOrder(this.json);
  Map<String, dynamic> toJson() => json;
}

SchemaRegistry _schema() => SchemaRegistry()
  ..registerModel(const ModelSchema(
    name: 'Nursery',
    tableName: 'Nursery',
    fields: {
      'id': FieldInfo(name: 'id', columnName: 'id', type: 'String', isId: true),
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
      'name': FieldInfo(name: 'name', columnName: 'name', type: 'String'),
      'stock': FieldInfo(name: 'stock', columnName: 'stock_count', type: 'int'),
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
  SqlCompiler compiler([String provider = 'postgresql']) =>
      SqlCompiler(provider: provider, schema: _schema());

  JsonQueryBuilder find([String model = 'Plant']) =>
      JsonQueryBuilder().model(model).action(QueryAction.findMany);

  String orderOf(Object? orderBy, {String provider = 'postgresql'}) {
    final sql = compiler(provider).compile(find().orderBy(orderBy).build()).sql;
    final parts = sql.split(' ORDER BY ');
    return parts.length == 1 ? '' : parts.last;
  }

  final refused = throwsA(isA<InvalidFieldValueException>());

  group('orderBy', () {
    test('a list may mix typed inputs and maps', () {
      expect(
        orderOf(const [
          _PlantOrder({'stock': 'desc', 'id': null}),
          {
            'name': {'sort': 'asc', 'nulls': 'last'}
          },
          _PlantOrder({'id': 'asc'}),
        ]),
        '"stock_count" DESC, "name" ASC NULLS LAST, "id" ASC',
      );
    });

    test('null, an empty list and an input with nothing set mean no order', () {
      for (final none in [
        null,
        const <Object>[],
        const <String, dynamic>{},
        const _PlantOrder({}),
        const [
          _PlantOrder({'name': null})
        ],
      ]) {
        expect(orderOf(none), '', reason: '$none');
      }
    });

    for (final provider in ['postgresql', 'supabase', 'sqlite', 'mysql']) {
      test('anything else is refused on $provider', () {
        for (final bad in [
          'name',
          1,
          DateTime(2026),
          const ['name'],
          const [null],
          const [
            [
              {'name': 'asc'}
            ]
          ],
          const {1: 'asc'},
          const {
            'name': {'sort': 'asc', 'null': 'last'}
          },
          const {
            'nursery': {'id': 'desc'}
          },
        ]) {
          expect(() => orderOf(bad, provider: provider), refused,
              reason: '$bad');
        }
      });
    }

    test('the error says what is accepted', () {
      expect(
          () => orderOf('name'),
          throwsA(predicate((e) =>
              '$e'.contains('type String') && '$e'.contains('OrderByInput'))));
    });

    test('SQLite refuses a field the model does not have', () {
      String order(String field) =>
          orderOf({field: 'asc'}, provider: 'sqlite').split(' ').first;
      expect(() => order('nmae'), refused);
      expect(order('stock'), '"stock_count"');
      expect(order('STOCK_COUNT'), '"STOCK_COUNT"');
      expect(order('rowid'), '"rowid"');
    });

    test('groupBy on SQLite sorts by what it selects, and by nothing else', () {
      SqlQuery group(String field) =>
          compiler('sqlite').compile(JsonQueryBuilder()
              .model('Plant')
              .action(QueryAction.groupBy)
              .groupByFields(['name']).aggregation({
            '_sum': {'stock': true}
          }).orderBy({field: 'desc'}).build());
      expect(group('_sum_stock').sql, endsWith('ORDER BY "_sum_stock" DESC'));
      expect(() => group('_count'), refused);
    });

    test('generated finders pass every orderBy on', () {
      final schema = PrismaParser().parse('''
model Plant {
  id   String @id
  name String
}
''');
      final code =
          CbDelegateGenerator(schema).generateDelegate(schema.models.single);
      expect(code, isNot(contains('_orderByToJson')));
      expect(code, isNot(contains('orderBy is ')));
      expect(
          RegExp(r'if \(orderBy != null\)\s*(\{\s*)?queryBuilder\.orderBy\(orderBy\)')
              .allMatches(code),
          hasLength(5));
    });
  });

  group('include', () {
    SqlQuery include(Map<String, dynamic> value) =>
        compiler().compile(find('Nursery').include(value).build());

    for (final option in ['orderBy', 'take', 'skip', 'cursor', 'distinct']) {
      test('$option on a relation is refused', () {
        expect(
            () => include({
                  'plants': {option: 1}
                }),
            throwsA(isA<UnsupportedError>()
                .having((e) => e.message, 'message', contains('`$option`'))));
      });
    }

    test('an unknown relation is refused at every level', () {
      expect(() => include({'plnats': true}), throwsArgumentError);
      expect(
          () => include({
                'plants': {
                  'include': {'nurse': true}
                }
              }),
          throwsArgumentError);
    });

    test('any include on an unregistered model is refused', () {
      expect(
          () => SqlCompiler(provider: 'postgresql', schema: SchemaRegistry())
              .compile(find('Nursery').include({'plants': true}).build()),
          throwsArgumentError);
      expect(
          () => SqlCompiler(provider: 'postgresql').compile(
              find('UnregisteredNursery').include({'plants': true}).build()),
          throwsArgumentError);
    });

    test('a value that is not true, false or a map is refused', () {
      expect(() => include({'plants': 'yes'}), throwsArgumentError);
      expect(
          () => include({
                'plants': {
                  'select': ['id']
                }
              }),
          throwsArgumentError);
      expect(
          () => include({
                'plants': {
                  'include': {'nursery': 'yes'}
                }
              }),
          throwsArgumentError);
    });

    test('false leaves a relation out at every level', () {
      expect(include({'plants': false}).sql, isNot(contains('JOIN')));
      final nested = include({
        'plants': {
          'include': {'nursery': false}
        }
      }).sql;
      expect('JOIN'.allMatches(nested), hasLength(1));
    });
  });

  test('a select value that is not true or false is refused', () {
    expect(
        () => find().select({
              'nursery': {'select': <String, dynamic>{}}
            }).build(),
        throwsArgumentError);
  });

  test('a cursor that is not a map is refused', () {
    const query = JsonQuery(
      modelName: 'Plant',
      action: 'findMany',
      args: JsonQueryArgs(arguments: {'cursor': 'p1'}),
    );
    expect(() => compiler().compile(query), throwsArgumentError);
  });
}
