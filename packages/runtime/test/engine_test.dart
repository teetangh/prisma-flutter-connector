/// The engine: executing plans, decoding rows, loading relations, running
/// transactions. A scripted adapter stands in for the database.
library;

import 'package:decimal/decimal.dart';
import 'package:pfc_runtime/pfc_runtime.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

/// A row of the fixture's `sessions` table as the driver would return it.
List<Object?> sessionRow(String id, String userId) =>
    [id, 'token-$id', userId, DateTime.utc(2031), null];

/// A row of `users`, in column order.
List<Object?> userRow(String id, {String role = 'CONSULTEE'}) => [
      id,
      'Name $id',
      '$id@example.com',
      false,
      null,
      null,
      null,
      role,
      <Object?>['CONSULTEE'],
      <Object?>[],
      0,
      DateTime.utc(2030),
      DateTime.utc(2030),
    ];

void main() {
  group('reads', () {
    test('findMany decodes rows by field name and column type', () async {
      final (engine, adapter) = fixtureEngine();
      adapter.answer([
        [
          'p1',
          'u1',
          null,
          49900,
          'USD',
          '83.123456',
          null,
          null,
          DateTime.utc(2030, 5),
        ],
      ]);

      final rows = await engine.findMany(const FindManyQuery('Payment'));
      final row = rows.single;
      expect(row['id'], 'p1');
      expect(row['amountPaise'], BigInt.from(49900));
      expect(row['amountPaise'], isA<BigInt>());
      expect(row['currency'], 'USD');
      expect(row['exchangeRateAtCheckout'], Decimal.parse('83.123456'));
      expect(row['appointmentId'], isNull);
      expect(row['createdAt'], DateTime.utc(2030, 5));
      expect(row.keys, [
        'id',
        'userId',
        'appointmentId',
        'amountPaise',
        'currency',
        'exchangeRateAtCheckout',
        'parentPaymentId',
        'refundOfId',
        'createdAt',
      ]);
    });

    test('enum labels become value names; mapped columns keep field names',
        () async {
      final (engine, adapter) = fixtureEngine();
      adapter.answer([
        ['a1', null, 'in-progress', null],
      ]);
      final row =
          (await engine.findMany(const FindManyQuery('Appointment'))).single;
      expect(row['status'], 'IN_PROGRESS');
      expect(row.containsKey('requestStatus'), isFalse);
    });

    test('an unknown enum label fails by default and passes through on request',
        () async {
      final (strict, strictAdapter) = fixtureEngine();
      strictAdapter.answer([
        ['a1', null, 'archived', null],
      ]);
      await expectLater(
        strict.findMany(const FindManyQuery('Appointment')),
        throwsA(isA<InvalidFieldValueException>()
            .having((e) => e.field, 'field', 'status')),
      );

      final (lenient, lenientAdapter) = fixtureEngine(
        codec: const ValueCodec(unknownEnumValue: UnknownEnumValue.passThrough),
      );
      lenientAdapter.answer([
        ['a1', null, 'archived', null],
      ]);
      final row =
          (await lenient.findMany(const FindManyQuery('Appointment'))).single;
      expect(row['status'], 'archived');
    });

    test('findUnique returns the row or null', () async {
      final (engine, adapter) = fixtureEngine();
      adapter.answer([sessionRow('s1', 'u1')]);
      final found = await engine.findUnique(
          const FindUniqueQuery('Session', where: UniqueWhere({'id': 's1'})));
      expect(found!['token'], 'token-s1');

      final missing = await engine.findUnique(
          const FindUniqueQuery('Session', where: UniqueWhere({'id': 'nope'})));
      expect(missing, isNull);
    });

    test('findFirst asks for one row', () async {
      final (engine, adapter) = fixtureEngine();
      adapter.answer([sessionRow('s1', 'u1')]);
      final row = await engine.findFirst(const FindFirstQuery('Session',
          orderBy: [OrderBy('expiresAt', SortDirection.desc)], skip: 2));
      expect(row!['id'], 's1');
      expect(adapter.sql.single, endsWith('LIMIT \$1 OFFSET \$2'));
      expect(adapter.statements.single.values, [1, 2]);
    });

    test('count returns the number', () async {
      final (engine, adapter) = fixtureEngine();
      adapter.answer([
        [42],
      ]);
      expect(await engine.count(const CountQuery('User')), 42);
    });

    test('a bad unique key never reaches the adapter', () async {
      final (engine, adapter) = fixtureEngine();
      await expectLater(
        engine
            .findUnique(const FindUniqueQuery('User', where: UniqueWhere({}))),
        throwsA(isA<InvalidWhereUniqueException>()),
      );
      expect(adapter.statements, isEmpty);
    });
  });

  group('writes', () {
    test('create returns the inserted row', () async {
      final (engine, adapter) = fixtureEngine();
      adapter.answer([userRow('cuid-1')]);
      final row = await engine.create(const CreateQuery('User',
          data: {'name': 'Ada', 'email': 'ada@example.com'}));
      expect(row['id'], 'cuid-1');
      expect(row['roles'], ['CONSULTEE']);
      expect(adapter.sql.single, startsWith('INSERT INTO "users"'));
      expect(adapter.statements.single.values,
          ['cuid-1', 'Ada', 'ada@example.com', fixedNow]);
    });

    test('update returns the updated row in one statement', () async {
      final (engine, adapter) = fixtureEngine();
      adapter.answer([userRow('u1')]);
      final row = await engine.update(const UpdateQuery('User',
          where: UniqueWhere({'id': 'u1'}), data: {'name': 'Grace'}));
      expect(row['id'], 'u1');
      expect(adapter.statements, hasLength(1));
      expect(adapter.sql.single, startsWith('UPDATE "users" AS "t0" SET'));
      expect(adapter.sql.single, contains(' RETURNING '));
    });

    test('update of a missing row throws RecordNotFoundException', () async {
      final (engine, _) = fixtureEngine();
      await expectLater(
        engine.update(const UpdateQuery('User',
            where: UniqueWhere({'id': 'nope'}), data: {'name': 'x'})),
        throwsA(isA<RecordNotFoundException>()
            .having((e) => e.model, 'model', 'User')
            .having((e) => e.where, 'where', {'id': 'nope'})),
      );
    });

    test('update with no data reads the row instead', () async {
      final (engine, adapter) = fixtureEngine();
      adapter.answer([userRow('u1')]);
      final row = await engine.update(const UpdateQuery('User',
          where: UniqueWhere({'id': 'u1'}), data: {}));
      expect(row['id'], 'u1');
      expect(adapter.sql.single, startsWith('SELECT '));

      await expectLater(
        engine.update(const UpdateQuery('User',
            where: UniqueWhere({'id': 'gone'}), data: {})),
        throwsA(isA<RecordNotFoundException>()),
      );
    });

    test('delete is one statement and returns the deleted row', () async {
      final (engine, adapter) = fixtureEngine();
      adapter.answer([sessionRow('s1', 'u1')]);
      final row = await engine.delete(
          const DeleteQuery('Session', where: UniqueWhere({'id': 's1'})));
      expect(row['id'], 's1');
      expect(adapter.statements, hasLength(1));
      expect(adapter.sql.single, startsWith('DELETE FROM "sessions"'));
    });

    test('delete of a missing row throws RecordNotFoundException', () async {
      final (engine, _) = fixtureEngine();
      await expectLater(
        engine.delete(
            const DeleteQuery('Session', where: UniqueWhere({'id': 'nope'}))),
        throwsA(isA<RecordNotFoundException>()),
      );
    });

    test('updateMany and deleteMany return the affected row count', () async {
      final (engine, adapter) = fixtureEngine();
      adapter.answer([], affectedRows: 7);
      expect(
        await engine.updateMany(
            const UpdateManyQuery('User', data: {'emailVerified': true})),
        7,
      );
      adapter.answer([], affectedRows: 3);
      expect(await engine.deleteMany(const DeleteManyQuery('Session')), 3);
    });

    test('updateMany with no data counts the matching rows', () async {
      final (engine, adapter) = fixtureEngine();
      adapter.answer([
        [5],
      ]);
      expect(
          await engine.updateMany(const UpdateManyQuery('User', data: {})), 5);
      expect(adapter.sql.single, startsWith('SELECT COUNT(*)'));
    });

    test('upsert is one statement', () async {
      final (engine, adapter) = fixtureEngine();
      adapter.answer([
        ['a@b.c', 'bounce', DateTime.utc(2030)],
      ]);
      final row = await engine.upsert(const UpsertQuery(
        'EmailSuppression',
        where: UniqueWhere({'email': 'a@b.c'}),
        create: {'reason': 'bounce'},
        update: {'reason': 'complaint'},
      ));
      expect(row['reason'], 'bounce');
      expect(adapter.statements, hasLength(1));
      expect(adapter.sql.single, contains('ON CONFLICT ("email") DO UPDATE'));
    });

    test('a refused write never reaches the adapter', () async {
      final (engine, adapter) = fixtureEngine();
      await expectLater(
        engine.update(const UpdateQuery('User',
            where: UniqueWhere({}), data: {'name': 'x'})),
        throwsA(isA<InvalidWhereUniqueException>()),
      );
      await expectLater(
        engine.delete(const DeleteQuery('User', where: UniqueWhere({}))),
        throwsA(isA<InvalidWhereUniqueException>()),
      );
      await expectLater(
        engine.create(const CreateQuery('User', data: {'name': 'x'})),
        throwsA(isA<RequiredFieldException>()),
      );
      await expectLater(
        engine.create(
          const CreateQuery('User', data: {'name': 1, 'email': 'a@b.c'}),
        ),
        throwsA(isA<InvalidFieldValueException>()),
      );
      expect(adapter.statements, isEmpty);
    });

    test('an adapter error is passed on unchanged', () async {
      final (engine, adapter) = fixtureEngine();
      adapter.failNext =
          const UniqueConstraintException('duplicate', constraintName: 'u');
      await expectLater(
        engine.create(
            const CreateQuery('User', data: {'name': 'A', 'email': 'a@b.c'})),
        throwsA(isA<UniqueConstraintException>()),
      );
    });
  });

  group('include', () {
    test('one-to-many: one extra query for all parents', () async {
      final (engine, adapter) = fixtureEngine();
      adapter
        ..answer([userRow('u1'), userRow('u2'), userRow('u3')])
        ..answer([
          sessionRow('s1', 'u1'),
          sessionRow('s2', 'u2'),
          sessionRow('s3', 'u1'),
        ]);

      final users = await engine.findMany(const FindManyQuery('User',
          include: Include({'sessions': IncludeRelation()})));

      expect(adapter.statements, hasLength(2));
      expect(adapter.sql[1], contains('FROM "sessions" AS "t0"'));
      expect(adapter.sql[1],
          endsWith('WHERE ("t0"."user_id" IN (\$1, \$2, \$3))'));
      expect(adapter.statements[1].values, ['u1', 'u2', 'u3']);

      List<String> sessionsOf(int i) => [
            for (final s in users[i]['sessions']! as List<Row>)
              s['id']! as String,
          ];
      expect(sessionsOf(0), ['s1', 's3']);
      expect(sessionsOf(1), ['s2']);
      // A parent without children gets an empty list, not null.
      expect(users[2]['sessions'], isEmpty);
    });

    test('to-one from the key-holding side; parents share one lookup',
        () async {
      final (engine, adapter) = fixtureEngine();
      adapter
        ..answer([
          sessionRow('s1', 'u1'),
          sessionRow('s2', 'u1'),
          sessionRow('s3', 'u2'),
        ])
        ..answer([userRow('u1'), userRow('u2')]);

      final sessions = await engine.findMany(const FindManyQuery('Session',
          include: Include({'user': IncludeRelation()})));

      // Two distinct users are asked for once each.
      expect(adapter.statements[1].values, ['u1', 'u2']);
      expect((sessions[0]['user']! as Row)['id'], 'u1');
      expect((sessions[1]['user']! as Row)['id'], 'u1');
      expect((sessions[2]['user']! as Row)['id'], 'u2');
    });

    test(
        'an optional to-one relation with a null key is null, and is not '
        'looked up', () async {
      final (engine, adapter) = fixtureEngine();
      adapter.answer([
        ['a1', null, 'PENDING', null],
        ['a2', null, 'PENDING', null],
      ]);
      final rows = await engine.findMany(const FindManyQuery('Appointment',
          include: Include({'class': IncludeRelation()})));
      expect(rows.map((r) => r['class']), [null, null]);
      // No parent has a key, so there is nothing to ask the database.
      expect(adapter.statements, hasLength(1));
    });

    test('one-to-one from the side without the key', () async {
      final (engine, adapter) = fixtureEngine();
      adapter
        ..answer([
          ['o1', 'Org One'],
          ['o2', 'Org Two'],
        ])
        ..answer([
          ['o2', 'GSTIN2'],
        ]);
      final orgs = await engine.findMany(const FindManyQuery('Organization',
          include: Include({'taxInfo': IncludeRelation()})));
      expect(adapter.sql[1], contains('"t0"."organizationId" IN (\$1, \$2)'));
      expect(orgs[0]['taxInfo'], isNull);
      expect((orgs[1]['taxInfo']! as Row)['gstin'], 'GSTIN2');
    });

    test('a composite foreign key matches on every column', () async {
      final (engine, adapter) = fixtureEngine();
      adapter
        ..answer([
          ['c1', 'p1', 'PENDING', DateTime.utc(2030), null],
          ['c2', 'p1', 'PENDING', DateTime.utc(2030), null],
        ])
        ..answer([
          ['m1', 'c1', 'p1', 'One', null, <String, Object?>{}],
          ['m2', 'c2', 'p1', 'Two', null, <String, Object?>{}],
          ['m3', 'c1', 'p1', 'Three', null, <String, Object?>{}],
        ]);
      final classes = await engine.findMany(const FindManyQuery('Class',
          include: Include({'materials': IncludeRelation()})));

      expect(
          adapter.sql[1],
          contains(
              '("t0"."classId", "t0"."classPlanId") IN ((\$1, \$2), (\$3, \$4))'));
      expect(adapter.statements[1].values, ['c1', 'p1', 'c2', 'p1']);
      expect((classes[0]['materials']! as List).length, 2);
      expect((classes[1]['materials']! as List).length, 1);
    });

    test('many-to-many: through the join table, grouped by the parent key',
        () async {
      final (engine, adapter) = fixtureEngine();
      adapter
        ..answer([
          ['p1', 'Plan One', 'cp1', 0],
          ['p2', 'Plan Two', 'cp1', 0],
        ])
        ..answer([
          // parent key (join column), then the Topic columns
          ['p1', 't1', 'Dart'],
          ['p2', 't1', 'Dart'],
          ['p1', 't2', 'SQL'],
        ]);
      final plans = await engine.findMany(const FindManyQuery('ClassPlan',
          include: Include({'topics': IncludeRelation()})));

      expect(
        adapter.sql[1],
        'SELECT "j0"."A", "t0"."id", "t0"."name" FROM "_TopicToClassPlan" AS "j0" '
        'INNER JOIN "Topic" AS "t0" ON "t0"."id" = "j0"."B" '
        'WHERE ("j0"."A" IN (\$1, \$2))',
      );
      List<Object?> topics(int i) =>
          [for (final t in plans[i]['topics']! as List<Row>) t['name']];
      expect(topics(0), ['Dart', 'SQL']);
      expect(topics(1), ['Dart']);
      // The join column is not part of the related row.
      expect((plans[0]['topics']! as List<Row>).first.keys, ['id', 'name']);
    });

    test('a many-to-many self-relation uses the right column for each side',
        () async {
      final (engine, adapter) = fixtureEngine();
      adapter
        ..answer([userRow('u1')])
        ..answer([
          ['u1', ...userRow('u2')],
        ])
        ..answer([
          ['u1', ...userRow('u3')],
        ]);
      final user = (await engine.findMany(const FindManyQuery('User',
              include: Include({
                'followedBy': IncludeRelation(),
                'following': IncludeRelation(),
              }))))
          .single;

      // followedBy is side A: own id in A, the others in B.
      expect(adapter.sql[1], contains('SELECT "j0"."A", '));
      expect(adapter.sql[1], contains('ON "t0"."id" = "j0"."B"'));
      expect(adapter.sql[2], contains('SELECT "j0"."B", '));
      expect(adapter.sql[2], contains('ON "t0"."id" = "j0"."A"'));
      expect(((user['followedBy']! as List<Row>).single)['id'], 'u2');
      expect(((user['following']! as List<Row>).single)['id'], 'u3');
    });

    test('nested includes: one query per relation per level', () async {
      final (engine, adapter) = fixtureEngine();
      adapter
        ..answer([userRow('u1'), userRow('u2')])
        ..answer([
          ['p1', 'u1', 'a1', 100, 'INR', null, null, null, DateTime.utc(2030)],
          ['p2', 'u2', 'a1', 200, 'INR', null, null, null, DateTime.utc(2030)],
          ['p3', 'u1', null, 300, 'INR', null, null, null, DateTime.utc(2030)],
        ])
        ..answer([
          ['a1', 'c1', 'APPROVED', null],
        ])
        ..answer([
          ['c1', 'cp1', 'PENDING', DateTime.utc(2030), null],
        ]);

      final users = await engine.findMany(const FindManyQuery(
        'User',
        include: Include({
          'Payment': IncludeRelation(
            include: Include({
              'appointment': IncludeRelation(
                include: Include({'class': IncludeRelation()}),
              ),
            }),
          ),
        }),
      ));

      // users, payments, appointments, classes: four statements in total,
      // however many rows there are.
      expect(adapter.statements, hasLength(4));
      expect(adapter.statements[2].values, ['a1']);
      final payments = users[0]['Payment']! as List<Row>;
      expect(payments.map((p) => p['id']), ['p1', 'p3']);
      final appointment = payments.first['appointment']! as Row;
      expect((appointment['class']! as Row)['id'], 'c1');
      expect(payments.last['appointment'], isNull);
    });

    test('filter and order apply to the related rows', () async {
      final (engine, adapter) = fixtureEngine();
      adapter.answer([userRow('u1')]);
      await engine.findMany(FindManyQuery(
        'User',
        include: Include({
          'sessions': IncludeRelation(
            where: FieldWhere(
                'expiresAt', Compare(ComparisonOp.gt, DateTime.utc(2030))),
            orderBy: const [OrderBy('expiresAt', SortDirection.desc)],
          ),
        }),
      ));
      expect(
        adapter.sql[1],
        endsWith('WHERE ("t0"."user_id" IN (\$1) AND "t0"."expiresAt" > \$2) '
            'ORDER BY "t0"."expiresAt" DESC'),
      );
    });

    test('no parents, no extra queries', () async {
      final (engine, adapter) = fixtureEngine();
      final users = await engine.findMany(const FindManyQuery('User',
          include: Include({'sessions': IncludeRelation()})));
      expect(users, isEmpty);
      expect(adapter.statements, hasLength(1));
    });

    test('many parents are loaded in batches', () async {
      final (engine, adapter) = fixtureEngine(maxKeysPerRelationQuery: 2);
      adapter
        ..answer([for (var i = 1; i <= 5; i++) userRow('u$i')])
        ..answer([sessionRow('s1', 'u1')])
        ..answer([sessionRow('s3', 'u3'), sessionRow('s4', 'u4')])
        ..answer([]);
      final users = await engine.findMany(const FindManyQuery('User',
          include: Include({'sessions': IncludeRelation()})));

      expect(adapter.statements, hasLength(4));
      expect(adapter.statements[1].values, ['u1', 'u2']);
      expect(adapter.statements[2].values, ['u3', 'u4']);
      expect(adapter.statements[3].values, ['u5']);
      expect([for (final u in users) (u['sessions']! as List).length],
          [1, 0, 1, 1, 0]);
    });

    test('include works on findUnique, create, update and upsert', () async {
      final (engine, adapter) = fixtureEngine();
      adapter
        ..answer([userRow('u1')])
        ..answer([sessionRow('s1', 'u1')]);
      final user = await engine.findUnique(const FindUniqueQuery('User',
          where: UniqueWhere({'id': 'u1'}),
          include: Include({'sessions': IncludeRelation()})));
      expect((user!['sessions']! as List).length, 1);

      adapter
        ..answer([sessionRow('s9', 'u1')])
        ..answer([userRow('u1')]);
      final created = await engine.create(CreateQuery('Session',
          data: {'token': 't', 'userId': 'u1', 'expiresAt': DateTime.utc(2031)},
          include: const Include({'user': IncludeRelation()})));
      expect((created['user']! as Row)['id'], 'u1');
    });

    test('unknown relations and scalar fields are refused', () async {
      final (engine, adapter) = fixtureEngine();
      adapter.answer([userRow('u1')]);
      await expectLater(
        engine.findMany(const FindManyQuery('User',
            include: Include({'nope': IncludeRelation()}))),
        throwsA(isA<InvalidQueryException>()),
      );
      adapter.answer([userRow('u1')]);
      await expectLater(
        engine.findMany(const FindManyQuery('User',
            include: Include({'email': IncludeRelation()}))),
        throwsA(isA<InvalidQueryException>().having(
            (e) => e.message, 'message', contains('not a relation field'))),
      );
    });

    test('a nested include is checked even when nothing was loaded', () async {
      final (engine, adapter) = fixtureEngine();
      adapter.answer([userRow('u1')]);
      await expectLater(
        engine.findMany(const FindManyQuery('User',
            include: Include({
              'sessions': IncludeRelation(
                  include: Include({'nope': IncludeRelation()})),
            }))),
        throwsA(isA<InvalidQueryException>()),
      );
    });

    test('nesting deeper than the limit is refused', () async {
      final (engine, adapter) = fixtureEngine(maxIncludeDepth: 2);
      adapter
        ..answer([userRow('u1')])
        ..answer([sessionRow('s1', 'u1')])
        ..answer([userRow('u1')]);
      await expectLater(
        engine.findMany(const FindManyQuery(
          'User',
          include: Include({
            'sessions': IncludeRelation(
              include: Include({
                'user': IncludeRelation(
                    include: Include({'sessions': IncludeRelation()})),
              }),
            ),
          }),
        )),
        throwsA(isA<InvalidQueryException>()
            .having((e) => e.message, 'message', contains('2 levels'))),
      );
    });
  });

  group('transactions', () {
    test('queries in the body run inside the transaction', () async {
      final (engine, adapter) = fixtureEngine();
      adapter
        ..answer([userRow('cuid-1')])
        ..answer([sessionRow('uuid-1', 'cuid-1')]);

      final result = await engine.transaction((tx) async {
        expect(tx.isTransaction, isTrue);
        final user = await tx.create(
            const CreateQuery('User', data: {'name': 'A', 'email': 'a@b.c'}));
        await tx.create(CreateQuery('Session', data: {
          'token': 't',
          'userId': user['id'],
          'expiresAt': DateTime.utc(2031),
        }));
        return user['id'];
      });

      expect(result, 'cuid-1');
      expect(adapter.transactionsStarted, 1);
      expect(adapter.transactionsCommitted, 1);
      expect(adapter.transactionsRolledBack, 0);
      expect(adapter.inTransaction, {0, 1});
      expect(engine.isTransaction, isFalse);
    });

    test('an error in the body rolls back and is rethrown', () async {
      final (engine, adapter) = fixtureEngine();
      adapter.answer([
        [0],
      ]);
      await expectLater(
        engine.transaction<void>((tx) async {
          await tx.count(const CountQuery('User'));
          throw const UnsupportedOperationException('stop');
        }),
        throwsA(isA<UnsupportedOperationException>()),
      );
      expect(adapter.transactionsRolledBack, 1);
      expect(adapter.transactionsCommitted, 0);
    });

    test('a refused query inside the body rolls back too', () async {
      final (engine, adapter) = fixtureEngine();
      await expectLater(
        engine.transaction((tx) =>
            tx.delete(const DeleteQuery('User', where: UniqueWhere({})))),
        throwsA(isA<InvalidWhereUniqueException>()),
      );
      expect(adapter.transactionsRolledBack, 1);
      expect(adapter.statements, isEmpty);
    });

    test('the isolation level is passed to the adapter', () async {
      final (engine, adapter) = fixtureEngine();
      await engine.transaction((tx) async {},
          isolationLevel: IsolationLevel.serializable);
      expect(adapter.lastIsolationLevel, IsolationLevel.serializable);
    });

    test('a nested transaction joins the outer one', () async {
      final (engine, adapter) = fixtureEngine();
      adapter.answer([
        [0],
      ]);
      await engine.transaction((outer) async {
        await outer.transaction((inner) async {
          expect(identical(inner, outer), isTrue);
          await inner.count(const CountQuery('User'));
        });
      });
      expect(adapter.transactionsStarted, 1);
      expect(adapter.inTransaction, {0});
    });

    test('queries outside a transaction are not marked as inside', () async {
      final (engine, adapter) = fixtureEngine();
      adapter.answer([
        [0],
      ]);
      await engine.count(const CountQuery('User'));
      expect(adapter.inTransaction, isEmpty);
    });
  });

  test('close releases the adapter', () async {
    final (engine, adapter) = fixtureEngine();
    await engine.close();
    expect(adapter.closed, isTrue);
  });

  test('two engines with different schemas do not interfere', () async {
    // 1.x kept metadata in one process-wide registry.
    // model User { key Int @id
    //              nick String }
    const other = SchemaMeta(models: [
      ModelMeta(
        name: 'User',
        table: 'User',
        columns: [
          ColumnMeta(name: 'key', column: 'key', kind: ScalarKind.int),
          ColumnMeta(name: 'nick', column: 'nick', kind: ScalarKind.string),
        ],
        primaryKey: ['key'],
      ),
    ]);
    final (a, adapterA) = fixtureEngine();
    final (b, adapterB) = fixtureEngine(meta: other);
    adapterA.answer([userRow('u1')]);
    adapterB.answer([
      [1, 'neo'],
    ]);

    final fromA = await a.findMany(const FindManyQuery('User'));
    final fromB = await b.findMany(const FindManyQuery('User'));
    expect(fromA.single.keys, contains('email'));
    expect(fromB.single, {'key': 1, 'nick': 'neo'});
    expect(adapterA.sql.single, contains('FROM "users" AS "t0"'));
    expect(adapterB.sql.single,
        'SELECT "t0"."key", "t0"."nick" FROM "User" AS "t0"');
  });
}
