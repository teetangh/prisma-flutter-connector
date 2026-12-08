/// 1.0.1: `mode: 'insensitive'` beside the operators of a String filter applies
/// to every operator on PostgreSQL and Supabase, as it does in Prisma. It used
/// to reach `contains` / `startsWith` / `endsWith` only, and only through the
/// generated `StringFilter`; `equals` and the rest compared case-sensitively.
///
/// One deliberate difference from Prisma: an insensitive `equals` / `not`
/// matches its value literally and ignores only case. Prisma builds
/// `(NOT) ILIKE` for them, which makes `%` and `_` in the value wildcards.
library;

import 'package:prisma_flutter_connector/src/generator/cb_filter_types_generator.dart';
import 'package:prisma_flutter_connector/src/generator/prisma_parser.dart';
import 'package:prisma_flutter_connector/src/runtime/adapters/types.dart';
import 'package:prisma_flutter_connector/src/runtime/errors/prisma_exceptions.dart';
import 'package:prisma_flutter_connector/src/runtime/query/computed_field.dart';
import 'package:prisma_flutter_connector/src/runtime/query/json_protocol.dart';
import 'package:prisma_flutter_connector/src/runtime/query/sql_compiler.dart';
import 'package:prisma_flutter_connector/src/runtime/schema/schema_registry.dart';
import 'package:test/test.dart';

/// One operator of a String filter: the filter without a mode, the predicate
/// it compiles to without a mode, the predicate it compiles to with
/// `mode: insensitive` on PostgreSQL, and the bound parameters (the same in
/// both modes).
class _Case {
  const _Case(this.filter, this.sensitive, this.insensitive, this.args);

  final Map<String, dynamic> filter;
  final String sensitive;
  final String insensitive;
  final List<Object?> args;

  String get operator => filter.keys.single;
}

const _cases = <_Case>[
  _Case(
      {'equals': 'Ada'}, '"name" = \$1', 'LOWER("name") = LOWER(\$1)', ['Ada']),
  _Case(
      {'not': 'Ada'}, '"name" != \$1', 'LOWER("name") != LOWER(\$1)', ['Ada']),
  _Case(
    {
      'in': ['Ada', 'Bob']
    },
    '"name" IN (\$1, \$2)',
    'LOWER("name") IN (LOWER(\$1), LOWER(\$2))',
    ['Ada', 'Bob'],
  ),
  _Case(
    {
      'notIn': ['Ada', 'Bob']
    },
    '"name" NOT IN (\$1, \$2)',
    'LOWER("name") NOT IN (LOWER(\$1), LOWER(\$2))',
    ['Ada', 'Bob'],
  ),
  _Case({'lt': 'Ada'}, '"name" < \$1', 'LOWER("name") < LOWER(\$1)', ['Ada']),
  _Case(
      {'lte': 'Ada'}, '"name" <= \$1', 'LOWER("name") <= LOWER(\$1)', ['Ada']),
  _Case({'gt': 'Ada'}, '"name" > \$1', 'LOWER("name") > LOWER(\$1)', ['Ada']),
  _Case(
      {'gte': 'Ada'}, '"name" >= \$1', 'LOWER("name") >= LOWER(\$1)', ['Ada']),
  _Case({'contains': 'Ada'}, '"name" LIKE \$1', '"name" ILIKE \$1', ['%Ada%']),
  _Case({'startsWith': 'Ada'}, '"name" LIKE \$1', '"name" ILIKE \$1', ['Ada%']),
  _Case({'endsWith': 'Ada'}, '"name" LIKE \$1', '"name" ILIKE \$1', ['%Ada']),
  // The connector's own NULL-tolerant variants of equals / in / notIn.
  _Case(
    {'equalsOrNull': 'Ada'},
    '("name" = \$1 OR "name" IS NULL)',
    '(LOWER("name") = LOWER(\$1) OR "name" IS NULL)',
    ['Ada'],
  ),
  _Case(
    {
      'inOrNull': ['Ada', 'Bob']
    },
    '("name" IN (\$1, \$2) OR "name" IS NULL)',
    '(LOWER("name") IN (LOWER(\$1), LOWER(\$2)) OR "name" IS NULL)',
    ['Ada', 'Bob'],
  ),
  _Case(
    {
      'notInOrNull': ['Ada', 'Bob']
    },
    '("name" NOT IN (\$1, \$2) OR "name" IS NULL)',
    '(LOWER("name") NOT IN (LOWER(\$1), LOWER(\$2)) OR "name" IS NULL)',
    ['Ada', 'Bob'],
  ),
];

SqlQuery _findMany(SqlCompiler compiler, Map<String, dynamic> where) =>
    compiler.compile(
      JsonQueryBuilder()
          .model('User')
          .action(QueryAction.findMany)
          .where(where)
          .build(),
    );

Map<String, dynamic> _withMode(Map<String, dynamic> filter, Object? mode) =>
    {...filter, 'mode': mode};

String _flat(String code) => code.replaceAll(RegExp(r'\s+'), ' ');

void main() {
  final throwsInvalidValue = throwsA(isA<InvalidFieldValueException>());
  const select = 'SELECT * FROM "User" WHERE ';

  for (final provider in ['postgresql', 'supabase']) {
    group('$provider:', () {
      final compiler = SqlCompiler(provider: provider);
      SqlQuery findMany(Map<String, dynamic> where) =>
          _findMany(compiler, where);

      for (final c in _cases) {
        test('${c.operator} without a mode is case-sensitive', () {
          final result = findMany({'name': c.filter});
          expect(result.sql, '$select${c.sensitive}');
          expect(result.args, c.args);
        });

        test('${c.operator} with mode: default is case-sensitive', () {
          final result = findMany({'name': _withMode(c.filter, 'default')});
          expect(result.sql, '$select${c.sensitive}');
          expect(result.args, c.args);
        });

        test('${c.operator} with mode: insensitive ignores case', () {
          final result = findMany({'name': _withMode(c.filter, 'insensitive')});
          expect(result.sql, '$select${c.insensitive}');
          expect(result.args, c.args);
          expect(result.argTypes, everyElement(ArgType.string));
        });
      }

      test('the mode applies wherever it is written in the filter', () {
        final result = findMany({
          'name': {'mode': 'insensitive', 'equals': 'Ada'}
        });
        expect(result.sql, '${select}LOWER("name") = LOWER(\$1)');
        expect(result.args, ['Ada']);
      });

      test('the mode applies to every operator of the filter', () {
        final result = findMany({
          'name': {'gte': 'a', 'lt': 'n', 'not': 'Bob', 'mode': 'insensitive'}
        });
        expect(
          result.sql,
          '${select}LOWER("name") >= LOWER(\$1) AND '
          'LOWER("name") < LOWER(\$2) AND LOWER("name") != LOWER(\$3)',
        );
        expect(result.args, ['a', 'n', 'Bob']);
      });

      test('the mode applies to its own field only', () {
        final result = findMany({
          'name': {'equals': 'Ada', 'mode': 'insensitive'},
          'email': {'equals': 'Ada@Example.com'},
        });
        expect(result.sql,
            '${select}LOWER("name") = LOWER(\$1) AND "email" = \$2');
        expect(result.args, ['Ada', 'Ada@Example.com']);
      });

      test('the mode is honoured inside AND, OR and NOT', () {
        final result = findMany({
          'OR': [
            {
              'name': {'equals': 'Ada', 'mode': 'insensitive'}
            },
            {
              'NOT': {
                'email': {
                  'in': ['A@x.io'],
                  'mode': 'insensitive'
                }
              }
            },
          ],
        });
        expect(
          result.sql,
          '$select((LOWER("name") = LOWER(\$1)) OR '
          '(NOT (LOWER("email") IN (LOWER(\$2)))))',
        );
        expect(result.args, ['Ada', 'A@x.io']);
      });

      test('the mode is honoured in updateMany, deleteMany and count', () {
        const where = {
          'name': {'equals': 'Ada', 'mode': 'insensitive'}
        };
        final deleteMany = compiler.compile(JsonQueryBuilder()
            .model('User')
            .action(QueryAction.deleteMany)
            .where(where)
            .build());
        expect(deleteMany.sql,
            'DELETE FROM "User" WHERE LOWER("name") = LOWER(\$1)');
        expect(deleteMany.args, ['Ada']);

        final updateMany = compiler.compile(JsonQueryBuilder()
            .model('User')
            .action(QueryAction.updateMany)
            .where(where)
            .data({'active': false}).build());
        expect(updateMany.sql, contains('WHERE LOWER("name") = LOWER(\$2)'));
        expect(updateMany.args, [false, 'Ada']);

        final count = compiler.compile(JsonQueryBuilder()
            .model('User')
            .action(QueryAction.count)
            .where(where)
            .build());
        expect(count.sql, endsWith('WHERE LOWER("name") = LOWER(\$1)'));
        expect(count.args, ['Ada']);
      });

      test('the mode is honoured inside a relation filter', () {
        final schema = SchemaRegistry()
          ..registerModel(
              ModelSchema(name: 'Author', tableName: 'Author', fields: {
            'id': const FieldInfo(
                name: 'id', columnName: 'id', type: 'String', isId: true),
          }, relations: {
            'posts': RelationInfo.oneToMany(
                name: 'posts', targetModel: 'Post', foreignKey: 'authorId'),
          }))
          ..registerModel(
              const ModelSchema(name: 'Post', tableName: 'Post', fields: {
            'id': FieldInfo(
                name: 'id', columnName: 'id', type: 'String', isId: true),
            'title':
                FieldInfo(name: 'title', columnName: 'title', type: 'String'),
            'authorId': FieldInfo(
                name: 'authorId', columnName: 'authorId', type: 'String'),
          }));
        final result = SqlCompiler(provider: provider, schema: schema).compile(
          JsonQueryBuilder().model('Author').action(QueryAction.findMany).where(
            {
              'posts': {
                'some': {
                  'title': {'equals': 'Hello', 'mode': 'insensitive'}
                }
              }
            },
          ).build(),
        );
        expect(result.sql, contains('LOWER("title") = LOWER(\$1)'));
        expect(result.sql, isNot(contains('"title" = ')));
        expect(result.args, ['Hello']);
      });

      test('the mode is honoured by equals in a computed-field where', () {
        final result = compiler.compile(
          JsonQueryBuilder()
              .model('Author')
              .action(QueryAction.findMany)
              .computed({
            'drafts': ComputedField.count(
              from: 'Post',
              where: {
                'authorId': const FieldRef('id'),
                'status': {'equals': 'Draft', 'mode': 'insensitive'},
              },
            ),
          }).build(),
        );
        expect(result.sql, contains('LOWER("status") = LOWER(\$1)'));
        expect(result.sql, isNot(contains('"status" = ')));
        expect(result.args, ['Draft']);
      });

      // Deliberately not what Prisma does: its (NOT) ILIKE treats `%` and `_`
      // in the value as wildcards. Here the value is compared as it is.
      test('equals and not match literally: no ILIKE, the value is bound as is',
          () {
        for (final value in ['a_c', '100%', r'a\c']) {
          final equals = findMany({
            'name': {'equals': value, 'mode': 'insensitive'}
          });
          expect(equals.sql, '${select}LOWER("name") = LOWER(\$1)');
          expect(equals.args, [value]);
          expect(equals.argTypes, [ArgType.string]);

          final not = findMany({
            'name': {'not': value, 'mode': 'insensitive'}
          });
          expect(not.sql, '${select}LOWER("name") != LOWER(\$1)');
          expect(not.args, [value]);
          expect(not.argTypes, [ArgType.string]);

          final equalsOrNull = findMany({
            'name': {'equalsOrNull': value, 'mode': 'insensitive'}
          });
          expect(equalsOrNull.sql,
              '$select(LOWER("name") = LOWER(\$1) OR "name" IS NULL)');
          expect(equalsOrNull.args, [value]);

          final computed = compiler.compile(
            JsonQueryBuilder()
                .model('Author')
                .action(QueryAction.findMany)
                .computed({
              'drafts': ComputedField.count(
                from: 'Post',
                where: {
                  'status': {'equals': value, 'mode': 'insensitive'},
                },
              ),
            }).build(),
          );
          expect(computed.sql, contains('LOWER("status") = LOWER(\$1)'));
          expect(computed.args, [value]);

          for (final result in [equals, not, equalsOrNull, computed]) {
            expect(result.sql, isNot(contains('LIKE')), reason: value);
            expect(result.sql, isNot(contains('ESCAPE')), reason: value);
          }
        }
      });

      test(
          'equals: X and in: [X] compare the same way, so select the same rows',
          () {
        for (final value in ['Ada', 'a_c', '100%', r'a\c']) {
          final equals = findMany({
            'name': {'equals': value, 'mode': 'insensitive'}
          });
          final inList = findMany({
            'name': {
              'in': [value],
              'mode': 'insensitive'
            }
          });
          expect(equals.sql, '${select}LOWER("name") = LOWER(\$1)');
          expect(inList.sql, '${select}LOWER("name") IN (LOWER(\$1))');
          expect(inList.args, equals.args);
          expect(inList.argTypes, equals.argTypes);

          final not = findMany({
            'name': {'not': value, 'mode': 'insensitive'}
          });
          final notIn = findMany({
            'name': {
              'notIn': [value],
              'mode': 'insensitive'
            }
          });
          expect(not.sql, '${select}LOWER("name") != LOWER(\$1)');
          expect(notIn.sql, '${select}LOWER("name") NOT IN (LOWER(\$1))');
          expect(notIn.args, not.args);
          expect(notIn.argTypes, not.argTypes);
        }
      });

      // Unchanged from 1.0.0, and the same as in Prisma: these three build a
      // LIKE pattern around the value, so a `%` or `_` in it is a wildcard.
      test('contains, startsWith and endsWith still take a pattern', () {
        final result = findMany({
          'name': {
            'contains': 'a_c',
            'startsWith': '100%',
            'endsWith': r'a\c',
            'mode': 'insensitive',
          }
        });
        expect(
          result.sql,
          '$select"name" ILIKE \$1 AND "name" ILIKE \$2 AND "name" ILIKE \$3',
        );
        expect(result.args, ['%a_c%', '100%%', r'%a\c']);
      });

      test('values are bound, never written into the statement', () {
        const hostile = "Ada' OR 1=1; DROP TABLE \"User\"; --";
        for (final c in _cases) {
          final filter = c.filter.map((key, value) =>
              MapEntry(key, value is List ? [hostile, 'Bob'] : hostile));
          final result = findMany({'name': _withMode(filter, 'insensitive')});
          expect(result.sql, isNot(contains('Ada')), reason: c.operator);
          expect(result.sql, isNot(contains('DROP')), reason: c.operator);
          expect(result.args.first, contains(hostile), reason: c.operator);
        }
      });

      test('a date-like string is still sent as text', () {
        final result = findMany({
          'name': {'equals': '2026-12-08', 'mode': 'insensitive'}
        });
        expect(result.args, ['2026-12-08']);
        expect(result.argTypes, [ArgType.string]);
      });

      test('an empty list keeps its constant predicate', () {
        expect(
          findMany({
            'name': {'in': <String>[], 'mode': 'insensitive'}
          }).sql,
          '$select(1=0)',
        );
        expect(
          findMany({
            'name': {'notIn': <String>[], 'mode': 'insensitive'}
          }).sql,
          '$select(1=1)',
        );
      });

      test('a null operand compiles as it does without a mode', () {
        for (final operator in ['equals', 'not', 'lt', 'equalsOrNull']) {
          final plain = findMany({
            'name': <String, dynamic>{operator: null}
          });
          final withMode = findMany({
            'name': <String, dynamic>{operator: null, 'mode': 'insensitive'}
          });
          expect(withMode.sql, plain.sql, reason: operator);
          expect(withMode.args, plain.args, reason: operator);
        }
      });

      test('a non-String operand throws instead of reaching the database', () {
        for (final filter in <Map<String, dynamic>>[
          {'equals': 42},
          {'not': true},
          {'gt': 1.5},
          {
            'in': ['Ada', 7]
          },
          {
            'notIn': [DateTime.utc(2026)]
          },
          {'equalsOrNull': 42},
        ]) {
          expect(
            () => findMany({'age': _withMode(filter, 'insensitive')}),
            throwsInvalidValue,
            reason: '$filter',
          );
        }
      });

      test('only "default" and "insensitive" are accepted as a mode', () {
        for (final bad in <Object>['Insensitive', 'INSENSITIVE', '', 1, true]) {
          expect(
            () => findMany({
              'name': {'equals': 'Ada', 'mode': bad}
            }),
            throwsInvalidValue,
            reason: 'mode $bad',
          );
        }
      });

      test('a null mode is the same as no mode', () {
        final result = findMany({
          'name': {'equals': 'Ada', 'mode': null}
        });
        expect(result.sql, '$select"name" = \$1');
        expect(result.args, ['Ada']);
      });

      test('a mode with no operator adds no predicate', () {
        final result = findMany({
          'name': {'mode': 'insensitive'},
          'email': 'ada@example.com',
        });
        expect(result.sql, '$select"email" = \$1');
        expect(result.args, ['ada@example.com']);
      });

      test('a mode on a list operator throws: there is nothing to apply', () {
        for (final filter in <Map<String, dynamic>>[
          {'has': 'dart'},
          {
            'hasSome': ['dart']
          },
          {
            'hasEvery': ['dart']
          },
          {'isEmpty': true},
        ]) {
          expect(
            () => findMany({'tags': _withMode(filter, 'insensitive')}),
            throwsArgumentError,
            reason: '$filter',
          );
        }
      });

      test('isNull / isNotNull are unaffected by the mode', () {
        final result = findMany({
          'name': {'isNotNull': true, 'equals': 'Ada', 'mode': 'insensitive'}
        });
        expect(result.sql,
            '$select"name" IS NOT NULL AND LOWER("name") = LOWER(\$1)');
        expect(result.args, ['Ada']);
      });

      test('the per-operator {value, mode} form keeps working', () {
        final result = findMany({
          'name': FilterOperators.containsInsensitive('Ada'),
          'email': FilterOperators.startsWithInsensitive('ada@'),
          'city': FilterOperators.endsWithInsensitive('ton'),
        });
        expect(
          result.sql,
          '$select"name" ILIKE \$1 AND "email" ILIKE \$2 AND "city" ILIKE \$3',
        );
        expect(result.args, ['%Ada%', 'ada@%', '%ton']);
      });
    });
  }

  // Prisma offers `mode` on PostgreSQL (and MongoDB) only. On SQLite and MySQL
  // this compiler has always accepted the mode of `contains` and compiled the
  // same statement as without it; every operator now does exactly that.
  for (final provider in ['sqlite', 'mysql']) {
    group('$provider:', () {
      final compiler = SqlCompiler(provider: provider);

      for (final c in _cases) {
        test('${c.operator} compiles the same with and without the mode', () {
          final plain = _findMany(compiler, {'name': c.filter});
          final withMode =
              _findMany(compiler, {'name': _withMode(c.filter, 'insensitive')});
          expect(withMode.sql, plain.sql);
          expect(withMode.sql, isNot(contains('ILIKE')));
          expect(withMode.sql, isNot(contains('LOWER(')));
          expect(withMode.args, plain.args);
          expect(withMode.argTypes, plain.argTypes);
        });
      }

      test('an unknown mode still throws', () {
        expect(
          () => _findMany(compiler, {
            'name': {'equals': 'Ada', 'mode': 'Insensitive'}
          }),
          throwsInvalidValue,
        );
      });
    });
  }

  group('generated StringFilter', () {
    final generated = _flat(CbFilterTypesGenerator(
      PrismaParser().parse('model Ping { id String @id }'),
    ).generate());
    final stringFilter = generated.substring(
      generated.indexOf('class StringFilter'),
      generated.indexOf('class IntFilter'),
    );

    test('toJson writes the mode beside the operators', () {
      expect(stringFilter, contains("if (mode != null) 'mode': mode,"));
    });

    test('toJson passes every operand through unwrapped', () {
      expect(stringFilter, contains("if (equals != null) 'equals': equals,"));
      expect(stringFilter,
          contains("if (contains != null) 'contains': contains,"));
      expect(stringFilter,
          contains("if (startsWith != null) 'startsWith': startsWith,"));
      expect(stringFilter,
          contains("if (endsWith != null) 'endsWith': endsWith,"));
      expect(stringFilter, isNot(contains("'value':")));
    });

    test('no other filter type carries a mode', () {
      expect("'mode'".allMatches(generated), hasLength(1));
    });
  });
}
