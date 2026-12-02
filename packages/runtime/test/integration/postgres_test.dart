// Runs the engine against a real PostgreSQL database whose tables were
// created by the Prisma CLI from the synthetic fixture
// (packages/schema/test/fixtures/synthetic, applied with tool/db).
//
// Skipped unless PFC_TEST_DATABASE_URL is set. Every test empties all tables
// first, so the suite refuses any host other than the local machine.
@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:decimal/decimal.dart';
import 'package:pfc_runtime/pfc_runtime.dart';
import 'package:pfc_runtime/postgres.dart';
import 'package:postgres/postgres.dart' as pg;
import 'package:test/test.dart';

import '../support/harness.dart';

const _urlVariable = 'PFC_TEST_DATABASE_URL';
const _localHosts = {'localhost', '127.0.0.1', '::1'};

void main() {
  final url = Platform.environment[_urlVariable];
  if (url == null || url.isEmpty) {
    test(
      'PostgreSQL integration',
      () {},
      skip: 'Set $_urlVariable to a local database prepared with tool/db.',
    );
    return;
  }

  final uri = Uri.parse(url);
  final endpoint = pg.Endpoint(
    host: uri.host,
    port: uri.hasPort ? uri.port : 5432,
    database: uri.pathSegments.isEmpty ? 'postgres' : uri.pathSegments.first,
    username: uri.userInfo.isEmpty
        ? null
        : Uri.decodeComponent(uri.userInfo.split(':').first),
    password: uri.userInfo.contains(':')
        ? Uri.decodeComponent(
            uri.userInfo.substring(uri.userInfo.indexOf(':') + 1))
        : null,
  );

  final meta = fixtureMeta;
  late pg.Connection raw;
  late pg.Pool<Object?> pool;
  late QueryEngine engine;

  /// Run SQL text directly, outside the engine.
  Future<List<List<Object?>>> sql(String text) async => [
        for (final row in await raw.execute(text)) List<Object?>.of(row),
      ];

  String quote(String name) => '"${name.replaceAll('"', '""')}"';
  String literal(Object value) =>
      value is int ? '$value' : "'${'$value'.replaceAll("'", "''")}'";

  Set<String> joinTables() => {
        for (final model in meta.models)
          for (final relation in model.relations)
            if (relation.link == RelationLink.manyToMany) relation.joinTable!,
      };

  /// Insert a join-table row for the many-to-many [field] of [model], using
  /// the columns the resolver computed for that field.
  Future<void> link(
    String model,
    String field,
    Object localId,
    Object targetId,
  ) async {
    final relation = meta.model(model)!.relation(field)!;
    await sql(
      'INSERT INTO ${quote(relation.joinTable!)} '
      '(${quote(relation.localJoinColumn!)}, '
      '${quote(relation.targetJoinColumn!)}) '
      'VALUES (${literal(localId)}, ${literal(targetId)})',
    );
  }

  Future<Row> createUser(String name, [Map<String, Object?> more = const {}]) =>
      engine.create(CreateQuery('User', data: {
        'name': name,
        'email': '${name.toLowerCase()}@example.com',
        ...more,
      }));

  List<Object?> column(List<Row> rows, String field) =>
      [for (final row in rows) row[field]];

  setUpAll(() async {
    if (!_localHosts.contains(uri.host)) {
      throw StateError(
        'Refusing to run against "${uri.host}": this suite empties every '
        'table and only runs against a database on the local machine.',
      );
    }
    const settings = pg.ConnectionSettings(sslMode: pg.SslMode.disable);
    raw = await pg.Connection.open(endpoint, settings: settings);
    pool = pg.Pool<Object?>.withEndpoints(
      [endpoint],
      settings: const pg.PoolSettings(
        maxConnectionCount: 4,
        sslMode: pg.SslMode.disable,
      ),
    );
    engine = QueryEngine(schema: meta, adapter: PostgresAdapter.pool(pool));
  });

  tearDownAll(() async {
    await engine.close();
    await raw.close();
  });

  setUp(() async {
    final tables = {
      for (final model in meta.models) model.table,
      ...joinTables(),
    };
    await sql(
      'TRUNCATE ${tables.map(quote).join(', ')} RESTART IDENTITY CASCADE',
    );
  });

  // -----------------------------------------------------------------------
  // What Prisma created, against what the resolver computed
  // -----------------------------------------------------------------------

  group('database layout created by Prisma', () {
    late Set<String> tables;
    late Map<String, Map<String, String>> columns;
    late Map<(String, String), String> foreignKeys;

    setUp(() async {
      tables = {
        for (final row in await sql(
          'SELECT table_name::text FROM information_schema.tables '
          'WHERE table_schema = current_schema()',
        ))
          row[0]! as String,
      };
      columns = {};
      for (final row in await sql(
        'SELECT table_name::text, column_name::text, data_type::text '
        'FROM information_schema.columns '
        'WHERE table_schema = current_schema()',
      )) {
        (columns[row[0]! as String] ??= {})[row[1]! as String] =
            row[2]! as String;
      }
      foreignKeys = {
        for (final row in await sql(
          'SELECT tc.table_name::text, kcu.column_name::text, '
          'ccu.table_name::text '
          'FROM information_schema.table_constraints tc '
          'JOIN information_schema.key_column_usage kcu '
          '  ON kcu.constraint_name = tc.constraint_name '
          ' AND kcu.constraint_schema = tc.constraint_schema '
          'JOIN information_schema.constraint_column_usage ccu '
          '  ON ccu.constraint_name = tc.constraint_name '
          ' AND ccu.constraint_schema = tc.constraint_schema '
          "WHERE tc.constraint_type = 'FOREIGN KEY' "
          '  AND tc.table_schema = current_schema()',
        ))
          (row[0]! as String, row[1]! as String): row[2]! as String,
      };
    });

    test('every model has its table, with exactly the mapped columns', () {
      for (final model in meta.models) {
        expect(tables, contains(model.table), reason: model.name);
        expect(
          columns[model.table]!.keys,
          unorderedEquals([for (final c in model.columns) c.column]),
          reason: 'columns of ${model.name}',
        );
      }
    });

    test('implicit many-to-many join tables have the computed names', () {
      expect(joinTables(), {
        '_ConsultantProfileToSubDomain',
        '_ConsultantProfileToTag',
        '_TopicToClassPlan',
        '_UserFollows',
      });
      // Nothing else exists: a join table the resolver missed or misnamed
      // would show up here as an extra table.
      expect(
        tables,
        unorderedEquals({
          for (final model in meta.models) model.table,
          ...joinTables(),
        }),
      );
      for (final table in joinTables()) {
        expect(columns[table]!.keys, unorderedEquals(['A', 'B']),
            reason: table);
      }
    });

    test('columns A and B point at the models the resolver assigned', () {
      var checked = 0;
      for (final model in meta.models) {
        for (final relation in model.relations) {
          if (relation.link != RelationLink.manyToMany) continue;
          final table = relation.joinTable!;
          final target = meta.model(relation.target)!;
          expect(
            foreignKeys[(table, relation.localJoinColumn!)],
            model.table,
            reason: '${model.name}.${relation.name}: local column',
          );
          expect(
            foreignKeys[(table, relation.targetJoinColumn!)],
            target.table,
            reason: '${model.name}.${relation.name}: target column',
          );
          expect(
            {relation.localJoinColumn, relation.targetJoinColumn},
            {'A', 'B'},
          );
          checked++;
        }
      }
      // Four relations, two fields each.
      expect(checked, 8);
    });

    test('A and B take the column types of the two primary keys', () {
      // ConsultantProfile (String id) sorts before Tag (Int id).
      expect(columns['_ConsultantProfileToTag'], {
        'A': 'text',
        'B': 'integer',
      });
      final tags = meta.model('ConsultantProfile')!.relation('tags')!;
      expect(tags.localJoinColumn, 'A');
      expect(tags.targetJoinColumn, 'B');
    });
  });

  // -----------------------------------------------------------------------
  // Values
  // -----------------------------------------------------------------------

  group('values round-trip by column type', () {
    test('strings, booleans, dates, enums, lists, smallint', () async {
      final created = await createUser('Ada', {
        'bio': 'short',
        'about': 'a longer text',
        'dateOfBirth': DateTime.utc(1990, 12, 10),
        'role': 'ADMIN',
        'roles': ['STAFF', 'ADMIN'],
        'interests': ['plain', 'with,comma', 'with "quote"', ''],
        'loginCount': 7,
        'emailVerified': true,
      });

      expect(created['id'], matches(RegExp(r'^c[a-z0-9]{24}$')));
      expect(created['name'], 'Ada');
      expect(created['emailVerified'], isTrue);
      expect(created['bio'], 'short');
      expect(created['about'], 'a longer text');
      expect(created['dateOfBirth'], DateTime.utc(1990, 12, 10));
      expect(created['role'], 'ADMIN');
      expect(created['roles'], ['STAFF', 'ADMIN']);
      expect(created['interests'], ['plain', 'with,comma', 'with "quote"', '']);
      expect(created['loginCount'], 7);
      expect((created['createdAt']! as DateTime).isUtc, isTrue);
      expect((created['updatedAt']! as DateTime).isUtc, isTrue);

      final found = await engine.findUnique(const FindUniqueQuery(
        'User',
        where: UniqueWhere({'email': 'ada@example.com'}),
      ));
      expect(found, created);
    });

    test('database defaults fill what the query leaves out', () async {
      final created = await createUser('Bob');
      expect(created['emailVerified'], isFalse);
      expect(created['bio'], isNull);
      expect(created['dateOfBirth'], isNull);
      expect(created['role'], 'CONSULTEE');
      expect(created['roles'], ['CONSULTEE']);
      expect(created['interests'], isEmpty);
      expect(created['loginCount'], 0);
      final age = DateTime.now()
          .toUtc()
          .difference(created['createdAt']! as DateTime)
          .abs();
      expect(age, lessThan(const Duration(minutes: 5)));
    });

    test('BigInt beyond 2^53, Decimal, enum with a default', () async {
      final user = await createUser('Ada');
      final big = BigInt.parse('9007199254740993');
      final payment = await engine.create(CreateQuery('Payment', data: {
        'userId': user['id'],
        'amountPaise': big,
        'currency': 'USD',
        'exchangeRateAtCheckout': Decimal.parse('83.123456'),
      }));
      expect(payment['id'], matches(RegExp(r'^[0-9a-f-]{36}$')));
      expect(payment['amountPaise'], big);
      expect(payment['currency'], 'USD');
      expect(payment['exchangeRateAtCheckout'], Decimal.parse('83.123456'));
      expect(payment['appointmentId'], isNull);

      final other = await engine.create(CreateQuery('Payment', data: {
        'userId': user['id'],
        'amountPaise': BigInt.from(-5),
      }));
      expect(other['currency'], 'INR');
      expect(other['amountPaise'], BigInt.from(-5));
      expect(other['exchangeRateAtCheckout'], isNull);

      final card = await engine.create(CreateQuery('RateCard', data: {
        'fxRate': Decimal.parse('-0.000001'),
      }));
      expect(card['fxRate'], Decimal.parse('-0.000001'));

      final exact = await engine.findMany(FindManyQuery(
        'Payment',
        where: FieldWhere('amountPaise', Equals(big)),
      ));
      expect(column(exact, 'id'), [payment['id']]);
    });

    test('Bytes, Json and a database-generated id', () async {
      final bytes = Uint8List.fromList([0, 1, 2, 254, 255]);
      final material = await engine.create(CreateQuery('PlanMaterial', data: {
        'title': 'Notes',
        'content': bytes,
        'metadata': {
          'pages': 3,
          'tags': ['a', 'b'],
          'nested': {'ok': true, 'none': null},
        },
      }));
      expect(material['id'], isA<String>());
      expect(material['id'], isNotEmpty);
      expect(material['content'], bytes);
      expect(material['metadata'], {
        'pages': 3,
        'tags': ['a', 'b'],
        'nested': {'ok': true, 'none': null},
      });

      final plain = await engine.create(
        const CreateQuery('PlanMaterial', data: {'title': 'Empty'}),
      );
      expect(plain['content'], isNull);
      expect(plain['metadata'], <String, Object?>{});
    });

    test('nullable Json: list, string, and SQL NULL', () async {
      final list = await engine.create(const CreateQuery('Appointment', data: {
        'notes': [
          1,
          'two',
          {'three': 3},
        ],
      }));
      expect(list['notes'], [
        1,
        'two',
        {'three': 3},
      ]);

      final text = await engine.create(
        const CreateQuery('Appointment', data: {'notes': 'just text'}),
      );
      expect(text['notes'], 'just text');

      final none = await engine.create(
        const CreateQuery('Appointment', data: <String, Object?>{}),
      );
      expect(none['notes'], isNull);
      final nulls = await sql(
        'SELECT count(*)::int FROM "Appointment" WHERE "notes" IS NULL',
      );
      expect(nulls.single.single, 1);
    });

    test('a mapped enum value is stored under its database label', () async {
      final created = await engine.create(
        const CreateQuery('Appointment', data: {'status': 'IN_PROGRESS'}),
      );
      expect(created['status'], 'IN_PROGRESS');
      final stored = await sql(
        'SELECT "requestStatus"::text FROM "Appointment"',
      );
      expect(stored.single.single, 'in-progress');

      final found = await engine.findMany(const FindManyQuery(
        'Appointment',
        where: FieldWhere('status', InValues(['IN_PROGRESS', 'CANCELLED'])),
      ));
      expect(column(found, 'id'), [created['id']]);

      final pending = await engine.create(
        const CreateQuery('Appointment', data: <String, Object?>{}),
      );
      expect(pending['status'], 'PENDING');
    });

    test('timestamp without time zone, autoincrement, integer key', () async {
      final at = DateTime.utc(2030, 1, 2, 3, 4, 5, 678);
      final suppression =
          await engine.create(CreateQuery('EmailSuppression', data: {
        'email': 'x@example.com',
        'createdAt': at,
      }));
      expect(suppression['createdAt'], at);
      expect(suppression['reason'], isNull);

      final first =
          await engine.create(const CreateQuery('Tag', data: {'name': 'a'}));
      final second =
          await engine.create(const CreateQuery('Tag', data: {'name': 'b'}));
      expect(first['id'], 1);
      expect(second['id'], 2);

      final counter = await engine.create(
        const CreateQuery('SupportCaseCounter', data: {'year': 2030}),
      );
      expect(counter, {'year': 2030, 'next': 1});
    });

    test('timestamptz keeps the instant across time zones', () async {
      final user = await createUser('Ada');
      // 09:00 at +05:30 is 03:30 UTC.
      final local = DateTime.parse('2030-06-01T09:00:00+05:30');
      final session = await engine.create(CreateQuery('Session', data: {
        'token': 't1',
        'userId': user['id'],
        'expiresAt': local,
      }));
      expect(session['expiresAt'], DateTime.utc(2030, 6, 1, 3, 30));
      final later = await engine.findMany(FindManyQuery(
        'Session',
        where: FieldWhere(
          'expiresAt',
          Compare(ComparisonOp.gt, DateTime.utc(2030, 6, 1, 3, 29)),
        ),
      ));
      expect(later, hasLength(1));
    });
  });

  // -----------------------------------------------------------------------
  // Filters, ordering, paging
  // -----------------------------------------------------------------------

  group('filters', () {
    setUp(() async {
      await createUser(
          'Ada', {'loginCount': 5, 'role': 'ADMIN', 'bio': '100%'});
      await createUser('Bob', {'loginCount': 3, 'bio': '100 percent'});
      await createUser('Cyd', {'loginCount': 9, 'role': 'STAFF'});
      await createUser('Dee', {'loginCount': 1, 'bio': r'back\slash_'});
    });

    Future<List<Object?>> names(Where? where) async => column(
          await engine.findMany(FindManyQuery(
            'User',
            where: where,
            orderBy: const [OrderBy('name')],
          )),
          'name',
        );

    test('equality, null, lists', () async {
      expect(await names(const FieldWhere('name', Equals('Bob'))), ['Bob']);
      expect(await names(const FieldWhere('bio', Equals(null))), ['Cyd']);
      expect(
        await names(const FieldWhere('bio', NotEquals(null))),
        ['Ada', 'Bob', 'Dee'],
      );
      expect(
        await names(const FieldWhere('name', InValues(['Ada', 'Dee', 'Zed']))),
        ['Ada', 'Dee'],
      );
      expect(await names(const FieldWhere('name', InValues([]))), isEmpty);
      expect(
          await names(const FieldWhere('name', NotInValues([]))), hasLength(4));
      expect(
        await names(const FieldWhere('name', NotInValues(['Ada', 'Bob']))),
        ['Cyd', 'Dee'],
      );
    });

    test('comparisons and enums', () async {
      expect(
        await names(
            const FieldWhere('loginCount', Compare(ComparisonOp.gt, 3))),
        ['Ada', 'Cyd'],
      );
      expect(
        await names(
            const FieldWhere('loginCount', Compare(ComparisonOp.lte, 3))),
        ['Bob', 'Dee'],
      );
      expect(await names(const FieldWhere('role', Equals('ADMIN'))), ['Ada']);
      expect(
        await names(const FieldWhere('role', NotInValues(['CONSULTEE']))),
        ['Ada', 'Cyd'],
      );
    });

    test('text matching treats %, _ and backslash literally', () async {
      expect(
        await names(
            const FieldWhere('bio', StringMatch(LikeMode.contains, '%'))),
        ['Ada'],
      );
      expect(
        await names(
            const FieldWhere('bio', StringMatch(LikeMode.startsWith, '100'))),
        ['Ada', 'Bob'],
      );
      expect(
        await names(
            const FieldWhere('bio', StringMatch(LikeMode.endsWith, '_'))),
        ['Dee'],
      );
      expect(
        await names(
            const FieldWhere('bio', StringMatch(LikeMode.contains, r'k\s'))),
        ['Dee'],
      );
      expect(
        await names(const FieldWhere(
          'name',
          StringMatch(LikeMode.contains, 'AD', caseInsensitive: true),
        )),
        ['Ada'],
      );
      expect(
        await names(
            const FieldWhere('name', StringMatch(LikeMode.contains, 'AD'))),
        isEmpty,
      );
    });

    test('AND, OR, NOT', () async {
      expect(
        await names(const OrWhere([
          FieldWhere('name', Equals('Ada')),
          FieldWhere('loginCount', Compare(ComparisonOp.lt, 2)),
        ])),
        ['Ada', 'Dee'],
      );
      expect(
        await names(const AndWhere([
          FieldWhere('loginCount', Compare(ComparisonOp.gte, 3)),
          NotWhere(FieldWhere('role', Equals('ADMIN'))),
        ])),
        ['Bob', 'Cyd'],
      );
      expect(await names(const OrWhere([])), isEmpty);
      expect(await names(const AndWhere([])), hasLength(4));
    });

    test('ordering, take, skip, count, findFirst', () async {
      final page = await engine.findMany(const FindManyQuery(
        'User',
        orderBy: [OrderBy('loginCount', SortDirection.desc)],
        take: 2,
        skip: 1,
      ));
      expect(column(page, 'name'), ['Ada', 'Bob']);

      expect(await engine.count(const CountQuery('User')), 4);
      expect(
        await engine.count(const CountQuery(
          'User',
          where: FieldWhere('loginCount', Compare(ComparisonOp.gt, 4)),
        )),
        2,
      );

      final first = await engine.findFirst(const FindFirstQuery(
        'User',
        orderBy: [OrderBy('loginCount')],
      ));
      expect(first!['name'], 'Dee');
      final nobody = await engine.findFirst(const FindFirstQuery(
        'User',
        where: FieldWhere('name', Equals('Zed')),
      ));
      expect(nobody, isNull);
    });

    test('nulls first and last', () async {
      final last = await engine.findMany(const FindManyQuery(
        'User',
        orderBy: [OrderBy('bio', SortDirection.asc, NullsPosition.last)],
      ));
      expect(column(last, 'name').last, 'Cyd');
      final first = await engine.findMany(const FindManyQuery(
        'User',
        orderBy: [OrderBy('bio', SortDirection.asc, NullsPosition.first)],
      ));
      expect(column(first, 'name').first, 'Cyd');
    });
  });

  // -----------------------------------------------------------------------
  // Writes
  // -----------------------------------------------------------------------

  group('writes', () {
    test('update returns the new row and moves updatedAt', () async {
      final user = await createUser('Ada', {'bio': 'x'});
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final updated = await engine.update(UpdateQuery(
        'User',
        where: UniqueWhere({'id': user['id']}),
        data: const {
          'name': 'Ada L.',
          'bio': null,
          'roles': ['ADMIN', 'STAFF'],
          'interests': ['chess'],
        },
      ));
      expect(updated['name'], 'Ada L.');
      expect(updated['bio'], isNull);
      expect(updated['roles'], ['ADMIN', 'STAFF']);
      expect(updated['interests'], ['chess']);
      expect(updated['email'], user['email']);
      expect(
        (updated['updatedAt']! as DateTime)
            .isAfter(user['updatedAt']! as DateTime),
        isTrue,
      );
    });

    test('update and delete of a missing row throw RecordNotFound', () async {
      await expectLater(
        engine.update(const UpdateQuery(
          'User',
          where: UniqueWhere({'id': 'missing'}),
          data: {'name': 'x'},
        )),
        throwsA(isA<RecordNotFoundException>()),
      );
      await expectLater(
        engine.delete(const DeleteQuery(
          'User',
          where: UniqueWhere({'email': 'missing@example.com'}),
        )),
        throwsA(isA<RecordNotFoundException>()),
      );
    });

    test('updateMany and deleteMany return the number of rows', () async {
      await createUser('Ada', {'loginCount': 1});
      await createUser('Bob', {'loginCount': 2});
      await createUser('Cyd', {'loginCount': 3});

      final updated = await engine.updateMany(const UpdateManyQuery(
        'User',
        where: FieldWhere('loginCount', Compare(ComparisonOp.gte, 2)),
        data: {'role': 'STAFF'},
      ));
      expect(updated, 2);
      expect(
        await engine.count(const CountQuery(
          'User',
          where: FieldWhere('role', Equals('STAFF')),
        )),
        2,
      );

      final deleted = await engine.deleteMany(const DeleteManyQuery(
        'User',
        where: FieldWhere('role', Equals('STAFF')),
      ));
      expect(deleted, 2);
      expect(await engine.count(const CountQuery('User')), 1);
      expect(await engine.deleteMany(const DeleteManyQuery('User')), 1);
    });

    test('delete returns the removed row', () async {
      final user = await createUser('Ada');
      final removed = await engine.delete(DeleteQuery(
        'User',
        where: UniqueWhere({'id': user['id']}),
      ));
      expect(removed, user);
      expect(await engine.count(const CountQuery('User')), 0);
    });

    test('compound primary key and compound unique key', () async {
      final org = await engine
          .create(const CreateQuery('Organization', data: {'name': 'Acme'}));
      for (final year in [2029, 2030]) {
        await engine.create(CreateQuery('OrgInvoiceCounter', data: {
          'organizationId': org['id'],
          'fiscalYear': year,
        }));
      }
      final key =
          UniqueWhere({'organizationId': org['id'], 'fiscalYear': 2030});
      final bumped = await engine.update(
        UpdateQuery('OrgInvoiceCounter', where: key, data: const {'next': 41}),
      );
      expect(bumped['next'], 41);
      final other = await engine.findUnique(FindUniqueQuery(
        'OrgInvoiceCounter',
        where: UniqueWhere({'organizationId': org['id'], 'fiscalYear': 2029}),
      ));
      expect(other!['next'], 1);
      await engine.delete(DeleteQuery('OrgInvoiceCounter', where: key));
      expect(await engine.count(const CountQuery('OrgInvoiceCounter')), 1);
    });

    test('upsert inserts, then updates the same row', () async {
      const query = UpsertQuery(
        'SupportCaseCounter',
        where: UniqueWhere({'year': 2030}),
        create: {'year': 2030},
        update: {'next': 9},
      );
      expect(await engine.upsert(query), {'year': 2030, 'next': 1});
      expect(await engine.upsert(query), {'year': 2030, 'next': 9});
      expect(await engine.count(const CountQuery('SupportCaseCounter')), 1);

      const byUnique = UpsertQuery(
        'SubDomain',
        where: UniqueWhere({'name': 'Algebra'}),
        create: <String, Object?>{},
        update: <String, Object?>{},
      );
      final first = await engine.upsert(byUnique);
      final second = await engine.upsert(byUnique);
      expect(first['name'], 'Algebra');
      expect(second['id'], first['id']);
    });
  });

  // -----------------------------------------------------------------------
  // Unique-key checks and errors
  // -----------------------------------------------------------------------

  group('refusals', () {
    test('a write without a full unique key changes nothing', () async {
      await createUser('Ada');
      await createUser('Bob');
      await createUser('Cyd');

      for (final where in const [
        UniqueWhere({}),
        UniqueWhere({'name': 'Ada'}),
        UniqueWhere({'id': null}),
      ]) {
        await expectLater(
          engine.update(
              UpdateQuery('User', where: where, data: const {'name': 'x'})),
          throwsA(isA<InvalidWhereUniqueException>()),
        );
        await expectLater(
          engine.delete(DeleteQuery('User', where: where)),
          throwsA(isA<InvalidWhereUniqueException>()),
        );
        await expectLater(
          engine.findUnique(FindUniqueQuery('User', where: where)),
          throwsA(isA<InvalidWhereUniqueException>()),
        );
      }
      // Half of a compound key is not a key.
      await expectLater(
        engine.delete(const DeleteQuery(
          'OrgInvoiceCounter',
          where: UniqueWhere({'fiscalYear': 2030}),
        )),
        throwsA(isA<InvalidWhereUniqueException>()),
      );

      final rows = await engine.findMany(
        const FindManyQuery('User', orderBy: [OrderBy('name')]),
      );
      expect(column(rows, 'name'), ['Ada', 'Bob', 'Cyd']);
    });

    test('database errors arrive as typed exceptions', () async {
      final user = await createUser('Ada');
      await expectLater(
        createUser('Ada'),
        throwsA(isA<UniqueConstraintException>()),
      );
      await expectLater(
        engine.create(CreateQuery('Session', data: {
          'token': 't',
          'userId': 'no-such-user',
          'expiresAt': DateTime.utc(2030),
        })),
        throwsA(isA<ForeignKeyException>()),
      );
      // The connection is still usable afterwards.
      expect(
        (await engine.findUnique(FindUniqueQuery(
          'User',
          where: UniqueWhere({'id': user['id']}),
        )))!['name'],
        'Ada',
      );
    });
  });

  // -----------------------------------------------------------------------
  // Relations
  // -----------------------------------------------------------------------

  group('relations', () {
    late Row ada;
    late Row bob;
    late Row profile;
    late Row plan;
    late Row firstClass;
    late Row secondClass;
    late Row appointment;
    late Row payment;
    late Row sideCharge;
    late Row refund;
    late Row acme;
    late Row globex;
    late Row contract;
    late Row card;
    late Row algebra;
    late Row geometry;
    late Row tagOne;
    late Row tagTwo;
    late Row topic;

    Future<Row> create(String model, Map<String, Object?> data) =>
        engine.create(CreateQuery(model, data: data));

    setUp(() async {
      ada = await createUser('Ada');
      bob = await createUser('Bob');
      for (final token in ['s2', 's1']) {
        await create('Session', {
          'token': token,
          'userId': ada['id'],
          'expiresAt': DateTime.utc(2030),
        });
      }
      profile = await create('ConsultantProfile', {'userId': ada['id']});
      plan = await create('ClassPlan', {
        'title': 'Plan',
        'consultantProfileId': profile['id'],
      });
      firstClass = await create('Class', {
        'classPlanId': plan['id'],
        'startsAt': DateTime.utc(2030, 1, 1),
      });
      secondClass = await create('Class', {
        'classPlanId': plan['id'],
        'startsAt': DateTime.utc(2030, 1, 2),
        'sharedRecordingsFromId': firstClass['id'],
      });
      for (final title in ['m1', 'm2']) {
        await create('PlanMaterial', {
          'title': title,
          'classId': firstClass['id'],
          'classPlanId': plan['id'],
        });
      }
      await create('PlanMaterial', {'title': 'loose'});
      appointment = await create('Appointment', {'classId': firstClass['id']});
      payment = await create('Payment', {
        'userId': ada['id'],
        'appointmentId': appointment['id'],
        'amountPaise': BigInt.from(1000),
      });
      sideCharge = await create('Payment', {
        'userId': ada['id'],
        'amountPaise': BigInt.from(50),
        'parentPaymentId': payment['id'],
      });
      refund = await create('Payment', {
        'userId': ada['id'],
        'amountPaise': BigInt.from(-1000),
        'refundOfId': payment['id'],
      });

      acme = await create('Organization', {'name': 'Acme'});
      globex = await create('Organization', {'name': 'Globex'});
      await create('OrganizationTaxInfo', {
        'organizationId': acme['id'],
        'gstin': 'G1',
      });
      contract = await create('Contract', {'organizationId': acme['id']});
      card = await create('RateCard', {'ownerContractId': contract['id']});
      contract = await engine.update(UpdateQuery(
        'Contract',
        where: UniqueWhere({'id': contract['id']}),
        data: {'rateCardId': card['id']},
      ));

      algebra = await create('SubDomain', {'name': 'Algebra'});
      geometry = await create('SubDomain', {'name': 'Geometry'});
      tagOne = await create('Tag', {'name': 'one'});
      tagTwo = await create('Tag', {'name': 'two'});
      topic = await create('Topic', {'name': 'Sets'});

      await link(
          'ConsultantProfile', 'subDomains', profile['id']!, algebra['id']!);
      await link(
          'ConsultantProfile', 'subDomains', profile['id']!, geometry['id']!);
      await link('ConsultantProfile', 'tags', profile['id']!, tagOne['id']!);
      await link('Topic', 'classPlans', topic['id']!, plan['id']!);
      // Ada follows Bob.
      await link('User', 'following', ada['id']!, bob['id']!);
    });

    Future<Row> one(String model, Row row, Map<String, IncludeRelation> with_,
            {String key = 'id'}) async =>
        (await engine.findUnique(FindUniqueQuery(
          model,
          where: UniqueWhere({key: row[key]}),
          include: Include(with_),
        )))!;

    List<Object?> ids(Object? rows, [String field = 'id']) =>
        column((rows! as List<Object?>).cast<Row>(), field);

    test('one-to-many and its back-reference', () async {
      final users = await engine.findMany(const FindManyQuery(
        'User',
        orderBy: [OrderBy('name')],
        include: Include({
          'sessions': IncludeRelation(orderBy: [OrderBy('token')]),
        }),
      ));
      expect(ids(users[0]['sessions'], 'token'), ['s1', 's2']);
      expect(users[1]['sessions'], isEmpty);

      final sessions = await engine.findMany(const FindManyQuery(
        'Session',
        include: Include({'user': IncludeRelation()}),
      ));
      expect(sessions, hasLength(2));
      for (final session in sessions) {
        expect((session['user']! as Row)['email'], 'ada@example.com');
      }
    });

    test('an include can filter its rows', () async {
      final user = await one('User', ada, const {
        'sessions': IncludeRelation(where: FieldWhere('token', Equals('s2'))),
      });
      expect(ids(user['sessions'], 'token'), ['s2']);
    });

    test('one-to-one where the foreign key is the primary key', () async {
      final withInfo =
          await one('Organization', acme, const {'taxInfo': IncludeRelation()});
      expect((withInfo['taxInfo']! as Row)['gstin'], 'G1');
      final without = await one(
          'Organization', globex, const {'taxInfo': IncludeRelation()});
      expect(without['taxInfo'], isNull);

      final info = await engine.findUnique(FindUniqueQuery(
        'OrganizationTaxInfo',
        where: UniqueWhere({'organizationId': acme['id']}),
        include: const Include({'organization': IncludeRelation()}),
      ));
      expect((info!['organization']! as Row)['name'], 'Acme');
    });

    test('one-to-one on a unique foreign key', () async {
      final user = await one('User', ada, const {'profile': IncludeRelation()});
      expect((user['profile']! as Row)['id'], profile['id']);
      final other =
          await one('User', bob, const {'profile': IncludeRelation()});
      expect(other['profile'], isNull);
    });

    test('two named relations between the same pair of models', () async {
      final loaded = await one('Contract', contract, const {
        'rateCard': IncludeRelation(),
        'ownedRateCards': IncludeRelation(),
        'organization': IncludeRelation(),
      });
      expect((loaded['rateCard']! as Row)['id'], card['id']);
      expect(ids(loaded['ownedRateCards']), [card['id']]);
      expect((loaded['organization']! as Row)['name'], 'Acme');

      final loadedCard = await one('RateCard', card, const {
        'ownerContract': IncludeRelation(),
        'contracts': IncludeRelation(),
      });
      expect((loadedCard['ownerContract']! as Row)['id'], contract['id']);
      expect(ids(loadedCard['contracts']), [contract['id']]);
    });

    test('self-relations: one-to-many and one-to-one', () async {
      final parent = await one('Payment', payment, const {
        'childPayments': IncludeRelation(),
        'parentPayment': IncludeRelation(),
        'refund': IncludeRelation(),
        'refundOf': IncludeRelation(),
      });
      expect(ids(parent['childPayments']), [sideCharge['id']]);
      expect(parent['parentPayment'], isNull);
      expect((parent['refund']! as Row)['id'], refund['id']);
      expect(parent['refundOf'], isNull);

      final child = await one('Payment', sideCharge, const {
        'parentPayment': IncludeRelation(),
      });
      expect((child['parentPayment']! as Row)['id'], payment['id']);
      final back = await one('Payment', refund, const {
        'refundOf': IncludeRelation(),
      });
      expect((back['refundOf']! as Row)['id'], payment['id']);

      final shared = await one('Class', firstClass, const {
        'sharedRecordingsTo': IncludeRelation(),
        'sharedRecordingsFrom': IncludeRelation(),
      });
      expect(ids(shared['sharedRecordingsTo']), [secondClass['id']]);
      expect(shared['sharedRecordingsFrom'], isNull);
    });

    test('composite foreign key', () async {
      final loaded = await one('Class', firstClass, const {
        'materials': IncludeRelation(orderBy: [OrderBy('title')]),
      });
      expect(ids(loaded['materials'], 'title'), ['m1', 'm2']);
      final empty = await one('Class', secondClass, const {
        'materials': IncludeRelation(),
      });
      expect(empty['materials'], isEmpty);

      final materials = await engine.findMany(const FindManyQuery(
        'PlanMaterial',
        orderBy: [OrderBy('title')],
        include: Include({'class': IncludeRelation()}),
      ));
      expect(column(materials, 'title'), ['loose', 'm1', 'm2']);
      expect(materials[0]['class'], isNull);
      expect((materials[1]['class']! as Row)['id'], firstClass['id']);
      expect((materials[2]['class']! as Row)['id'], firstClass['id']);
    });

    test('implicit many-to-many, both directions', () async {
      final loaded = await one('ConsultantProfile', profile, const {
        'subDomains': IncludeRelation(orderBy: [OrderBy('name')]),
        'tags': IncludeRelation(),
        'classPlans': IncludeRelation(),
      });
      expect(ids(loaded['subDomains'], 'name'), ['Algebra', 'Geometry']);
      expect(ids(loaded['tags']), [tagOne['id']]);
      expect(ids(loaded['classPlans']), [plan['id']]);

      final domain = await one('SubDomain', algebra, const {
        'consultantProfiles': IncludeRelation(),
      });
      expect(ids(domain['consultantProfiles']), [profile['id']]);

      final used = await one('Tag', tagOne, const {
        'consultantProfiles': IncludeRelation(),
      });
      expect(ids(used['consultantProfiles']), [profile['id']]);
      final unused = await one('Tag', tagTwo, const {
        'consultantProfiles': IncludeRelation(),
      });
      expect(unused['consultantProfiles'], isEmpty);
    });

    test('named many-to-many whose name differs from the model order',
        () async {
      final loadedTopic = await one('Topic', topic, const {
        'classPlans': IncludeRelation(),
      });
      expect(ids(loadedTopic['classPlans']), [plan['id']]);
      final loadedPlan = await one('ClassPlan', plan, const {
        'topics': IncludeRelation(),
      });
      expect(ids(loadedPlan['topics']), [topic['id']]);
    });

    test('many-to-many self-relation keeps its two sides apart', () async {
      final follower = await one('User', ada, const {
        'following': IncludeRelation(),
        'followedBy': IncludeRelation(),
      });
      expect(ids(follower['following']), [bob['id']]);
      expect(follower['followedBy'], isEmpty);

      final followed = await one('User', bob, const {
        'following': IncludeRelation(),
        'followedBy': IncludeRelation(),
      });
      expect(followed['following'], isEmpty);
      expect(ids(followed['followedBy']), [ada['id']]);
    });

    test('nested includes', () async {
      final user = await one('User', ada, const {
        'Payment': IncludeRelation(
          where: FieldWhere('appointmentId', NotEquals(null)),
          include: Include({
            'appointment': IncludeRelation(
              include: Include({
                'class': IncludeRelation(
                  include: Include({'classPlan': IncludeRelation()}),
                ),
              }),
            ),
          }),
        ),
      });
      final payments = (user['Payment']! as List<Object?>).cast<Row>();
      expect(payments, hasLength(1));
      final loadedAppointment = payments.single['appointment']! as Row;
      final loadedClass = loadedAppointment['class']! as Row;
      expect(loadedClass['id'], firstClass['id']);
      expect((loadedClass['classPlan']! as Row)['title'], 'Plan');
    });

    test('relation filters on to-many relations', () async {
      Future<List<Object?>> users(Where where) async => column(
            await engine.findMany(FindManyQuery(
              'User',
              where: where,
              orderBy: const [OrderBy('name')],
            )),
            'name',
          );

      expect(
        await users(const RelationWhere('sessions', RelationQuantifier.some)),
        ['Ada'],
      );
      expect(
        await users(const RelationWhere('sessions', RelationQuantifier.none)),
        ['Bob'],
      );
      expect(
        await users(const RelationWhere(
          'sessions',
          RelationQuantifier.some,
          FieldWhere('token', Equals('s1')),
        )),
        ['Ada'],
      );
      expect(
        await users(const RelationWhere(
          'sessions',
          RelationQuantifier.none,
          FieldWhere('token', Equals('nope')),
        )),
        ['Ada', 'Bob'],
      );
      // "every" holds for a user without sessions.
      expect(
        await users(const RelationWhere(
          'sessions',
          RelationQuantifier.every,
          FieldWhere('token', Equals('s1')),
        )),
        ['Bob'],
      );
      expect(
        await users(const RelationWhere(
          'following',
          RelationQuantifier.some,
          FieldWhere('name', Equals('Bob')),
        )),
        ['Ada'],
      );
      expect(
        await users(const RelationWhere(
          'followedBy',
          RelationQuantifier.some,
        )),
        ['Bob'],
      );
    });

    test('relation filters on to-one and many-to-many relations', () async {
      final sessions = await engine.findMany(const FindManyQuery(
        'Session',
        where: RelationWhere(
          'user',
          RelationQuantifier.isMatch,
          FieldWhere('email', Equals('ada@example.com')),
        ),
      ));
      expect(sessions, hasLength(2));

      // Without a filter, "is" means there is no related record and
      // "isNot" means there is one (Prisma's `is: null` / `isNot: null`).
      final roots = await engine.findMany(const FindManyQuery(
        'Payment',
        where: RelationWhere('parentPayment', RelationQuantifier.isMatch),
      ));
      expect(
        column(roots, 'id'),
        unorderedEquals([payment['id'], refund['id']]),
      );

      final children = await engine.findMany(const FindManyQuery(
        'Payment',
        where: RelationWhere('parentPayment', RelationQuantifier.isNotMatch),
      ));
      expect(column(children, 'id'), [sideCharge['id']]);

      final bigParent = await engine.findMany(FindManyQuery(
        'Payment',
        where: RelationWhere(
          'parentPayment',
          RelationQuantifier.isMatch,
          FieldWhere('amountPaise', Equals(BigInt.from(1000))),
        ),
      ));
      expect(column(bigParent, 'id'), [sideCharge['id']]);

      final withInfo = await engine.findMany(const FindManyQuery(
        'Organization',
        where: RelationWhere('taxInfo', RelationQuantifier.isNotMatch),
      ));
      expect(column(withInfo, 'name'), ['Acme']);
      final withoutInfo = await engine.findMany(const FindManyQuery(
        'Organization',
        where: RelationWhere('taxInfo', RelationQuantifier.isMatch),
      ));
      expect(column(withoutInfo, 'name'), ['Globex']);

      final tagged = await engine.findMany(const FindManyQuery(
        'ConsultantProfile',
        where: RelationWhere(
          'tags',
          RelationQuantifier.some,
          FieldWhere('name', Equals('one')),
        ),
      ));
      expect(column(tagged, 'id'), [profile['id']]);
      final untagged = await engine.findMany(const FindManyQuery(
        'ConsultantProfile',
        where: RelationWhere(
          'tags',
          RelationQuantifier.some,
          FieldWhere('name', Equals('two')),
        ),
      ));
      expect(untagged, isEmpty);

      final materialsOfPlan = await engine.count(CountQuery(
        'PlanMaterial',
        where: RelationWhere(
          'class',
          RelationQuantifier.isMatch,
          FieldWhere('classPlanId', Equals(plan['id'])),
        ),
      ));
      expect(materialsOfPlan, 2);
    });

    test('referential actions are the database\'s', () async {
      // Class -> ClassPlan is onDelete: Restrict.
      await expectLater(
        engine.delete(
            DeleteQuery('ClassPlan', where: UniqueWhere({'id': plan['id']}))),
        throwsA(isA<ForeignKeyException>()),
      );
      // Session -> User is onDelete: Cascade.
      await engine
          .delete(DeleteQuery('User', where: UniqueWhere({'id': bob['id']})));
      expect(await engine.count(const CountQuery('User')), 1);
    });
  });

  // -----------------------------------------------------------------------
  // Transactions
  // -----------------------------------------------------------------------

  group('transactions', () {
    Map<String, Object?> userData(String name) => {
          'name': name,
          'email': '${name.toLowerCase()}@example.com',
        };

    test('a transaction commits all its writes', () async {
      final ids = await engine.transaction((tx) async {
        expect(tx.isTransaction, isTrue);
        final a = await tx.create(CreateQuery('User', data: userData('Ada')));
        final b = await tx.create(CreateQuery('User', data: userData('Bob')));
        return [a['id'], b['id']];
      });
      expect(ids, hasLength(2));
      expect(await engine.count(const CountQuery('User')), 2);
    });

    test('writes are invisible outside until commit', () async {
      await engine.transaction((tx) async {
        await tx.create(CreateQuery('User', data: userData('Ada')));
        expect(await tx.count(const CountQuery('User')), 1);
        // The outer engine uses another pooled connection.
        expect(await engine.count(const CountQuery('User')), 0);
      });
      expect(await engine.count(const CountQuery('User')), 1);
    });

    test('an error in the body rolls everything back', () async {
      await expectLater(
        engine.transaction<void>((tx) async {
          await tx.create(CreateQuery('User', data: userData('Ada')));
          throw StateError('stop');
        }),
        throwsStateError,
      );
      expect(await engine.count(const CountQuery('User')), 0);
    });

    test('a database error rolls everything back', () async {
      await expectLater(
        engine.transaction<void>((tx) async {
          await tx.create(CreateQuery('User', data: userData('Ada')));
          await tx.create(CreateQuery('User', data: userData('Ada')));
        }),
        throwsA(isA<UniqueConstraintException>()),
      );
      expect(await engine.count(const CountQuery('User')), 0);
    });

    test('a refused query rolls everything back', () async {
      await expectLater(
        engine.transaction<void>((tx) async {
          await tx.create(CreateQuery('User', data: userData('Ada')));
          await tx.delete(const DeleteQuery('User', where: UniqueWhere({})));
        }),
        throwsA(isA<InvalidWhereUniqueException>()),
      );
      expect(await engine.count(const CountQuery('User')), 0);
    });

    test('isolation level and nesting', () async {
      await engine.transaction(
        (tx) async {
          await tx.create(CreateQuery('User', data: userData('Ada')));
          await tx.transaction((inner) async {
            expect(identical(inner, tx), isTrue);
            await inner.create(CreateQuery('User', data: userData('Bob')));
          });
        },
        isolationLevel: IsolationLevel.serializable,
      );
      expect(await engine.count(const CountQuery('User')), 2);
    });

    test('several transactions run side by side on the pool', () async {
      await Future.wait([
        for (final name in ['Ada', 'Bob', 'Cyd'])
          engine.transaction((tx) async {
            await tx.create(CreateQuery('User', data: userData(name)));
            await Future<void>.delayed(const Duration(milliseconds: 30));
            // Its own write is visible inside, whatever the others did.
            final own = await tx.findUnique(FindUniqueQuery(
              'User',
              where: UniqueWhere({'email': userData(name)['email']}),
            ));
            expect(own, isNotNull);
          }),
      ]);
      expect(await engine.count(const CountQuery('User')), 3);
    });
  });
}
