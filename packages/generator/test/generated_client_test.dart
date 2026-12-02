// Behaviour of the client generated from the synthetic fixture, over an
// adapter that records statements and answers from a script. No database.
import 'dart:convert';

import 'package:pfc_runtime/pfc_runtime.dart' as rt;
import 'package:test/test.dart';

import 'golden/synthetic/index.dart';

final class ScriptedAdapter implements rt.SqlDriverAdapter {
  final List<rt.RenderedSql> statements = [];
  final List<rt.SqlResult> script = [];
  int transactions = 0;
  int commits = 0;
  int rollbacks = 0;
  bool closed = false;

  void answer(List<List<Object?>> rows) =>
      script.add(rt.SqlResult(rows: rows, affectedRows: rows.length));

  List<String> get sql => [for (final s in statements) s.sql];
  List<Object?> values(int index) =>
      [for (final p in statements[index].parameters) p.value];

  @override
  rt.SqlDialect get dialect => const rt.PostgresDialect();

  @override
  Future<rt.SqlResult> execute(rt.RenderedSql statement) async {
    statements.add(statement);
    return script.isEmpty
        ? const rt.SqlResult(rows: [], affectedRows: 0)
        : script.removeAt(0);
  }

  @override
  Future<T> transaction<T>(
    Future<T> Function(rt.SqlExecutor transaction) body, {
    rt.IsolationLevel? isolationLevel,
  }) async {
    transactions++;
    try {
      final result = await body(this);
      commits++;
      return result;
    } catch (_) {
      rollbacks++;
      rethrow;
    }
  }

  @override
  Future<void> close() async => closed = true;
}

/// A raw row of [model] as the driver returns it: one value per column in
/// metadata order, null where [values] has none.
List<Object?> rawRow(String model, Map<String, Object?> values) => [
      for (final column in schemaMeta.model(model)!.columns)
        values[column.name],
    ];

final _at = DateTime.utc(2030, 1, 2, 3, 4, 5);

List<Object?> userRow(String id, String name, {String? bio}) => rawRow('User', {
      'id': id,
      'name': name,
      'email': '${name.toLowerCase()}@example.com',
      'emailVerified': false,
      'bio': bio,
      'role': 'ADMIN',
      'roles': ['STAFF', 'ADMIN'],
      'interests': ['chess'],
      'loginCount': 2,
      'createdAt': _at,
      'updatedAt': _at,
    });

void main() {
  late ScriptedAdapter adapter;
  late PrismaClient prisma;

  setUp(() {
    adapter = ScriptedAdapter();
    prisma = PrismaClient(adapter: adapter);
  });

  group('delegates', () {
    test('findMany sends the typed filter and decodes typed records', () async {
      adapter.answer([userRow('u1', 'Ada', bio: 'hi'), userRow('u2', 'Bob')]);

      final users = await prisma.user.findMany(
        where: const UserWhereInput(
          email: StringFilter(endsWith: '@example.com', mode: 'insensitive'),
          role: UserRoleFilter(in_: [UserRole.admin, UserRole.staff]),
          loginCount: IntFilter(gte: 1),
        ),
        orderBy: const UserOrderByInput(name: SortOrder.desc),
        take: 10,
        skip: 5,
      );

      final sql = adapter.sql.single;
      expect(sql, contains('FROM "users" AS "t0"'));
      expect(sql, contains('"t0"."email" ILIKE'));
      expect(sql, contains('"t0"."role" IN'));
      expect(sql, contains('"t0"."loginCount" >='));
      expect(sql, contains('ORDER BY "t0"."name" DESC'));
      expect(adapter.values(0), containsAll(['ADMIN', 'STAFF', 1, 10, 5]));

      expect(users, hasLength(2));
      final ada = users.first;
      expect(ada.id, 'u1');
      expect(ada.bio, 'hi');
      expect(ada.role, UserRole.admin);
      expect(ada.roles, [UserRole.staff, UserRole.admin]);
      expect(ada.interests, ['chess']);
      expect(ada.createdAt, _at);
      expect(ada.sessions, isNull);
      expect(users.last.bio, isNull);
    });

    test('create sends only what was given, enums by database label', () async {
      // Raw rows are keyed by field name; the value is the database label.
      adapter.answer([
        rawRow('Appointment', {'id': 'a1', 'status': 'in-progress'}),
      ]);

      final appointment = await prisma.appointment.create(
        data: const CreateAppointmentInput(
          status: AppointmentStatus.inProgress,
        ),
      );

      final sql = adapter.sql.single;
      expect(sql, startsWith('INSERT INTO "Appointment"'));
      expect(sql, contains('"requestStatus"'));
      // Only the generated id and the given status are inserted.
      expect(sql, contains('("id", "requestStatus") VALUES'));
      expect(adapter.values(0), contains('in-progress'));
      expect(appointment.status, AppointmentStatus.inProgress);
      expect(appointment.classId, isNull);
    });

    test('update: null leaves a field alone, setNull clears it', () async {
      adapter.answer([userRow('u1', 'Ada')]);
      await prisma.user.update(
        where: const UserWhereUniqueInput(id: 'u1'),
        data: const UpdateUserInput(name: 'Ada L.'),
        setNull: const [UserScalarField.bio, UserScalarField.about],
      );
      final sql = adapter.sql.single;
      expect(sql, startsWith('UPDATE "users"'));
      expect(sql, contains('"name" ='));
      expect(sql, contains('"bio" ='));
      expect(sql, contains('"about" ='));
      expect(sql, isNot(contains('"email" =')));
      expect(sql, contains('WHERE'));
      expect(adapter.values(0), containsAll(['Ada L.', null, 'u1']));
    });

    test('a unique input that is not one unique key never reaches SQL',
        () async {
      for (final where in const [
        UserWhereUniqueInput(),
        UserWhereUniqueInput(id: 'u1', email: 'a@b.c'),
      ]) {
        await expectLater(
          prisma.user.findUnique(where: where),
          throwsA(isA<InvalidWhereUniqueException>()),
        );
        await expectLater(
          prisma.user.update(where: where, data: const UpdateUserInput()),
          throwsA(isA<InvalidWhereUniqueException>()),
        );
        await expectLater(
          prisma.user.delete(where: where),
          throwsA(isA<InvalidWhereUniqueException>()),
        );
        await expectLater(
          prisma.user.upsert(
            where: where,
            create: const CreateUserInput(name: 'x', email: 'x@y.z'),
            update: const UpdateUserInput(),
          ),
          throwsA(isA<InvalidWhereUniqueException>()),
        );
      }
      expect(adapter.statements, isEmpty);
    });

    test('a compound unique key', () async {
      adapter.answer([
        rawRow('OrgInvoiceCounter', {
          'organizationId': 'o1',
          'fiscalYear': 2030,
          'next': 4,
        }),
      ]);
      final counter = await prisma.orgInvoiceCounter.findUnique(
        where: const OrgInvoiceCounterWhereUniqueInput(
          organizationId_fiscalYear:
              OrgInvoiceCounterOrganizationIdFiscalYearCompoundUnique(
            organizationId: 'o1',
            fiscalYear: 2030,
          ),
        ),
      );
      expect(counter!.next, 4);
      expect(adapter.values(0), containsAll(['o1', 2030]));
    });

    test('count, updateMany, deleteMany', () async {
      adapter.answer([
        [3],
      ]);
      expect(await prisma.user.count(), 3);
      expect(adapter.sql.single, contains('COUNT(*)'));

      await prisma.user.updateMany(data: const UpdateUserInput(loginCount: 0));
      await prisma.user.deleteMany(
        where: const UserWhereInput(name: StringFilter(equals: 'x')),
      );
      expect(adapter.sql[1], startsWith('UPDATE "users"'));
      expect(adapter.sql[2], startsWith('DELETE FROM "users"'));
    });

    test('include runs one more query and fills the relation', () async {
      adapter
        ..answer([userRow('u1', 'Ada')])
        ..answer([
          rawRow('Session', {
            'id': 's1',
            'token': 't1',
            'userId': 'u1',
            'expiresAt': _at,
          }),
        ]);
      final user = await prisma.user.findUnique(
        where: const UserWhereUniqueInput(id: 'u1'),
        include: const UserInclude(sessions: SessionInclude()),
      );
      expect(adapter.statements, hasLength(2));
      expect(user!.sessions!.single.token, 't1');
      expect(user.sessions!.single.user, isNull);
    });

    test('the renamed model and member are reachable', () async {
      adapter.answer([
        rawRow('PlanMaterial', {
          'id': 'm1',
          'title': 'Notes',
          'metadata': <String, Object?>{},
        }),
      ]);
      final materials = await prisma.planMaterial.findMany(
        where: const PlanMaterialWhereInput(
          classRef: ClassModelRelationFilter(
            is_: ClassModelWhereInput(
              status:
                  AppointmentStatusFilter(equals: AppointmentStatus.approved),
            ),
          ),
        ),
      );
      expect(adapter.sql.single, contains('EXISTS'));
      expect(adapter.sql.single, contains('"Class"'));
      expect(materials.single.classRef, isNull);
      expect(prisma.classModel, isA<ClassModelDelegate>());
    });

    test(r'$transaction passes a client bound to the transaction', () async {
      adapter.answer([
        [1],
      ]);
      final count = await prisma.$transaction((tx) {
        expect(tx.$engine.isTransaction, isTrue);
        return tx.user.count();
      });
      expect(count, 1);
      expect(adapter.transactions, 1);
      expect(adapter.commits, 1);

      await expectLater(
        prisma.$transaction<void>((tx) async => throw StateError('stop')),
        throwsStateError,
      );
      expect(adapter.rollbacks, 1);
    });

    test(r'$disconnect closes the adapter', () async {
      await prisma.$disconnect();
      expect(adapter.closed, isTrue);
    });
  });

  group('inputs', () {
    test('an empty where input is no filter', () {
      expect(const UserWhereInput().toWhere(), isNull);
    });

    test('AND, OR, NOT and relation filters become runtime conditions', () {
      final where = const UserWhereInput(
        AND: [
          UserWhereInput(name: StringFilter(equals: 'a')),
          UserWhereInput(),
        ],
        OR: [UserWhereInput(bio: StringFilter(isNull: true))],
        NOT: UserWhereInput(loginCount: IntFilter(lt: 1)),
        sessions: SessionListRelationFilter(
          some: SessionWhereInput(),
          none: SessionWhereInput(token: StringFilter(equals: 't')),
        ),
        profile: ConsultantProfileRelationFilter(isNull: false),
      ).toWhere();

      final parts = (where! as rt.AndWhere).operands;
      expect(parts.whereType<rt.RelationWhere>().map((r) => r.quantifier), [
        rt.RelationQuantifier.some,
        rt.RelationQuantifier.none,
        rt.RelationQuantifier.isNotMatch,
      ]);
      final and = parts.whereType<rt.AndWhere>().single;
      // An empty member of AND holds for every record.
      expect(and.operands.last, same(const rt.AndWhere([])));
      expect(parts.whereType<rt.OrWhere>().single.operands, hasLength(1));
      expect(parts.whereType<rt.NotWhere>(), hasLength(1));
    });

    test('an empty `is_` means "there is a related record"', () {
      final where = const PaymentWhereInput(
        parentPayment: PaymentRelationFilter(is_: PaymentWhereInput()),
      ).toWhere()! as rt.RelationWhere;
      expect(where.quantifier, rt.RelationQuantifier.isMatch);
      expect(where.where, isNotNull);

      final none = const PaymentWhereInput(
        parentPayment: PaymentRelationFilter(isNull: true),
      ).toWhere()! as rt.RelationWhere;
      expect(none.quantifier, rt.RelationQuantifier.isMatch);
      expect(none.where, isNull);
    });

    test('create input: required fields are required, the rest optional', () {
      const minimal = CreateUserInput(name: 'Ada', email: 'ada@example.com');
      expect(minimal.toData(), {'name': 'Ada', 'email': 'ada@example.com'});

      final full = CreateUserInput(
        id: 'u1',
        name: 'Ada',
        email: 'ada@example.com',
        role: UserRole.staff,
        roles: const [UserRole.admin],
        dateOfBirth: DateTime.utc(1990),
      ).toData();
      expect(full['id'], 'u1');
      expect(full['role'], 'STAFF');
      expect(full['roles'], ['ADMIN']);
      expect(full['dateOfBirth'], DateTime.utc(1990));
      expect(full.containsKey('bio'), isFalse);
    });

    test('order by follows declaration order', () {
      final order = const UserOrderByInput(
        createdAt: SortOrder.desc,
        name: SortOrder.asc,
      ).toOrderBy();
      expect([for (final o in order) o.field], ['name', 'createdAt']);
      expect(order.last.direction, rt.SortDirection.desc);
    });

    test('include nests', () {
      final include = const UserInclude(
        payment: PaymentInclude(appointment: AppointmentInclude()),
        sessions: SessionInclude(),
      ).toInclude();
      // Keys are schema field names, not Dart member names.
      expect(include.relations.keys, ['Payment', 'sessions']);
      expect(
        include.relations['Payment']!.include!.relations.keys,
        ['appointment'],
      );
      expect(include.relations['sessions']!.include, isNull);
    });

    test('scalar field enum carries schema field names', () {
      expect(UserScalarField.bio.fieldName, 'bio');
      expect(UserScalarField.values, hasLength(13));
    });
  });

  group('model classes', () {
    User user({String? bio = 'hi'}) => User(
          id: 'u1',
          name: 'Ada',
          email: 'ada@example.com',
          emailVerified: true,
          bio: bio,
          role: UserRole.admin,
          roles: const [UserRole.staff],
          interests: const ['chess'],
          loginCount: 1,
          createdAt: _at,
          updatedAt: _at,
        );

    test('equality and hashCode compare by value, lists included', () {
      expect(user(), user());
      expect(user().hashCode, user().hashCode);
      expect(user(), isNot(user(bio: 'other')));
      expect(
        user().copyWith(interests: ['chess']),
        user(),
        reason: 'equal lists, different instances',
      );
    });

    test('copyWith replaces fields and can set null', () {
      final changed = user().copyWith(name: 'Bob', bio: null);
      expect(changed.name, 'Bob');
      expect(changed.bio, isNull);
      expect(changed.email, 'ada@example.com');
      expect(user().copyWith().bio, 'hi');
      expect(user().copyWith(), user());
    });

    test('toJson is JSON-encodable and keyed by schema field names', () {
      final json = user().toJson();
      expect(json['role'], 'ADMIN');
      expect(json['roles'], ['STAFF']);
      expect(json['createdAt'], '2030-01-02T03:04:05.000Z');
      expect(json.containsKey('sessions'), isFalse);
      expect(() => jsonEncode(user()), returnsNormally);
      expect('${user()}', startsWith('User('));
    });

    test('fromRow reads loaded relations, at any depth', () {
      final row = <String, Object?>{
        'id': 'p1',
        'userId': 'u1',
        'appointmentId': 'a1',
        'amountPaise': BigInt.from(5),
        'currency': 'USD',
        'exchangeRateAtCheckout': null,
        'parentPaymentId': null,
        'refundOfId': null,
        'createdAt': _at,
        'appointment': <String, Object?>{
          'id': 'a1',
          'classId': null,
          'status': 'IN_PROGRESS',
          'notes': [1, 'two'],
          'class': null,
        },
        'childPayments': <Object?>[],
      };
      final payment = Payment.fromRow(row);
      expect(payment.currency, Currency.usd);
      expect(payment.amountPaise, BigInt.from(5));
      expect(payment.appointment!.status, AppointmentStatus.inProgress);
      expect(payment.appointment!.notes, [1, 'two']);
      expect(payment.appointment!.classRef, isNull);
      expect(payment.childPayments, isEmpty);
      expect(payment.parentPayment, isNull);
      expect(payment.toJson()['appointment'], isA<Map<String, Object?>>());
    });

    test('an unknown enum value is a typed error', () {
      expect(
        () => UserRole.fromSchemaName('OWNER'),
        throwsA(isA<InvalidFieldValueException>()),
      );
      expect(UserRole.admin.toJson(), 'ADMIN');
      expect(AppointmentStatus.inProgress.schemaName, 'IN_PROGRESS');
    });
  });

  group('metadata', () {
    test('the generated constant equals what the schema bridge builds', () {
      // Spot checks; the runtime's own tests cover the bridge in full.
      final user = schemaMeta.model('User')!;
      expect(user.table, 'users');
      expect(user.columns, hasLength(13));
      expect(user.column('id')!.generated, rt.GeneratedValue.cuid);
      final following = user.relation('following')!;
      expect(following.joinTable, '_UserFollows');
      expect(following.localJoinColumn, 'B');
      expect(
        schemaMeta.enumMeta('AppointmentStatus')!.values[2].dbName,
        'in-progress',
      );
      expect(schemaMeta.models, hasLength(18));
    });
  });
}
