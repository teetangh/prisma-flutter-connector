import 'dart:convert';
import 'dart:typed_data';

import 'package:decimal/decimal.dart';
import 'package:pfc_runtime/client.dart';
import 'package:pfc_runtime/pfc_runtime.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

enum _Role implements SchemaEnum {
  admin('ADMIN'),
  staff('STAFF');

  const _Role(this.schemaName);

  @override
  final String schemaName;
}

/// The SQL condition and parameter values a filter on User.[field] gives.
(String, List<Object?>) sqlOf(ScalarFilter filter, String field) {
  final where = filter.toWhere(field);
  final planner = fixturePlanner();
  final plan = planner.findMany(planner.model('User'), where: where);
  final rendered = render(plan.statement);
  final sql = rendered.sql;
  final start = sql.indexOf(' WHERE ');
  return (
    start < 0 ? '' : sql.substring(start + 7),
    [for (final p in rendered.parameters) p.value],
  );
}

void main() {
  group('scalar filters', () {
    test('nothing set gives no condition', () {
      expect(const StringFilter().toWhere('name'), isNull);
      expect(const IntFilter().toWhere('loginCount'), isNull);
    });

    test('one condition is returned as is, several are joined with AND', () {
      expect(
          const StringFilter(equals: 'a').toWhere('name'), isA<FieldWhere>());
      final both = const IntFilter(gt: 1, lte: 5).toWhere('loginCount');
      expect(both, isA<AndWhere>());
      expect((both! as AndWhere).operands, hasLength(2));
    });

    test('equality, sets and comparisons', () {
      final (equalsSql, equalsValues) =
          sqlOf(const StringFilter(equals: 'Ada'), 'name');
      expect(equalsSql, '"t0"."name" = \$1');
      expect(equalsValues, ['Ada']);
      final (notSql, notValues) = sqlOf(const StringFilter(not: 'Ada'), 'name');
      expect(notSql, '"t0"."name" <> \$1');
      expect(notValues, ['Ada']);
      final (inSql, inValues) =
          sqlOf(const StringFilter(in_: ['a', 'b']), 'name');
      expect(inSql, contains('IN'));
      expect(inValues, ['a', 'b']);
      final (rangeSql, rangeValues) =
          sqlOf(const IntFilter(gte: 2, lt: 9), 'loginCount');
      expect(rangeSql, contains('>='));
      expect(rangeSql, contains('<'));
      expect(rangeValues, [9, 2]);
    });

    test('isNull says what equals: null cannot', () {
      expect(sqlOf(const StringFilter(isNull: true), 'bio').$1,
          '"t0"."bio" IS NULL');
      expect(sqlOf(const StringFilter(isNull: false), 'bio').$1,
          '"t0"."bio" IS NOT NULL');
    });

    test('text matching, case-sensitive by default', () {
      final (sql, values) = sqlOf(const StringFilter(contains: '50%'), 'name');
      expect(sql, startsWith('"t0"."name" LIKE'));
      expect(values.single, contains(r'50\%'));
    });

    test('mode: insensitive applies to equals and the text operators', () {
      for (final filter in const [
        StringFilter(equals: 'ada', mode: 'insensitive'),
        StringFilter(contains: 'ada', mode: 'insensitive'),
        StringFilter(startsWith: 'ada', mode: 'insensitive'),
        StringFilter(endsWith: 'ada', mode: 'insensitive'),
      ]) {
        expect(sqlOf(filter, 'name').$1, contains('ILIKE'));
      }
      expect(
        sqlOf(const StringFilter(equals: 'ada', mode: 'default'), 'name').$1,
        '"t0"."name" = \$1',
      );
    });

    test('an unknown mode is refused', () {
      expect(
        () => const StringFilter(contains: 'a', mode: 'loud').toWhere('name'),
        throwsA(isA<InvalidQueryException>()),
      );
    });

    test('an enum filter sends schema names', () {
      const filter = EnumFilter<_Role>(
        equals: _Role.admin,
        notIn: [_Role.staff],
      );
      final (_, values) = sqlOf(filter, 'role');
      expect(values, ['ADMIN', 'STAFF']);
    });

    test('typed filters for the other scalar types', () {
      expect(
        sqlOf(DateTimeFilter(gt: DateTime.utc(2030)), 'createdAt').$2,
        [DateTime.utc(2030)],
      );
      expect(
        sqlOf(const BooleanFilter(equals: true), 'emailVerified').$2,
        [true],
      );
      expect(
        BigIntFilter(equals: BigInt.one).toWhere('amountPaise'),
        isA<FieldWhere>(),
      );
      expect(
        DecimalFilter(lt: Decimal.one).toWhere('fxRate'),
        isA<FieldWhere>(),
      );
      expect(const FloatFilter(gte: 1.5).toWhere('x'), isA<FieldWhere>());
      expect(
        BytesFilter(equals: Uint8List(1)).toWhere('content'),
        isA<FieldWhere>(),
      );
    });
  });

  group('helpers', () {
    test('allConditions', () {
      const a = FieldWhere('a', Equals(1));
      expect(allConditions([null, null]), isNull);
      expect(allConditions([null, a]), same(a));
      expect(allConditions([a, null, a]), isA<AndWhere>());
    });

    test('enumFromSchemaName', () {
      expect(
        enumFromSchemaName(_Role.values, 'STAFF', enumName: 'Role'),
        _Role.staff,
      );
      for (final bad in ['staff', null, 3]) {
        expect(
          () => enumFromSchemaName(_Role.values, bad, enumName: 'Role'),
          throwsA(isA<InvalidFieldValueException>()),
        );
      }
    });

    test('deepEquals and deepHash agree', () {
      final a = {
        'list': [
          1,
          2,
          Uint8List.fromList([3])
        ],
        'map': {'x': null},
      };
      final b = {
        'map': {'x': null},
        'list': [
          1,
          2,
          Uint8List.fromList([3])
        ],
      };
      expect(deepEquals(a, b), isTrue);
      expect(deepHash(a), deepHash(b));
      expect(deepEquals([1, 2], [2, 1]), isFalse);
      expect(deepEquals([1], [1, 2]), isFalse);
      expect(deepEquals({'a': 1}, {'b': 1}), isFalse);
      expect(deepEquals(null, null), isTrue);
      expect(deepEquals(1, '1'), isFalse);
    });

    test('toJsonValue produces something jsonEncode accepts', () {
      final value = toJsonValue({
        'at': DateTime.utc(2030, 1, 2, 3, 4, 5),
        'big': BigInt.parse('9007199254740993'),
        'money': Decimal.parse('12.340'),
        'bytes': Uint8List.fromList([1, 2, 3]),
        'role': _Role.admin,
        'list': [1, 2.5, true, null, 'x'],
      });
      expect(value, {
        'at': '2030-01-02T03:04:05.000Z',
        'big': '9007199254740993',
        'money': '12.34',
        'bytes': 'AQID',
        'role': 'ADMIN',
        'list': [1, 2.5, true, null, 'x'],
      });
      expect(() => jsonEncode(value), returnsNormally);
      expect(
        () => toJsonValue(Object()),
        throwsA(isA<InvalidFieldValueException>()),
      );
    });

    test('SortOrder maps to the runtime direction', () {
      expect(SortOrder.asc.direction, SortDirection.asc);
      expect(SortOrder.desc.direction, SortDirection.desc);
    });
  });
}
