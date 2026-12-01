/// 1.0.1: nothing but known keywords reaches the SQL text of ORDER BY, and an
/// empty `in` list is a valid (always-false) predicate.
library;

import 'package:prisma_flutter_connector/src/runtime/adapters/types.dart';
import 'package:prisma_flutter_connector/src/runtime/errors/prisma_exceptions.dart';
import 'package:prisma_flutter_connector/src/runtime/query/computed_field.dart';
import 'package:prisma_flutter_connector/src/runtime/query/json_protocol.dart';
import 'package:prisma_flutter_connector/src/runtime/query/sql_compiler.dart';
import 'package:test/test.dart';

enum _Order { asc, desc }

enum _Nulls { first, last }

enum _Other { sideways }

void main() {
  final throwsInvalidValue = throwsA(isA<InvalidFieldValueException>());
  final compiler = SqlCompiler(provider: 'postgresql');

  SqlQuery findMany({Object? orderBy, Map<String, dynamic>? where}) {
    final builder =
        JsonQueryBuilder().model('User').action(QueryAction.findMany);
    if (where != null) builder.where(where);
    if (orderBy != null) builder.orderBy(orderBy);
    return compiler.compile(builder.build());
  }

  group('ORDER BY direction', () {
    test('asc and desc are accepted in any case', () {
      expect(findMany(orderBy: {'name': 'asc'}).sql,
          endsWith('ORDER BY "name" ASC'));
      expect(findMany(orderBy: {'name': 'desc'}).sql,
          endsWith('ORDER BY "name" DESC'));
      expect(findMany(orderBy: {'name': 'DESC'}).sql,
          endsWith('ORDER BY "name" DESC'));
      expect(findMany(orderBy: {'name': 'Asc'}).sql,
          endsWith('ORDER BY "name" ASC'));
    });

    test('an enum named asc/desc is honoured instead of silently ascending',
        () {
      expect(findMany(orderBy: {'name': _Order.desc}).sql,
          endsWith('ORDER BY "name" DESC'));
      expect(findMany(orderBy: {'name': _Order.asc}).sql,
          endsWith('ORDER BY "name" ASC'));
    });

    test('anything else throws', () {
      for (final bad in <Object?>[
        'descending',
        '',
        'desc; DROP TABLE "User"',
        'ASC NULLS FIRST',
        1,
        true,
        _Other.sideways,
      ]) {
        expect(() => findMany(orderBy: {'name': bad}), throwsInvalidValue,
            reason: 'direction $bad');
      }
    });

    test('a null direction throws in the simple form', () {
      expect(() => findMany(orderBy: <String, dynamic>{'name': null}),
          throwsInvalidValue);
    });

    test('the list form validates every entry', () {
      expect(
        findMany(orderBy: [
          {'name': 'asc'},
          {'createdAt': 'desc'},
        ]).sql,
        endsWith('ORDER BY "name" ASC, "createdAt" DESC'),
      );
      expect(
        () => findMany(orderBy: [
          {'name': 'asc'},
          {'createdAt': 'newest'},
        ]),
        throwsInvalidValue,
      );
    });

    test('the exception names the field and the rejected value', () {
      try {
        findMany(orderBy: {'name': 'sideways'});
        fail('expected InvalidFieldValueException');
      } on InvalidFieldValueException catch (e) {
        expect(e, isA<PrismaException>());
        expect(e.field, 'name');
        expect(e.value, 'sideways');
        expect(e.message, contains('"asc" or "desc"'));
      }
    });
  });

  group('ORDER BY nulls position', () {
    test('first and last are accepted', () {
      expect(
        findMany(orderBy: {
          'name': {'sort': 'desc', 'nulls': 'last'}
        }).sql,
        endsWith('ORDER BY "name" DESC NULLS LAST'),
      );
      expect(
        findMany(orderBy: {
          'name': {'sort': 'asc', 'nulls': 'FIRST'}
        }).sql,
        endsWith('ORDER BY "name" ASC NULLS FIRST'),
      );
      expect(
        findMany(orderBy: {
          'name': {'sort': _Order.desc, 'nulls': _Nulls.first}
        }).sql,
        endsWith('ORDER BY "name" DESC NULLS FIRST'),
      );
      expect(
        findMany(orderBy: {
          'name': {'sort': _Order.asc, 'nulls': _Nulls.last}
        }).sql,
        endsWith('ORDER BY "name" ASC NULLS LAST'),
      );
    });

    test('the extended form still defaults to ascending without sort', () {
      expect(
        findMany(orderBy: {
          'name': {'nulls': 'last'}
        }).sql,
        endsWith('ORDER BY "name" ASC NULLS LAST'),
      );
    });

    test('anything else throws instead of being written into the SQL', () {
      for (final bad in <Object?>[
        'last; DROP TABLE "User"',
        'last, "password" DESC',
        'middle',
        '',
        0,
        _Other.sideways,
      ]) {
        expect(
          () => findMany(orderBy: {
            'name': {'sort': 'asc', 'nulls': bad}
          }),
          throwsInvalidValue,
          reason: 'nulls $bad',
        );
      }
    });

    test('an invalid sort in the extended form throws', () {
      expect(
        () => findMany(orderBy: {
          'name': {'sort': 'up', 'nulls': 'last'}
        }),
        throwsInvalidValue,
      );
    });

    test('nulls is validated on providers that do not emit it', () {
      final sqlite = SqlCompiler(provider: 'sqlite');
      SqlQuery compile(Object? nulls) => sqlite.compile(JsonQueryBuilder()
              .model('User')
              .action(QueryAction.findMany)
              .orderBy({
            'name': {'sort': 'asc', 'nulls': nulls}
          }).build());

      expect(compile('last').sql, endsWith('ORDER BY "name" ASC'));
      expect(() => compile('last; DROP TABLE "User"'), throwsInvalidValue);
    });
  });

  group('groupBy ORDER BY goes through the same checks', () {
    SqlQuery groupBy(Object orderBy) => compiler.compile(JsonQueryBuilder()
        .model('User')
        .action(QueryAction.groupBy)
        .groupByFields(['status'])
        .aggregation({'_count': true})
        .orderBy(orderBy)
        .build());

    test('valid', () {
      expect(
          groupBy({'status': 'desc'}).sql, endsWith('ORDER BY "status" DESC'));
    });

    test('invalid', () {
      expect(() => groupBy({'status': 'desc, 1'}), throwsInvalidValue);
    });
  });

  group('computed field ORDER BY direction', () {
    SqlQuery withComputed(String direction) => compiler.compile(
          JsonQueryBuilder()
              .model('ConsultantProfile')
              .action(QueryAction.findMany)
              .computed({
            'cheapest': ComputedField.first(
              'priceExclusive',
              from: 'ConsultationPlan',
              where: {'consultantProfileId': const FieldRef('id')},
              orderBy: {'priceExclusive': direction},
            ),
          }).build(),
        );

    test('asc and desc are accepted', () {
      expect(withComputed('asc').sql,
          contains('ORDER BY "priceExclusive" ASC LIMIT 1'));
      expect(withComputed('desc').sql,
          contains('ORDER BY "priceExclusive" DESC LIMIT 1'));
    });

    test('anything else throws', () {
      expect(
        () => withComputed('asc) FROM "User" --'),
        throwsInvalidValue,
      );
    });
  });

  group('empty lists', () {
    test('in: [] matches nothing and binds no parameter', () {
      final result = findMany(where: {
        'id': {'in': <String>[]}
      });

      expect(result.sql, 'SELECT * FROM "User" WHERE (1=0)');
      expect(result.sql, isNot(contains('IN ()')));
      expect(result.args, isEmpty);
    });

    test('notIn: [] matches everything and binds no parameter', () {
      final result = findMany(where: {
        'id': {'notIn': <String>[]}
      });

      expect(result.sql, 'SELECT * FROM "User" WHERE (1=1)');
      expect(result.sql, isNot(contains('NOT IN ()')));
      expect(result.args, isEmpty);
    });

    test('parameter numbering continues after an empty list', () {
      final result = findMany(where: {
        'role': {'in': <String>[]},
        'status': 'active',
      });

      expect(result.sql, 'SELECT * FROM "User" WHERE (1=0) AND "status" = \$1');
      expect(result.args, ['active']);
    });

    test('an empty list inside OR keeps the other branch', () {
      final result = findMany(where: {
        'OR': [
          {
            'id': {'in': <String>[]}
          },
          {'status': 'active'},
        ],
      });

      expect(result.sql, contains('((1=0)) OR ("status" = \$1)'));
      expect(result.args, ['active']);
    });

    test('non-empty lists are unchanged', () {
      final result = findMany(where: {
        'id': {
          'in': ['a', 'b']
        },
        'role': {
          'notIn': ['ADMIN']
        },
      });

      expect(result.sql, contains('"id" IN (\$1, \$2)'));
      expect(result.sql, contains('"role" NOT IN (\$3)'));
      expect(result.args, ['a', 'b', 'ADMIN']);
    });

    test('a unique update keyed by an empty in-list is still a predicate', () {
      // `(1=0)` is a real WHERE clause, so this is not the empty-key case.
      final result = compiler.compile(
          JsonQueryBuilder().model('User').action(QueryAction.update).where({
        'id': {'in': <String>[]}
      }).data({'name': 'x'}).build());

      expect(result.sql, contains('WHERE (1=0)'));
    });
  });
}
