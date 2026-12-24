/// 1.0.2: hand-written queries cannot silently lose a limit, reverse a null
/// check, or search for the text "null".
library;

import 'package:prisma_flutter_connector/runtime_server.dart';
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

void main() {
  const providers = ['postgresql', 'supabase', 'sqlite', 'mysql'];

  JsonQueryBuilder builder(QueryAction action) {
    final builder =
        JsonQueryBuilder().model('Plant').action(action).where({'stock': 0});
    if (action == QueryAction.update || action == QueryAction.updateMany) {
      builder.data({'species': 'fern'});
    }
    return builder;
  }

  final limits = <String, void Function(JsonQueryBuilder)>{
    'take': (b) => b.take(1),
    'skip': (b) => b.skip(1),
    'cursor': (b) => b.cursor({'id': 'p1'}),
    'distinct': (b) => b.distinct(),
  };

  group('an argument that would be ignored is refused:', () {
    Matcher refuses(String argument) => throwsA(isA<UnsupportedError>()
        .having((e) => e.message, 'message', contains('`$argument`')));

    for (final action in [
      QueryAction.deleteMany,
      QueryAction.updateMany,
      QueryAction.delete,
      QueryAction.update,
    ]) {
      final refused = {
        ...limits,
        'orderBy': (JsonQueryBuilder b) => b.orderBy({'id': 'asc'}),
      };
      for (final MapEntry(key: argument, value: set) in refused.entries) {
        test('$argument on ${action.value}', () {
          final query = builder(action);
          set(query);
          for (final provider in providers) {
            expect(() => SqlCompiler(provider: provider).compile(query.build()),
                refuses(argument));
          }
        });
      }
    }

    for (final MapEntry(key: argument, value: set) in limits.entries) {
      test('$argument on count', () {
        final query = builder(QueryAction.count);
        set(query);
        expect(() => SqlCompiler(provider: 'postgresql').compile(query.build()),
            refuses(argument));
      });
    }

    test('before any SQL is sent', () async {
      final adapter = _RecordingAdapter();
      final executor = QueryExecutor(adapter: adapter);
      final deletion = builder(QueryAction.deleteMany).take(1).build();
      final update = builder(QueryAction.updateMany).take(1).build();
      await expectLater(executor.executeMutation(deletion), refuses('take'));
      await expectLater(executor.executeMutation(update), refuses('take'));
      await expectLater(
          executor.executeMutationWithRelations(update), refuses('take'));
      await expectLater(
          executor.executeCount(builder(QueryAction.count).take(1).build()),
          refuses('take'));
      expect(adapter.executed, isEmpty);
    });
  });

  test('orderBy on count is accepted: it cannot change the number', () {
    final query = builder(QueryAction.count).orderBy({'id': 'asc'}).build();
    expect(SqlCompiler(provider: 'postgresql').compile(query).sql,
        r'SELECT COUNT(*) FROM "Plant" WHERE "stock" = $1');
  });

  test('an argument that is null or false is not set', () {
    const query = JsonQuery(
      modelName: 'Plant',
      action: 'deleteMany',
      args: JsonQueryArgs(arguments: {'take': null, 'distinct': false}),
    );
    expect(SqlCompiler(provider: 'postgresql').compile(query).sql,
        'DELETE FROM "Plant"');
  });

  /// Every place that compiles a filter, given the filter of one column.
  final places = <String, SqlQuery Function(Map<String, dynamic>)>{
    for (final provider in providers)
      'where on $provider': (filter) => SqlCompiler(provider: provider).compile(
          JsonQueryBuilder()
              .model('Plant')
              .action(QueryAction.deleteMany)
              .where({'species': filter}).build()),
    'where inside NOT': (filter) => SqlCompiler(provider: 'postgresql').compile(
            JsonQueryBuilder()
                .model('Plant')
                .action(QueryAction.deleteMany)
                .where({
          'NOT': {'species': filter}
        }).build()),
    'JSON filter': (filter) => SqlCompiler(provider: 'postgresql').compile(
            JsonQueryBuilder()
                .model('Plant')
                .action(QueryAction.deleteMany)
                .where({
          'species': {
            'path': ['light'],
            ...filter
          }
        }).build()),
    'computed field': (filter) => SqlCompiler(provider: 'postgresql').compile(
            JsonQueryBuilder()
                .model('Nursery')
                .action(QueryAction.findMany)
                .computed({
          'plantCount':
              ComputedField.count(from: 'Plant', where: {'species': filter})
        }).build()),
    'aggregate FILTER': (filter) => SqlCompiler(provider: 'postgresql').compile(
            JsonQueryBuilder()
                .model('Plant')
                .action(QueryAction.aggregate)
                .aggregation({
          '_countFiltered': [
            {
              'alias': 'n',
              'filter': {'species': filter}
            }
          ]
        }).build()),
  };

  for (final MapEntry(key: place, value: compile) in places.entries) {
    group('null checks, $place:', () {
      final isNull =
          matches(RegExp(r'species[^ ]*( #> \$1::text\[\]\))? IS NULL'));
      final isNotNull =
          matches(RegExp(r'species[^ ]*( #> \$1::text\[\]\))? IS NOT NULL'));

      test('true and false are opposites', () {
        expect(compile({'isNull': true}).sql, isNull);
        expect(compile({'isNull': false}).sql, isNotNull);
        expect(compile({'isNotNull': true}).sql, isNotNull);
        expect(compile({'isNotNull': false}).sql, isNull);
      });

      test('a null or non-boolean value is refused', () {
        for (final operator in ['isNull', 'isNotNull']) {
          expect(
              () => compile({operator: null}),
              throwsA(isA<EmptyFilterException>()
                  .having((e) => e.field, 'field', 'species')));
          for (final value in ['false', 0]) {
            expect(
                () => compile({operator: value}),
                throwsA(isA<InvalidFieldValueException>()
                    .having((e) => e.field, 'field', 'species')));
          }
        }
      });
    });
  }

  test('a null check in a computed field combines with equals', () {
    final compiled = places['computed field']!(
        {'equals': 'Oak', 'mode': 'insensitive', 'isNotNull': true});
    expect(
        compiled.sql,
        contains(r'LOWER("species") = LOWER($1) '
            'AND "species" IS NOT NULL'));
    expect(compiled.args, ['Oak']);
  });

  test('an aggregate filter after a null check keeps its parameter', () {
    final query = JsonQueryBuilder()
        .model('Plant')
        .action(QueryAction.aggregate)
        .where({'stock': 1}).aggregation({
      '_countFiltered': [
        {
          'alias': 'named',
          'filter': {
            'species': {'isNull': false}
          }
        },
        {
          'alias': 'oaks',
          'filter': {'species': 'oak'}
        },
      ]
    }).build();
    final compiled = SqlCompiler(provider: 'postgresql').compile(query);
    expect(compiled.sql, contains(r'(WHERE "species" = $2) AS "oaks"'));
    expect(compiled.args, [1, 'oak']);
  });

  group('a null operand is refused:', () {
    SqlQuery compile(Map<String, dynamic> filter) =>
        places['where on postgresql']!(filter);
    final refused = throwsA(
        isA<EmptyFilterException>().having((e) => e.field, 'field', 'species'));

    for (final operator in ['contains', 'startsWith', 'endsWith']) {
      test(operator, () {
        expect(() => compile({operator: null}), refused);
        expect(
            () => compile({
                  operator: {'value': null, 'mode': 'insensitive'}
                }),
            refused);
        expect(() => compile({operator: <String, dynamic>{}}), refused);
        // An empty string is a value: it matches every text.
        expect(compile({operator: ''}).args.single, matches(RegExp(r'^%+$')));
      });
    }

    for (final operator in [
      'string_contains',
      'string_starts_with',
      'string_ends_with',
    ]) {
      test('$operator of a JSON filter',
          () => expect(() => compile({operator: null}), refused));
    }

    test('hasSome and isEmpty of a list column', () {
      expect(() => compile({'hasSome': null}), refused);
      expect(() => compile({'isEmpty': null}), refused);
      expect(() => compile({'isEmpty': 'true'}),
          throwsA(isA<InvalidFieldValueException>()));
      expect(compile({'isEmpty': false}).sql, contains('> 0'));
    });
  });
}
