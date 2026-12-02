/// Planning: queries are checked against the schema and turned into SQL
/// trees. Assertions are on the tree where its structure is the point, and
/// on the rendered statement where the exact SQL is.
///
/// The unique-key, ordering and empty-list cases carry over the 1.0.1 safety
/// tests of the 1.x package; the filter cases carry over its filter-operator
/// and SQL-compiler suites.
library;

import 'package:pfc_runtime/pfc_runtime.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

final throwsInvalidKey = throwsA(isA<InvalidWhereUniqueException>());
final throwsInvalidQuery = throwsA(isA<InvalidQueryException>());
final throwsRequired = throwsA(isA<RequiredFieldException>());

void main() {
  late QueryPlanner planner;

  setUp(() => planner = fixturePlanner());

  String whereSql(String model, Where where) {
    final sql =
        render(planner.findMany(planner.model(model), where: where).statement)
            .sql;
    return sql.substring(sql.indexOf(' WHERE ') + ' WHERE '.length);
  }

  List<Object?> whereValues(String model, Where where) =>
      render(planner.findMany(planner.model(model), where: where).statement)
          .values;

  group('unique keys', () {
    Select find(Map<String, Object?> where) => planner
        .findUnique(FindUniqueQuery('User', where: UniqueWhere(where)))
        .statement;

    test('the primary key', () {
      final rendered = render(find({'id': 'u1'}));
      expect(rendered.sql,
          endsWith('FROM "users" AS "t0" WHERE ("t0"."id" = \$1)'));
      expect(rendered.values, ['u1']);
    });

    test('a single-field unique', () {
      expect(render(find({'email': 'a@b.c'})).sql,
          endsWith('WHERE ("t0"."email" = \$1)'));
    });

    test('a compound primary key needs all of its fields', () {
      Select counter(Map<String, Object?> where) => planner
          .findUnique(
              FindUniqueQuery('OrgInvoiceCounter', where: UniqueWhere(where)))
          .statement;

      final rendered =
          render(counter({'organizationId': 'o1', 'fiscalYear': 2030}));
      expect(
        rendered.sql,
        endsWith(
            'WHERE ("t0"."organizationId" = \$1 AND "t0"."fiscalYear" = \$2)'),
      );
      expect(rendered.values, ['o1', 2030]);
      expect(() => counter({'organizationId': 'o1'}), throwsInvalidKey);
      expect(() => counter({'fiscalYear': 2030}), throwsInvalidKey);
    });

    test('a compound unique constraint', () {
      final statement = planner
          .findUnique(const FindUniqueQuery(
            'Class',
            where: UniqueWhere({'id': 'c1', 'classPlanId': 'p1'}),
          ))
          .statement;
      expect(render(statement).values, ['c1', 'p1']);
    });

    test('the key column may be mapped', () {
      final statement = planner
          .findUnique(const FindUniqueQuery('Session',
              where: UniqueWhere({'token': 'abc'})))
          .statement;
      expect(render(statement).sql, contains('FROM "sessions" AS "t0"'));
    });

    test('an empty key is refused', () {
      expect(() => find({}), throwsInvalidKey);
    });

    test('a key with a null value is refused', () {
      expect(() => find({'id': null}), throwsInvalidKey);
      expect(() => find({'email': null}), throwsInvalidKey);
    });

    test('a field that is not a unique key is refused', () {
      expect(() => find({'name': 'Ada'}), throwsInvalidKey);
    });

    test('a key plus an extra field is refused', () {
      // One complete key and nothing else: the extra field would silently
      // turn a unique lookup into a filtered one.
      expect(() => find({'id': 'u1', 'name': 'Ada'}), throwsInvalidKey);
      expect(() => find({'id': 'u1', 'email': 'a@b.c'}), throwsInvalidKey);
    });

    test('an unknown field is refused', () {
      expect(() => find({'nope': 1}), throwsInvalidKey);
    });

    test('the error names the model, the operation and the valid keys', () {
      try {
        find({});
        fail('expected InvalidWhereUniqueException');
      } on InvalidWhereUniqueException catch (e) {
        expect(e, isA<PrismaException>());
        expect(e.model, 'User');
        expect(e.operation, 'findUnique');
        expect(e.message, contains('User.findUnique'));
        expect(e.message, contains('(id), (email)'));
      }
    });

    test('update, delete and upsert refuse the same keys before any SQL', () {
      for (final where in <Map<String, Object?>>[
        {},
        {'id': null},
        {'name': 'Ada'},
        {'id': 'u1', 'name': 'Ada'},
      ]) {
        final key = UniqueWhere(where);
        expect(
          () => planner
              .update(UpdateQuery('User', where: key, data: {'name': 'x'})),
          throwsInvalidKey,
          reason: 'update $where',
        );
        expect(
          () => planner.delete(DeleteQuery('User', where: key)),
          throwsInvalidKey,
          reason: 'delete $where',
        );
        expect(
          () => planner.upsert(UpsertQuery(
            'User',
            where: key,
            create: {'name': 'x', 'email': 'a@b.c'},
            update: {'name': 'y'},
          )),
          throwsInvalidKey,
          reason: 'upsert $where',
        );
      }
    });

    test('an update with no data still refuses a bad key', () {
      expect(
        () => planner.update(
            const UpdateQuery('User', where: UniqueWhere({}), data: {})),
        throwsInvalidKey,
      );
    });

    test('a model without any unique key says so', () {
      final keyless = QueryPlanner(
        schema: const SchemaMeta(models: [
          ModelMeta(name: 'Log', table: 'log', columns: [
            ColumnMeta(
                name: 'message', column: 'message', kind: ScalarKind.string),
          ]),
        ]),
        dialect: dialect,
      );
      expect(
        () => keyless.delete(
            const DeleteQuery('Log', where: UniqueWhere({'message': 'x'}))),
        throwsA(isA<InvalidWhereUniqueException>().having(
            (e) => e.message, 'message', contains('Log has no unique key'))),
      );
    });
  });

  group('scalar filters', () {
    test('equals and not', () {
      expect(whereSql('User', const FieldWhere('name', Equals('Ada'))),
          '"t0"."name" = \$1');
      expect(whereSql('User', const FieldWhere('name', NotEquals('Ada'))),
          '"t0"."name" <> \$1');
    });

    test('equals null is IS NULL, not null is IS NOT NULL', () {
      expect(whereSql('User', const FieldWhere('bio', Equals(null))),
          '"t0"."bio" IS NULL');
      expect(whereSql('User', const FieldWhere('bio', NotEquals(null))),
          '"t0"."bio" IS NOT NULL');
      expect(
          whereValues('User', const FieldWhere('bio', Equals(null))), isEmpty);
    });

    test('in and notIn', () {
      const where = FieldWhere('id', InValues(['a', 'b']));
      expect(whereSql('User', where), '"t0"."id" IN (\$1, \$2)');
      expect(whereValues('User', where), ['a', 'b']);
      expect(whereSql('User', const FieldWhere('id', NotInValues(['a']))),
          '"t0"."id" NOT IN (\$1)');
    });

    test('an empty in matches nothing, an empty notIn everything', () {
      expect(whereSql('User', const FieldWhere('id', InValues([]))), 'FALSE');
      expect(whereSql('User', const FieldWhere('id', NotInValues([]))), 'TRUE');
      expect(
          whereValues('User', const FieldWhere('id', InValues([]))), isEmpty);
    });

    test('null inside an in list is refused', () {
      expect(
        () => whereSql('User', const FieldWhere('bio', InValues(['a', null]))),
        throwsInvalidQuery,
      );
    });

    test('lt, lte, gt, gte', () {
      String compare(ComparisonOp op) =>
          whereSql('User', FieldWhere('loginCount', Compare(op, 3)));
      expect(compare(ComparisonOp.lt), '"t0"."loginCount" < \$1');
      expect(compare(ComparisonOp.lte), '"t0"."loginCount" <= \$1');
      expect(compare(ComparisonOp.gt), '"t0"."loginCount" > \$1');
      expect(compare(ComparisonOp.gte), '"t0"."loginCount" >= \$1');
    });

    test('contains, startsWith, endsWith, with insensitive mode', () {
      expect(
        whereSql('User',
            const FieldWhere('name', StringMatch(LikeMode.contains, 'da'))),
        '"t0"."name" LIKE \$1 ESCAPE ' r"'\'",
      );
      expect(
        whereValues('User',
            const FieldWhere('name', StringMatch(LikeMode.startsWith, 'A'))),
        ['A%'],
      );
      expect(
        whereValues('User',
            const FieldWhere('name', StringMatch(LikeMode.endsWith, 'a'))),
        ['%a'],
      );
      expect(
        whereSql(
          'User',
          const FieldWhere('email',
              StringMatch(LikeMode.contains, '@X', caseInsensitive: true)),
        ),
        contains('ILIKE'),
      );
    });

    test('wildcards in the searched text are escaped', () {
      expect(
        whereValues('User',
            const FieldWhere('name', StringMatch(LikeMode.contains, '100%_'))),
        [r'%100\%\_%'],
      );
    });

    test('text matching on a non-string field is refused', () {
      expect(
        () => whereSql(
            'User',
            const FieldWhere(
                'loginCount', StringMatch(LikeMode.contains, '1'))),
        throwsInvalidQuery,
      );
      expect(
        () => whereSql('User',
            const FieldWhere('interests', StringMatch(LikeMode.contains, 'x'))),
        throwsInvalidQuery,
      );
    });

    test('a mapped column is addressed by its database name', () {
      expect(whereSql('Session', const FieldWhere('userId', Equals('u1'))),
          '"t0"."user_id" = \$1');
      expect(
        whereSql('Appointment', const FieldWhere('status', Equals('PENDING'))),
        '"t0"."requestStatus" = CAST(\$1 AS "RequestStatus")',
      );
    });

    test('parameter types come from the column, not from the value', () {
      RenderedSql filter(String model, String field, Object value) => render(
          planner
              .findMany(planner.model(model),
                  where: FieldWhere(field, Equals(value)))
              .statement);

      // A string that looks like a date stays text for a String column.
      // 1.x guessed "timestamp" from the value.
      final text = filter('User', 'name', '2024-01-15');
      expect(text.parameters.single.type, const WireType(WireBase.text));
      expect(text.values, ['2024-01-15']);

      final big = filter('Payment', 'amountPaise', BigInt.from(1999));
      expect(big.parameters.single.type, const WireType(WireBase.int8));
      expect(big.values, [1999]);

      final at = filter('User', 'createdAt', DateTime.utc(2030));
      expect(at.parameters.single.type, const WireType(WireBase.timestamptz));

      final plain = filter('EmailSuppression', 'createdAt', DateTime.utc(2030));
      expect(plain.parameters.single.type, const WireType(WireBase.timestamp));

      final day = filter('User', 'dateOfBirth', DateTime.utc(2000, 2, 29));
      expect(day.parameters.single.type, const WireType(WireBase.date));

      final small = filter('User', 'loginCount', 3);
      expect(small.parameters.single.type, const WireType(WireBase.int2));
    });

    test('a value of the wrong type for its column is refused when rendered',
        () {
      final statement = planner
          .findMany(planner.model('User'),
              where: const FieldWhere('loginCount', Equals('three')))
          .statement;
      expect(
          () => render(statement), throwsA(isA<InvalidFieldValueException>()));
    });

    test('an enum filter takes the value name and sends the database label',
        () {
      const where = FieldWhere('status', Equals('IN_PROGRESS'));
      expect(whereSql('Class', where),
          '"t0"."status" = CAST(\$1 AS "RequestStatus")');
      expect(whereValues('Class', where), ['in-progress']);
    });

    test('unknown fields and relation fields are refused', () {
      expect(() => whereSql('User', const FieldWhere('nope', Equals(1))),
          throwsInvalidQuery);
      expect(
        () => whereSql('User', const FieldWhere('sessions', Equals(1))),
        throwsA(isA<InvalidQueryException>().having(
            (e) => e.message, 'message', contains('is a relation field'))),
      );
    });

    test('an unknown model is refused', () {
      expect(() => planner.model('Nope'), throwsInvalidQuery);
      expect(() => planner.count(const CountQuery('Nope')), throwsInvalidQuery);
    });
  });

  group('AND, OR, NOT', () {
    const a = FieldWhere('name', Equals('Ada'));
    const b = FieldWhere('emailVerified', Equals(true));
    const c = FieldWhere('loginCount', Compare(ComparisonOp.gt, 5));

    test('combine and nest', () {
      expect(whereSql('User', const AndWhere([a, b])),
          '("t0"."name" = \$1 AND "t0"."emailVerified" = \$2)');
      expect(whereSql('User', const OrWhere([a, b])),
          '("t0"."name" = \$1 OR "t0"."emailVerified" = \$2)');
      expect(whereSql('User', const NotWhere(a)), 'NOT ("t0"."name" = \$1)');
      expect(
        whereSql(
            'User',
            const AndWhere([
              a,
              OrWhere([b, NotWhere(c)])
            ])),
        '("t0"."name" = \$1 AND ("t0"."emailVerified" = \$2 OR '
        'NOT ("t0"."loginCount" > \$3)))',
      );
    });

    test('parameters keep their order through nesting', () {
      expect(
        whereValues(
            'User',
            const OrWhere([
              c,
              AndWhere([b, a])
            ])),
        [5, true, 'Ada'],
      );
    });

    test('an empty AND is true and an empty OR is false', () {
      expect(whereSql('User', const AndWhere([])), 'TRUE');
      expect(whereSql('User', const OrWhere([])), 'FALSE');
    });

    test('an empty in-list inside OR keeps the other branch', () {
      expect(
        whereSql('User', const OrWhere([FieldWhere('id', InValues([])), a])),
        '(FALSE OR "t0"."name" = \$1)',
      );
    });
  });

  group('relation filters', () {
    test('some / none / every on a one-to-many relation', () {
      const published = FieldWhere('token', Equals('t'));
      expect(
        whereSql(
            'User',
            const RelationWhere(
                'sessions', RelationQuantifier.some, published)),
        'EXISTS (SELECT 1 FROM "sessions" AS "t1" WHERE '
        '("t1"."user_id" = "t0"."id" AND "t1"."token" = \$1))',
      );
      expect(
        whereSql(
            'User',
            const RelationWhere(
                'sessions', RelationQuantifier.none, published)),
        startsWith('NOT EXISTS (SELECT 1 FROM "sessions" AS "t1" WHERE '
            '("t1"."user_id" = "t0"."id" AND "t1"."token" = \$1)'),
      );
      expect(
        whereSql(
            'User',
            const RelationWhere(
                'sessions', RelationQuantifier.every, published)),
        'NOT EXISTS (SELECT 1 FROM "sessions" AS "t1" WHERE '
        '("t1"."user_id" = "t0"."id" AND NOT ("t1"."token" = \$1)))',
      );
    });

    test('some / none without a filter: has any / has none', () {
      expect(
        whereSql(
            'User', const RelationWhere('sessions', RelationQuantifier.some)),
        'EXISTS (SELECT 1 FROM "sessions" AS "t1" WHERE ("t1"."user_id" = "t0"."id"))',
      );
      expect(
        whereSql(
            'User', const RelationWhere('sessions', RelationQuantifier.none)),
        startsWith('NOT EXISTS ('),
      );
      // "Every session matches" with no condition is true for every user.
      expect(
        whereSql(
            'User', const RelationWhere('sessions', RelationQuantifier.every)),
        'NOT EXISTS (SELECT 1 FROM "sessions" AS "t1" WHERE '
        '("t1"."user_id" = "t0"."id" AND FALSE))',
      );
    });

    test('is / isNot on the side that holds the foreign key', () {
      const verified = FieldWhere('emailVerified', Equals(true));
      expect(
        whereSql('Session',
            const RelationWhere('user', RelationQuantifier.isMatch, verified)),
        'EXISTS (SELECT 1 FROM "users" AS "t1" WHERE '
        '("t1"."id" = "t0"."user_id" AND "t1"."emailVerified" = \$1))',
      );
      expect(
        whereSql(
            'Session',
            const RelationWhere(
                'user', RelationQuantifier.isNotMatch, verified)),
        startsWith('NOT EXISTS (SELECT 1 FROM "users" AS "t1"'),
      );
    });

    test('is null / isNot null: no related record / some related record', () {
      expect(
        whereSql('Appointment',
            const RelationWhere('class', RelationQuantifier.isMatch)),
        'NOT EXISTS (SELECT 1 FROM "Class" AS "t1" WHERE ("t1"."id" = "t0"."classId"))',
      );
      expect(
        whereSql('Appointment',
            const RelationWhere('class', RelationQuantifier.isNotMatch)),
        'EXISTS (SELECT 1 FROM "Class" AS "t1" WHERE ("t1"."id" = "t0"."classId"))',
      );
    });

    test('is on the side that does not hold the key (one-to-one)', () {
      expect(
        whereSql('Organization',
            const RelationWhere('taxInfo', RelationQuantifier.isNotMatch)),
        'EXISTS (SELECT 1 FROM "OrganizationTaxInfo" AS "t1" WHERE '
        '("t1"."organizationId" = "t0"."id"))',
      );
    });

    test('a composite foreign key compares every column', () {
      expect(
        whereSql('PlanMaterial',
            const RelationWhere('class', RelationQuantifier.isNotMatch)),
        'EXISTS (SELECT 1 FROM "Class" AS "t1" WHERE '
        '("t1"."id" = "t0"."classId" AND "t1"."classPlanId" = "t0"."classPlanId"))',
      );
      expect(
        whereSql(
            'Class', const RelationWhere('materials', RelationQuantifier.some)),
        'EXISTS (SELECT 1 FROM "PlanMaterial" AS "t1" WHERE '
        '("t1"."classId" = "t0"."id" AND "t1"."classPlanId" = "t0"."classPlanId"))',
      );
    });

    test('two relations between the same models use their own keys', () {
      expect(
        whereSql('Contract',
            const RelationWhere('ownedRateCards', RelationQuantifier.some)),
        contains('"t1"."ownerContractId" = "t0"."id"'),
      );
      expect(
        whereSql('RateCard',
            const RelationWhere('contracts', RelationQuantifier.some)),
        contains('"t1"."rateCardId" = "t0"."id"'),
      );
      expect(
        whereSql('Contract',
            const RelationWhere('rateCard', RelationQuantifier.isNotMatch)),
        contains('"t1"."id" = "t0"."rateCardId"'),
      );
    });

    test('self-relations: one-to-many and one-to-one', () {
      expect(
        whereSql('Payment',
            const RelationWhere('childPayments', RelationQuantifier.some)),
        'EXISTS (SELECT 1 FROM "Payment" AS "t1" WHERE '
        '("t1"."parentPaymentId" = "t0"."id"))',
      );
      expect(
        whereSql('Payment',
            const RelationWhere('refund', RelationQuantifier.isNotMatch)),
        contains('"t1"."refundOfId" = "t0"."id"'),
      );
      expect(
        whereSql('Payment',
            const RelationWhere('refundOf', RelationQuantifier.isNotMatch)),
        contains('"t1"."id" = "t0"."refundOfId"'),
      );
    });

    test('an unnamed many-to-many relation goes through _<A>To<B>', () {
      expect(
        whereSql(
            'ConsultantProfile',
            const RelationWhere('tags', RelationQuantifier.some,
                FieldWhere('name', Equals('dart')))),
        'EXISTS (SELECT 1 FROM "_ConsultantProfileToTag" AS "j2" '
        'INNER JOIN "Tag" AS "t1" ON "t1"."id" = "j2"."B" '
        'WHERE ("j2"."A" = "t0"."id" AND "t1"."name" = \$1))',
      );
      // From the other side the columns swap.
      expect(
        whereSql('Tag',
            const RelationWhere('consultantProfiles', RelationQuantifier.some)),
        'EXISTS (SELECT 1 FROM "_ConsultantProfileToTag" AS "j2" '
        'INNER JOIN "ConsultantProfile" AS "t1" ON "t1"."id" = "j2"."A" '
        'WHERE ("j2"."B" = "t0"."id"))',
      );
    });

    test('a named many-to-many relation goes through _<RelationName>', () {
      expect(
        whereSql('Topic',
            const RelationWhere('classPlans', RelationQuantifier.some)),
        'EXISTS (SELECT 1 FROM "_TopicToClassPlan" AS "j2" '
        'INNER JOIN "ClassPlan" AS "t1" ON "t1"."id" = "j2"."A" '
        'WHERE ("j2"."B" = "t0"."id"))',
      );
    });

    test('a many-to-many self-relation orders its sides by field name', () {
      // followedBy is side A: a user's own id is in A, followers are in B.
      expect(
        whereSql(
            'User', const RelationWhere('followedBy', RelationQuantifier.some)),
        'EXISTS (SELECT 1 FROM "_UserFollows" AS "j2" '
        'INNER JOIN "users" AS "t1" ON "t1"."id" = "j2"."B" '
        'WHERE ("j2"."A" = "t0"."id"))',
      );
      expect(
        whereSql(
            'User', const RelationWhere('following', RelationQuantifier.some)),
        'EXISTS (SELECT 1 FROM "_UserFollows" AS "j2" '
        'INNER JOIN "users" AS "t1" ON "t1"."id" = "j2"."A" '
        'WHERE ("j2"."B" = "t0"."id"))',
      );
    });

    test('nested relation filters get their own aliases', () {
      final sql = whereSql(
        'User',
        const RelationWhere(
          'Payment',
          RelationQuantifier.some,
          RelationWhere(
            'appointment',
            RelationQuantifier.isMatch,
            RelationWhere('class', RelationQuantifier.isMatch,
                FieldWhere('status', Equals('APPROVED'))),
          ),
        ),
      );
      expect(sql, contains('FROM "Payment" AS "t1"'));
      expect(sql, contains('FROM "Appointment" AS "t2"'));
      expect(sql, contains('FROM "Class" AS "t3"'));
      expect(sql, contains('"t2"."id" = "t1"."appointmentId"'));
      expect(sql, contains('"t3"."id" = "t2"."classId"'));
    });

    test('two relation filters side by side do not share an alias', () {
      final sql = whereSql(
        'User',
        const AndWhere([
          RelationWhere('sessions', RelationQuantifier.some),
          RelationWhere('Payment', RelationQuantifier.none),
        ]),
      );
      expect(sql, contains('"sessions" AS "t1"'));
      expect(sql, contains('"Payment" AS "t2"'));
    });

    test('the wrong kind of quantifier is refused', () {
      expect(
        () => whereSql('User',
            const RelationWhere('sessions', RelationQuantifier.isMatch)),
        throwsA(isA<InvalidQueryException>().having(
            (e) => e.message, 'message', contains('some, every or none'))),
      );
      expect(
        () => whereSql(
            'Session', const RelationWhere('user', RelationQuantifier.some)),
        throwsA(isA<InvalidQueryException>()
            .having((e) => e.message, 'message', contains('is or isNot'))),
      );
    });

    test('unknown relations and scalar fields are refused', () {
      expect(
        () => whereSql(
            'User', const RelationWhere('nope', RelationQuantifier.some)),
        throwsInvalidQuery,
      );
      expect(
        () => whereSql(
            'User', const RelationWhere('email', RelationQuantifier.some)),
        throwsA(isA<InvalidQueryException>().having(
            (e) => e.message, 'message', contains('not a relation field'))),
      );
    });
  });

  group('ordering and paging', () {
    Select find(
            {List<OrderBy> orderBy = const [], int? take, int? skip}) =>
        planner
            .findMany(planner.model('Session'),
                orderBy: orderBy, take: take, skip: skip)
            .statement;

    test('direction and nulls position are enums in the tree', () {
      final select = find(orderBy: const [
        OrderBy('expiresAt', SortDirection.desc, NullsPosition.last),
        OrderBy('userId'),
      ]);
      expect(select.orderBy.map((t) => t.direction),
          [SortDirection.desc, SortDirection.asc]);
      expect(select.orderBy.first.nulls, NullsPosition.last);
      expect(select.orderBy.last.nulls, isNull);
      expect(
        render(select).sql,
        endsWith(
            'ORDER BY "t0"."expiresAt" DESC NULLS LAST, "t0"."user_id" ASC'),
      );
    });

    test('take and skip are bound parameters', () {
      final rendered = render(find(take: 10, skip: 20));
      expect(rendered.sql, endsWith('LIMIT \$1 OFFSET \$2'));
      expect(rendered.values, [10, 20]);
    });

    test('negative take or skip is refused', () {
      expect(() => find(take: -1), throwsInvalidQuery);
      expect(() => find(skip: -1), throwsInvalidQuery);
    });

    test('sorting by an unknown or relation field is refused', () {
      expect(() => find(orderBy: const [OrderBy('nope')]), throwsInvalidQuery);
      expect(() => find(orderBy: const [OrderBy('user')]), throwsInvalidQuery);
    });
  });

  group('select lists', () {
    test('every column is named; there is no *', () {
      final select = planner.findMany(planner.model('Session')).statement;
      expect(select.columns, hasLength(5));
      expect(render(select).sql, isNot(contains('*')));
      expect(
        render(select).sql,
        'SELECT "t0"."id", "t0"."token", "t0"."user_id", "t0"."expiresAt", '
        '"t0"."ipAddress" FROM "sessions" AS "t0"',
      );
    });

    test('enum and enum-list columns are read as text', () {
      final sql = render(planner.findMany(planner.model('User')).statement).sql;
      expect(sql, contains('CAST("t0"."role" AS text)'));
      expect(sql, contains('CAST("t0"."roles" AS text[])'));
    });

    test('the plan lists the columns of a result row, in order', () {
      final plan = planner.findMany(planner.model('Session'));
      expect(plan.columns.map((c) => c.name),
          ['id', 'token', 'userId', 'expiresAt', 'ipAddress']);
    });

    test('count selects COUNT(*) and nothing else', () {
      final plan = planner.count(const CountQuery('User',
          where: FieldWhere('emailVerified', Equals(true))));
      expect(
        render(plan.statement).sql,
        'SELECT COUNT(*) FROM "users" AS "t0" WHERE "t0"."emailVerified" = \$1',
      );
      expect(plan.columns, isEmpty);
    });
  });

  group('create', () {
    test('fills cuid, uuid and @updatedAt on the client', () {
      final rendered = render(planner
          .create(const CreateQuery('User',
              data: {'name': 'Ada', 'email': 'ada@example.com'}))
          .statement);
      expect(
        rendered.sql,
        startsWith('INSERT INTO "users" ("id", "name", "email", "updatedAt") '
            'VALUES (\$1, \$2, \$3, \$4) RETURNING "id", "name", "email"'),
      );
      expect(rendered.values, ['cuid-1', 'Ada', 'ada@example.com', fixedNow]);

      final session = render(planner
          .create(CreateQuery('Session', data: {
            'token': 't',
            'userId': 'u1',
            'expiresAt': DateTime.utc(2031),
          }))
          .statement);
      expect(session.values.first, 'uuid-1');
      expect(session.sql, contains('("id", "token", "user_id", "expiresAt")'));
    });

    test('real ids have the right shape', () {
      final real = QueryPlanner(schema: fixtureMeta, dialect: dialect);
      final user = render(real
          .create(
              const CreateQuery('User', data: {'name': 'A', 'email': 'a@b.c'}))
          .statement);
      expect(Cuid.isCuid(user.values.first! as String), isTrue);
      final session = render(real
          .create(CreateQuery('Session', data: {
            'token': 't',
            'userId': 'u1',
            'expiresAt': DateTime.utc(2031),
          }))
          .statement);
      expect(Uuid.isV4(session.values.first! as String), isTrue);
    });

    test('a caller-supplied id or timestamp wins', () {
      final at = DateTime.utc(2020);
      final rendered = render(planner
          .create(CreateQuery('User', data: {
            'id': 'mine',
            'name': 'Ada',
            'email': 'a@b.c',
            'updatedAt': at,
          }))
          .statement);
      expect(rendered.values, ['mine', 'Ada', 'a@b.c', at]);
    });

    test('columns the database fills are left out', () {
      // createdAt (now()), emailVerified (false), role, roles, interests and
      // loginCount have database defaults; bio, about, dateOfBirth are
      // nullable.
      final insert = planner
          .create(
              const CreateQuery('User', data: {'name': 'A', 'email': 'a@b.c'}))
          .statement;
      expect(insert.columns, ['id', 'name', 'email', 'updatedAt']);
    });

    test('dbgenerated and autoincrement ids are left to the database', () {
      final material = planner
          .create(const CreateQuery('PlanMaterial', data: {'title': 'T'}))
          .statement;
      expect(material.columns, ['title']);
      final tag = planner
          .create(const CreateQuery('Tag', data: {'name': 'dart'}))
          .statement;
      expect(tag.columns, ['name']);
    });

    test('a primary key without a default must be given', () {
      expect(
        () => planner.create(const CreateQuery('EmailSuppression', data: {})),
        throwsA(isA<RequiredFieldException>()
            .having((e) => e.field, 'field', 'email')
            .having((e) => e.model, 'model', 'EmailSuppression')),
      );
      final insert = planner
          .create(
              const CreateQuery('EmailSuppression', data: {'email': 'a@b.c'}))
          .statement;
      expect(insert.columns, ['email']);

      // A foreign key used as the primary key.
      expect(
        () =>
            planner.create(const CreateQuery('OrganizationTaxInfo', data: {})),
        throwsRequired,
      );
      expect(
        planner
            .create(const CreateQuery('OrganizationTaxInfo',
                data: {'organizationId': 'o1'}))
            .statement
            .columns,
        ['organizationId'],
      );
    });

    test('a missing required field is refused before any SQL', () {
      expect(
        () => planner.create(const CreateQuery('User', data: {'name': 'Ada'})),
        throwsA(isA<RequiredFieldException>()
            .having((e) => e.field, 'field', 'email')),
      );
    });

    test(
        'null for a required field is refused; for a nullable one it is stored',
        () {
      expect(
        () => planner.create(
            const CreateQuery('User', data: {'name': null, 'email': 'a@b.c'})),
        throwsRequired,
      );
      final rendered = render(planner
          .create(const CreateQuery('User',
              data: {'name': 'A', 'email': 'a@b.c', 'bio': null}))
          .statement);
      expect(rendered.sql, contains('"bio"'));
      expect(rendered.values, contains(null));
    });

    test('unknown fields and relation fields in data are refused', () {
      expect(
        () => planner.create(const CreateQuery('User',
            data: {'name': 'A', 'email': 'a@b.c', 'nope': 1})),
        throwsInvalidQuery,
      );
      expect(
        () => planner.create(const CreateQuery('User',
            data: {'name': 'A', 'email': 'a@b.c', 'sessions': []})),
        throwsA(isA<InvalidQueryException>()
            .having((e) => e.message, 'message', contains('Nested writes'))),
      );
    });

    test('a row made only of defaults', () {
      // model Counter { id Int @id @default(autoincrement())
      //                 n  Int @default(0) }
      const meta = SchemaMeta(models: [
        ModelMeta(
          name: 'Counter',
          table: 'Counter',
          columns: [
            ColumnMeta(
              name: 'id',
              column: 'id',
              kind: ScalarKind.int,
              hasDatabaseDefault: true,
            ),
            ColumnMeta(
              name: 'n',
              column: 'n',
              kind: ScalarKind.int,
              hasDatabaseDefault: true,
            ),
          ],
          primaryKey: ['id'],
        ),
      ]);
      final insert = fixturePlanner(meta: meta)
          .create(const CreateQuery('Counter', data: {}))
          .statement;
      expect(render(insert).sql,
          'INSERT INTO "Counter" DEFAULT VALUES RETURNING "id", "n"');
    });

    test('client-side defaults this runtime cannot make must be supplied', () {
      // model Thing { id  String @id @default(uuid(7))
      //               ref String @default(nanoid()) }
      // (uuid(7) and nanoid() are what the generator marks `unsupported`;
      // packages/generator/test/schema_bridge_test.dart covers that mapping.)
      const meta = SchemaMeta(models: [
        ModelMeta(
          name: 'Thing',
          table: 'Thing',
          columns: [
            ColumnMeta(
              name: 'id',
              column: 'id',
              kind: ScalarKind.string,
              generated: GeneratedValue.unsupported,
            ),
            ColumnMeta(
              name: 'ref',
              column: 'ref',
              kind: ScalarKind.string,
              generated: GeneratedValue.unsupported,
            ),
          ],
          primaryKey: ['id'],
        ),
      ]);
      final planner = fixturePlanner(meta: meta);
      expect(
        () => planner.create(const CreateQuery('Thing', data: {})),
        throwsA(isA<RequiredFieldException>()
            .having((e) => e.message, 'message', contains('uuid(7)'))),
      );
      expect(
        planner
            .create(const CreateQuery('Thing', data: {'id': 'a', 'ref': 'b'}))
            .statement
            .columns,
        ['id', 'ref'],
      );
    });

    test('values are typed by their column', () {
      final rendered = render(planner
          .create(CreateQuery('Payment', data: {
            'userId': 'u1',
            'amountPaise': BigInt.from(49900),
            'currency': 'USD',
          }))
          .statement);
      final byValue = {
        for (final p in rendered.parameters) p.value: p.type,
      };
      expect(byValue[49900], const WireType(WireBase.int8));
      expect(byValue['USD'], const WireType(WireBase.text));
      expect(rendered.sql, contains('CAST(\$4 AS "Currency")'));
    });
  });

  group('update', () {
    test('sets the given fields and stamps @updatedAt', () {
      final rendered = render(planner
          .update(const UpdateQuery('User',
              where: UniqueWhere({'id': 'u1'}), data: {'name': 'Grace'}))!
          .statement);
      expect(
        rendered.sql,
        startsWith('UPDATE "users" AS "t0" SET "name" = \$1, "updatedAt" = \$2 '
            'WHERE ("t0"."id" = \$3) RETURNING "t0"."id"'),
      );
      expect(rendered.values, ['Grace', fixedNow, 'u1']);
    });

    test('an explicit @updatedAt value is kept', () {
      final at = DateTime.utc(2001);
      final update = planner
          .update(UpdateQuery('User',
              where: const UniqueWhere({'id': 'u1'}), data: {'updatedAt': at}))!
          .statement;
      expect(update.set, hasLength(1));
      expect(render(update).values.first, at);
    });

    test('null clears a nullable field and is refused for a required one', () {
      final rendered = render(planner
          .update(const UpdateQuery('User',
              where: UniqueWhere({'id': 'u1'}), data: {'bio': null}))!
          .statement);
      expect(rendered.sql, contains('"bio" = \$1'));
      expect(rendered.values.first, isNull);

      expect(
        () => planner.update(const UpdateQuery('User',
            where: UniqueWhere({'id': 'u1'}), data: {'name': null})),
        throwsRequired,
      );
    });

    test('no data means no statement', () {
      expect(
        planner.update(const UpdateQuery('User',
            where: UniqueWhere({'id': 'u1'}), data: {})),
        isNull,
      );
    });

    test('the predicate of a unique update is its key', () {
      final update = planner
          .update(const UpdateQuery('OrgInvoiceCounter',
              where: UniqueWhere({'organizationId': 'o1', 'fiscalYear': 2030}),
              data: {'next': 2}))!
          .statement;
      expect(
        render(update).sql,
        contains(
            'WHERE ("t0"."organizationId" = \$2 AND "t0"."fiscalYear" = \$3)'),
      );
    });

    test('unknown and relation fields in data are refused', () {
      expect(
        () => planner.update(const UpdateQuery('User',
            where: UniqueWhere({'id': 'u1'}), data: {'nope': 1})),
        throwsInvalidQuery,
      );
      expect(
        () => planner.update(const UpdateQuery('User',
            where: UniqueWhere({'id': 'u1'}), data: {'profile': null})),
        throwsInvalidQuery,
      );
    });
  });

  group('updateMany and deleteMany', () {
    test('without a filter the tree says "every row" explicitly', () {
      final update = planner
          .updateMany(
              const UpdateManyQuery('User', data: {'emailVerified': true}))!
          .statement;
      expect(update.where, same(SqlExpr.all));
      expect(render(update).sql, endsWith('WHERE TRUE'));

      final delete =
          planner.deleteMany(const DeleteManyQuery('Session')).statement;
      expect(delete.where, same(SqlExpr.all));
      expect(render(delete).sql, 'DELETE FROM "sessions" AS "t0" WHERE TRUE');
    });

    test('with a filter', () {
      final rendered = render(planner
          .deleteMany(DeleteManyQuery('Session',
              where: FieldWhere(
                  'expiresAt', Compare(ComparisonOp.lt, DateTime.utc(2030)))))
          .statement);
      expect(rendered.sql,
          'DELETE FROM "sessions" AS "t0" WHERE "t0"."expiresAt" < \$1');
    });

    test('a relation filter can address the updated table', () {
      final rendered = render(planner
          .updateMany(const UpdateManyQuery('User',
              where: RelationWhere('sessions', RelationQuantifier.none),
              data: {'emailVerified': false}))!
          .statement);
      expect(rendered.sql, startsWith('UPDATE "users" AS "t0" SET'));
      expect(rendered.sql, contains('"t1"."user_id" = "t0"."id"'));
    });

    test('bulk statements return no rows', () {
      expect(
        planner
            .updateMany(const UpdateManyQuery('User', data: {'name': 'x'}))!
            .statement
            .returning,
        isEmpty,
      );
      expect(
          planner.deleteMany(const DeleteManyQuery('User')).statement.returning,
          isEmpty);
    });
  });

  group('delete', () {
    test('is one statement that returns the deleted row', () {
      final rendered = render(planner
          .delete(
              const DeleteQuery('Session', where: UniqueWhere({'id': 's1'})))
          .statement);
      expect(
        rendered.sql,
        'DELETE FROM "sessions" AS "t0" WHERE ("t0"."id" = \$1) '
        'RETURNING "t0"."id", "t0"."token", "t0"."user_id", "t0"."expiresAt", '
        '"t0"."ipAddress"',
      );
      expect(rendered.values, ['s1']);
    });
  });

  group('upsert', () {
    test('inserts with the key from where and conflicts on that key', () {
      // 1.x ignored the values in `where`: only its field names were used.
      final rendered = render(planner
          .upsert(const UpsertQuery(
            'EmailSuppression',
            where: UniqueWhere({'email': 'a@b.c'}),
            create: {'reason': 'bounce'},
            update: {'reason': 'complaint'},
          ))
          .statement);
      expect(
        rendered.sql,
        'INSERT INTO "EmailSuppression" ("email", "reason") VALUES (\$1, \$2) '
        'ON CONFLICT ("email") DO UPDATE SET "reason" = \$3 '
        'RETURNING "email", "reason", "createdAt"',
      );
      expect(rendered.values, ['a@b.c', 'bounce', 'complaint']);
    });

    test('a compound key conflicts on all of its columns', () {
      final insert = planner
          .upsert(const UpsertQuery(
            'OrgInvoiceCounter',
            where: UniqueWhere({'organizationId': 'o1', 'fiscalYear': 2030}),
            create: {'next': 1},
            update: {'next': 2},
          ))
          .statement;
      expect(insert.onConflict!.target, ['organizationId', 'fiscalYear']);
      expect(insert.columns, ['organizationId', 'fiscalYear', 'next']);
    });

    test('create may repeat the key, but not contradict it', () {
      expect(
        planner
            .upsert(const UpsertQuery(
              'EmailSuppression',
              where: UniqueWhere({'email': 'a@b.c'}),
              create: {'email': 'a@b.c'},
              update: {},
            ))
            .statement
            .columns,
        ['email'],
      );
      expect(
        () => planner.upsert(const UpsertQuery(
          'EmailSuppression',
          where: UniqueWhere({'email': 'a@b.c'}),
          create: {'email': 'other@b.c'},
          update: {},
        )),
        throwsA(isA<InvalidQueryException>()
            .having((e) => e.message, 'message', contains('same row'))),
      );
    });

    test('the update arm stamps @updatedAt; the create arm fills defaults', () {
      final rendered = render(planner
          .upsert(const UpsertQuery(
            'User',
            where: UniqueWhere({'email': 'a@b.c'}),
            create: {'name': 'Ada'},
            update: {'name': 'Grace'},
          ))
          .statement);
      expect(
        rendered.sql,
        startsWith('INSERT INTO "users" ("id", "name", "email", "updatedAt") '
            'VALUES (\$1, \$2, \$3, \$4) ON CONFLICT ("email") '
            'DO UPDATE SET "name" = \$5, "updatedAt" = \$6 RETURNING'),
      );
      expect(rendered.values,
          ['cuid-1', 'Ada', 'a@b.c', fixedNow, 'Grace', fixedNow]);
    });

    test('an empty update still returns the existing row', () {
      final rendered = render(planner
          .upsert(const UpsertQuery(
            'EmailSuppression',
            where: UniqueWhere({'email': 'a@b.c'}),
            create: {},
            update: {},
          ))
          .statement);
      expect(rendered.sql,
          contains('DO UPDATE SET "email" = "excluded"."email" RETURNING'));
    });

    test('required fields of the create arm are still required', () {
      expect(
        () => planner.upsert(const UpsertQuery(
          'User',
          where: UniqueWhere({'email': 'a@b.c'}),
          create: {},
          update: {},
        )),
        throwsRequired,
      );
    });
  });

  group('relation loading', () {
    test('one-to-many: children by their foreign key, for all parents', () {
      final user = planner.model('User');
      final plan = planner.loadRelation(user, user.relation('sessions')!, [
        ['u1'],
        ['u2'],
      ]);
      final rendered = render(plan.statement);
      expect(
        rendered.sql,
        'SELECT "t0"."id", "t0"."token", "t0"."user_id", "t0"."expiresAt", '
        '"t0"."ipAddress" FROM "sessions" AS "t0" WHERE ("t0"."user_id" IN (\$1, \$2))',
      );
      expect(rendered.values, ['u1', 'u2']);
      expect(plan.keyColumns.single.name, 'userId');
      expect(plan.keyOffsets, [2]);
      expect(plan.target.name, 'Session');
    });

    test('to-one from the key-holding side: targets by the referenced column',
        () {
      final session = planner.model('Session');
      final plan = planner.loadRelation(session, session.relation('user')!, [
        ['u1'],
      ]);
      expect(
          render(plan.statement).sql, endsWith('WHERE ("t0"."id" IN (\$1))'));
      expect(plan.keyColumns.single.name, 'id');
    });

    test('a composite key uses row values', () {
      final cls = planner.model('Class');
      final plan = planner.loadRelation(cls, cls.relation('materials')!, [
        ['c1', 'p1'],
        ['c2', 'p2'],
      ]);
      final rendered = render(plan.statement);
      expect(
        rendered.sql,
        endsWith('WHERE (("t0"."classId", "t0"."classPlanId") IN '
            '((\$1, \$2), (\$3, \$4)))'),
      );
      expect(rendered.values, ['c1', 'p1', 'c2', 'p2']);
      expect(plan.keyColumns.map((c) => c.name), ['classId', 'classPlanId']);
    });

    test('many-to-many: through the join table, parent key first', () {
      final plan = planner.loadRelation(
        planner.model('Topic'),
        planner.model('Topic').relation('classPlans')!,
        [
          ['t1'],
        ],
      );
      expect(
        render(plan.statement).sql,
        'SELECT "j0"."B", "t0"."id", "t0"."title", "t0"."consultantProfileId", '
        '"t0"."priceExclusive" FROM "_TopicToClassPlan" AS "j0" '
        'INNER JOIN "ClassPlan" AS "t0" ON "t0"."id" = "j0"."A" '
        'WHERE ("j0"."B" IN (\$1))',
      );
      expect(plan.keyOffsets, isNull);
    });

    test('a filter and an order on the related records', () {
      final user = planner.model('User');
      final plan = planner.loadRelation(
        user,
        user.relation('sessions')!,
        [
          ['u1'],
        ],
        where: FieldWhere(
            'expiresAt', Compare(ComparisonOp.gt, DateTime.utc(2030))),
        orderBy: const [OrderBy('expiresAt', SortDirection.desc)],
      );
      expect(
        render(plan.statement).sql,
        endsWith('WHERE ("t0"."user_id" IN (\$1) AND "t0"."expiresAt" > \$2) '
            'ORDER BY "t0"."expiresAt" DESC'),
      );
    });
  });
}
