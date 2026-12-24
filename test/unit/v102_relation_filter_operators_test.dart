/// 1.0.2: every operator set on a relation filter is applied, joined by AND.
library;

import 'package:prisma_flutter_connector/runtime_server.dart';
import 'package:prisma_flutter_connector/src/generator/cb_filter_types_generator.dart';
import 'package:prisma_flutter_connector/src/generator/prisma_parser.dart';
import 'package:test/test.dart';

const _id = FieldInfo(name: 'id', columnName: 'id', type: 'String', isId: true);

SchemaRegistry _schema() => SchemaRegistry()
  ..registerModel(const ModelSchema(
    name: 'Nursery',
    tableName: 'Nursery',
    fields: {
      'id': _id,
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
      'id': _id,
      'species':
          FieldInfo(name: 'species', columnName: 'species', type: 'String'),
    },
    relations: {
      'nursery': RelationInfo(
        name: 'nursery',
        type: RelationType.manyToOne,
        targetModel: 'Nursery',
        foreignKey: 'nurseryId',
        references: ['id'],
      ),
      'cuttings': RelationInfo(
        name: 'cuttings',
        type: RelationType.oneToMany,
        targetModel: 'Plant',
        foreignKey: 'motherId',
        references: ['id'],
      ),
      'tags': RelationInfo(
        name: 'tags',
        type: RelationType.manyToMany,
        targetModel: 'Tag',
        foreignKey: '',
        references: ['id'],
        joinTable: '_PlantToTag',
        joinColumn: 'A',
        inverseJoinColumn: 'B',
      ),
    },
  ))
  ..registerModel(const ModelSchema(
    name: 'Tag',
    tableName: 'Tag',
    fields: {'id': _id},
  ));

void main() {
  final compiler = SqlCompiler(provider: 'postgresql', schema: _schema());

  SqlQuery compile(
    String model,
    Map<String, dynamic> where, {
    QueryAction action = QueryAction.deleteMany,
    SqlCompiler? using,
  }) {
    final builder = JsonQueryBuilder().model(model).action(action).where(where);
    if (action == QueryAction.updateMany) builder.data({'name': 'x'});
    if (action == QueryAction.aggregate) builder.aggregation({'_count': true});
    if (action == QueryAction.groupBy) builder.groupByFields(['name']);
    return (using ?? compiler).compile(builder.build());
  }

  String plants(String placeholder, {bool not = false}) =>
      '(SELECT 1 FROM "Plant" AS sub_plants WHERE '
      'sub_plants."nurseryId" = "Nursery"."id" AND '
      '${not ? 'NOT ("species" = $placeholder)' : '"species" = $placeholder'})';

  const listFilter = {
    'some': {'species': 'orchid'},
    'every': {'species': 'fern'},
    'none': {'species': 'moss'},
  };

  test('some, every and none are joined by AND, each with its value', () {
    final query = compile('Nursery', {'plants': listFilter, 'name': 'North'});
    expect(
      query.sql,
      'DELETE FROM "Nursery" WHERE EXISTS ${plants(r'$1')} AND '
      'NOT EXISTS ${plants(r'$2', not: true)} AND '
      'NOT EXISTS ${plants(r'$3')} AND "name" = \$4',
    );
    expect(query.args, ['orchid', 'fern', 'moss', 'North']);
  });

  for (final provider in ['postgresql', 'supabase', 'sqlite', 'mysql']) {
    for (final action in [
      QueryAction.deleteMany,
      QueryAction.updateMany,
      QueryAction.findMany,
      QueryAction.findFirst,
      QueryAction.count,
      QueryAction.aggregate,
      QueryAction.groupBy,
    ]) {
      test('${action.value} applies every operator ($provider)', () {
        final query = compile(
          'Nursery',
          {'plants': listFilter},
          action: action,
          using: SqlCompiler(provider: provider, schema: _schema()),
        );
        expect('EXISTS ('.allMatches(query.sql), hasLength(3));
        expect(query.args.where((a) => a != 'x'), ['orchid', 'fern', 'moss']);
      });
    }
  }

  test('is and isNot are joined by AND, a null target included', () {
    final both = compile('Plant', {
      'nursery': {
        'is': {'name': 'North'},
        'isNot': {'id': 'n9'},
      }
    });
    expect('EXISTS ('.allMatches(both.sql), hasLength(2));
    expect(both.sql, contains(' AND NOT EXISTS ('));
    expect(both.args, ['North', 'n9']);

    final nullTarget = compile('Plant', {
      'nursery': {
        'is': {'name': 'North'},
        'isNot': null,
      }
    });
    expect(' AND EXISTS ('.allMatches(nullTarget.sql), hasLength(1));
    expect(nullTarget.args, ['North']);
  });

  final nested = <String, Map<String, dynamic>>{
    'AND': {
      'AND': [
        {'plants': listFilter}
      ]
    },
    'OR': {
      'OR': [
        {'plants': listFilter}
      ]
    },
    'NOT': {
      'NOT': {'plants': listFilter}
    },
    'another relation filter': {
      'plants': {
        'some': {
          'nursery': {
            'is': {'plants': listFilter}
          }
        }
      }
    },
  };
  for (final MapEntry(key: name, value: where) in nested.entries) {
    test('all operators are applied inside $name', () {
      expect(compile('Nursery', where).args, ['orchid', 'fern', 'moss']);
    });
  }

  test('all operators are applied at the end of a relationPath', () {
    final query = compile(
      'Plant',
      FilterOperators.relationPath('nursery', {'plants': listFilter}),
      action: QueryAction.findMany,
    );
    expect(query.args, ['orchid', 'fern', 'moss']);
  });

  test('many-to-many relations combine their operators', () {
    final query = compile('Plant', {
      'tags': {
        'some': {'id': 't1'},
        'none': {'id': 't2'},
      }
    });
    expect('INNER JOIN "Tag"'.allMatches(query.sql), hasLength(2));
    expect(query.args, ['t1', 't2']);
  });

  test('a relation nested in itself refers to the row one level up', () {
    final sql = compile('Plant', {
      'cuttings': {
        'none': {
          'cuttings': {'some': <String, dynamic>{}}
        }
      }
    }).sql;
    expect(
      sql,
      'DELETE FROM "Plant" WHERE NOT EXISTS (SELECT 1 FROM "Plant" AS '
      'sub_cuttings WHERE sub_cuttings."motherId" = "Plant"."id" AND '
      'EXISTS (SELECT 1 FROM "Plant" AS sub_cuttings_ WHERE '
      'sub_cuttings_."motherId" = sub_cuttings."id"))',
    );
  });

  test('a null operator is refused beside one that is set', () {
    for (final value in [
      {'some': <String, dynamic>{}, 'none': null},
      {'none': null, 'some': <String, dynamic>{}},
    ]) {
      expect(
        () => compile('Nursery', {'plants': value}),
        throwsA(isA<EmptyFilterException>()
            .having((e) => e.field, 'field', 'plants.none')),
      );
    }
  });

  group('a part of a filter that would be ignored is refused:', () {
    test('a key beside a relation operator', () {
      expect(
        () => compile('Nursery', {
          'plants': {
            'some': <String, dynamic>{},
            'species': 'orchid',
          }
        }),
        throwsA(isA<ArgumentError>()
            .having((e) => '$e', 'message', contains('"species"'))),
      );
    });

    test('an operator beside `equals` in a computed field', () {
      JsonQuery query(Map<String, dynamic> filter) => JsonQueryBuilder()
              .model('Nursery')
              .action(QueryAction.findMany)
              .computed({
            'stock': ComputedField.count(from: 'Plant', where: {'size': filter})
          }).build();

      expect(() => compiler.compile(query({'equals': 1, 'not': 2})),
          throwsA(isA<EmptyFilterException>()));
      expect(
          compiler.compile(query({'equals': 'S', 'mode': 'insensitive'})).args,
          ['S']);
    });

    test('a key beside `value` and `mode` of a pattern operator', () {
      for (final operator in ['contains', 'startsWith', 'endsWith']) {
        expect(
          () => compile('Plant', {
            'species': {
              operator: {'value': 'a', 'mode': 'insensitive', 'not': 'b'}
            }
          }),
          throwsArgumentError,
          reason: operator,
        );
      }
    });

    test('a JSON `path` that is not a list', () {
      for (final path in ['care.light', null]) {
        expect(
          () => compile('Plant', {
            'attributes': {'path': path, 'string_contains': 'shade'}
          }),
          throwsArgumentError,
          reason: '$path',
        );
      }
    });

    test('a `where` on an included relation', () {
      JsonQuery query(Map<String, dynamic> include) => JsonQueryBuilder()
          .model('Nursery')
          .action(QueryAction.findMany)
          .include(include)
          .build();

      const filter = {
        'where': {'species': 'orchid'}
      };
      expect(() => compiler.compile(query({'plants': filter})),
          throwsUnsupportedError);
      expect(
          () => compiler.compile(query({
                'plants': {
                  'include': {'cuttings': filter}
                }
              })),
          throwsUnsupportedError);
    });

    test('`having` on groupBy', () {
      expect(
        () => compiler.compile(const JsonQuery(
          modelName: 'Nursery',
          action: 'groupBy',
          args: JsonQueryArgs(arguments: {
            'by': ['name'],
            'having': {'name': 'North'},
          }),
        )),
        throwsUnsupportedError,
      );
    });
  });

  test('JsonFilter writes the operator names the compiler reads', () {
    final code = CbFilterTypesGenerator(
            PrismaParser().parse('model Plant { id String @id }'))
        .generate()
        .replaceAll(RegExp(r'\s+'), ' ');
    for (final (field, key) in [
      ('stringContains', 'string_contains'),
      ('stringStartsWith', 'string_starts_with'),
      ('stringEndsWith', 'string_ends_with'),
      ('arrayContains', 'array_contains'),
    ]) {
      expect(code, contains("if ($field != null) '$key': $field"));
    }
  });
}
