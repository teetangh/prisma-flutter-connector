// End to end: the client generated from the synthetic fixture, against a
// PostgreSQL database whose tables the Prisma CLI created from the same
// fixture (tool/db).
//
// Skipped unless PFC_TEST_DATABASE_URL is set. Every test empties all tables
// first, so the suite refuses any host other than the local machine.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:decimal/decimal.dart';
import 'package:pfc_runtime/pfc_runtime.dart' show RelationLink, RelationMeta;
import 'package:pfc_runtime/postgres.dart';
import 'package:postgres/postgres.dart' as pg;
import 'package:test/test.dart';

import '../golden/synthetic/index.dart';

const _urlVariable = 'PFC_TEST_DATABASE_URL';
const _localHosts = {'localhost', '127.0.0.1', '::1'};

void main() {
  final url = Platform.environment[_urlVariable];
  if (url == null || url.isEmpty) {
    test(
      'generated client, end to end',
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

  late pg.Connection raw;
  late PrismaClient prisma;

  String quote(String name) => '"${name.replaceAll('"', '""')}"';
  String literal(Object value) =>
      value is int ? '$value' : "'${'$value'.replaceAll("'", "''")}'";

  List<RelationMeta> manyToMany() => [
        for (final model in schemaMeta.models)
          for (final relation in model.relations)
            if (relation.link == RelationLink.manyToMany) relation,
      ];

  /// Insert a join-table row for a many-to-many field, using the join table
  /// and columns in the generated metadata. (The client has no nested
  /// writes yet.)
  Future<void> link(
    String model,
    String field,
    Object localId,
    Object targetId,
  ) async {
    final relation = schemaMeta.model(model)!.relation(field)!;
    await raw.execute(
      'INSERT INTO ${quote(relation.joinTable!)} '
      '(${quote(relation.localJoinColumn!)}, '
      '${quote(relation.targetJoinColumn!)}) '
      'VALUES (${literal(localId)}, ${literal(targetId)})',
    );
  }

  Future<User> createUser(String name) => prisma.user.create(
        data: CreateUserInput(
          name: name,
          email: '${name.toLowerCase()}@example.com',
        ),
      );

  setUpAll(() async {
    if (!_localHosts.contains(uri.host)) {
      throw StateError(
        'Refusing to run against "${uri.host}": this suite empties every '
        'table and only runs against a database on the local machine.',
      );
    }
    raw = await pg.Connection.open(
      endpoint,
      settings: const pg.ConnectionSettings(sslMode: pg.SslMode.disable),
    );
    final pool = pg.Pool<Object?>.withEndpoints(
      [endpoint],
      settings: const pg.PoolSettings(
        maxConnectionCount: 4,
        sslMode: pg.SslMode.disable,
      ),
    );
    prisma = PrismaClient(adapter: PostgresAdapter.pool(pool));
  });

  tearDownAll(() async {
    await prisma.$disconnect();
    await raw.close();
  });

  setUp(() async {
    final tables = {
      for (final model in schemaMeta.models) model.table,
      for (final relation in manyToMany()) relation.joinTable!,
    };
    await raw.execute(
      'TRUNCATE ${tables.map(quote).join(', ')} RESTART IDENTITY CASCADE',
    );
  });

  group('create, read, update, delete', () {
    test('create returns a typed record with defaults filled in', () async {
      final user = await prisma.user.create(
        data: CreateUserInput(
          name: 'Ada',
          email: 'ada@example.com',
          role: UserRole.admin,
          roles: const [UserRole.staff, UserRole.admin],
          interests: const ['chess', 'maths'],
          dateOfBirth: DateTime.utc(1990, 12, 10),
          loginCount: 3,
        ),
      );

      expect(user.id, matches(RegExp(r'^c[a-z0-9]{24}$')));
      expect(user.name, 'Ada');
      expect(user.emailVerified, isFalse);
      expect(user.bio, isNull);
      expect(user.role, UserRole.admin);
      expect(user.roles, [UserRole.staff, UserRole.admin]);
      expect(user.interests, ['chess', 'maths']);
      expect(user.dateOfBirth, DateTime.utc(1990, 12, 10));
      expect(user.loginCount, 3);
      expect(user.createdAt.isUtc, isTrue);
      // Relations are not loaded unless included.
      expect(user.sessions, isNull);
      expect(user.profile, isNull);

      final plain = await createUser('Bob');
      expect(plain.role, UserRole.consultee);
      expect(plain.roles, [UserRole.consultee]);
      expect(plain.interests, isEmpty);
    });

    test('findUnique, findFirst, findMany, count', () async {
      final ada = await createUser('Ada');
      await createUser('Bob');
      await createUser('Cyd');

      final byId = await prisma.user.findUnique(
        where: UserWhereUniqueInput(id: ada.id),
      );
      expect(byId, ada);
      final byEmail = await prisma.user.findUnique(
        where: const UserWhereUniqueInput(email: 'bob@example.com'),
      );
      expect(byEmail!.name, 'Bob');
      expect(
        await prisma.user.findUnique(
          where: const UserWhereUniqueInput(email: 'nobody@example.com'),
        ),
        isNull,
      );

      final page = await prisma.user.findMany(
        where: const UserWhereInput(
          email: StringFilter(endsWith: '@EXAMPLE.com', mode: 'insensitive'),
          NOT: UserWhereInput(name: StringFilter(equals: 'Cyd')),
        ),
        orderBy: const UserOrderByInput(name: SortOrder.desc),
        take: 5,
      );
      expect([for (final u in page) u.name], ['Bob', 'Ada']);

      final first = await prisma.user.findFirst(
        where: const UserWhereInput(
          OR: [
            UserWhereInput(name: StringFilter(equals: 'Cyd')),
            UserWhereInput(name: StringFilter(equals: 'Bob')),
          ],
        ),
        orderBy: const UserOrderByInput(name: SortOrder.asc),
      );
      expect(first!.name, 'Bob');

      expect(await prisma.user.count(), 3);
      expect(
        await prisma.user.count(
          where: const UserWhereInput(name: StringFilter(in_: ['Ada', 'Zed'])),
        ),
        1,
      );
    });

    test('update, setNull, updateMany', () async {
      final ada = await prisma.user.create(
        data: const CreateUserInput(
          name: 'Ada',
          email: 'ada@example.com',
          bio: 'first',
        ),
      );
      final renamed = await prisma.user.update(
        where: UserWhereUniqueInput(id: ada.id),
        data: const UpdateUserInput(name: 'Ada L.', role: UserRole.staff),
      );
      expect(renamed.name, 'Ada L.');
      expect(renamed.role, UserRole.staff);
      expect(renamed.bio, 'first');

      final cleared = await prisma.user.update(
        where: const UserWhereUniqueInput(email: 'ada@example.com'),
        data: const UpdateUserInput(),
        setNull: const [UserScalarField.bio],
      );
      expect(cleared.bio, isNull);

      await createUser('Bob');
      final changed = await prisma.user.updateMany(
        where: const UserWhereInput(bio: StringFilter(isNull: true)),
        data: const UpdateUserInput(loginCount: 7),
      );
      expect(changed, 2);
      expect(
        await prisma.user.count(
          where: const UserWhereInput(loginCount: IntFilter(equals: 7)),
        ),
        2,
      );
    });

    test('upsert, delete, deleteMany', () async {
      const where = SupportCaseCounterWhereUniqueInput(year: 2030);
      final created = await prisma.supportCaseCounter.upsert(
        where: where,
        create: const CreateSupportCaseCounterInput(year: 2030),
        update: const UpdateSupportCaseCounterInput(next: 9),
      );
      expect(created.next, 1);
      final updated = await prisma.supportCaseCounter.upsert(
        where: where,
        create: const CreateSupportCaseCounterInput(year: 2030),
        update: const UpdateSupportCaseCounterInput(next: 9),
      );
      expect(updated.next, 9);
      expect(await prisma.supportCaseCounter.count(), 1);

      final removed = await prisma.supportCaseCounter.delete(where: where);
      expect(removed, updated);
      await expectLater(
        prisma.supportCaseCounter.delete(where: where),
        throwsA(isA<RecordNotFoundException>()),
      );

      await createUser('Ada');
      await createUser('Bob');
      expect(
        await prisma.user.deleteMany(
          where: const UserWhereInput(name: StringFilter(equals: 'Ada')),
        ),
        1,
      );
      expect(await prisma.user.deleteMany(), 1);
    });

    test('BigInt, Decimal, Bytes, Json and mapped enum values', () async {
      final ada = await createUser('Ada');
      final big = BigInt.parse('9007199254740993');
      final payment = await prisma.payment.create(
        data: CreatePaymentInput(
          userId: ada.id,
          amountPaise: big,
          currency: Currency.usd,
          exchangeRateAtCheckout: Decimal.parse('83.123456'),
        ),
      );
      expect(payment.amountPaise, big);
      expect(payment.currency, Currency.usd);
      expect(payment.exchangeRateAtCheckout, Decimal.parse('83.123456'));

      final found = await prisma.payment.findMany(
        where: PaymentWhereInput(
          amountPaise: BigIntFilter(equals: big),
          currency: const CurrencyFilter(in_: [Currency.usd]),
          exchangeRateAtCheckout: DecimalFilter(gt: Decimal.parse('83')),
        ),
      );
      expect(found, [payment]);

      final bytes = Uint8List.fromList([0, 1, 254, 255]);
      final material = await prisma.planMaterial.create(
        data: CreatePlanMaterialInput(
          title: 'Notes',
          content: bytes,
          metadata: const {
            'pages': 3,
            'tags': ['a', 'b'],
          },
        ),
      );
      expect(material.content, bytes);
      expect(material.metadata, {
        'pages': 3,
        'tags': ['a', 'b'],
      });

      final appointment = await prisma.appointment.create(
        data: const CreateAppointmentInput(
          status: AppointmentStatus.inProgress,
        ),
      );
      expect(appointment.status, AppointmentStatus.inProgress);
      final stored = await raw.execute(
        'SELECT "requestStatus"::text FROM "Appointment"',
      );
      expect(stored.single.single, 'in-progress');

      // Every record can be written as JSON.
      for (final record in [ada, payment, material, appointment]) {
        expect(() => jsonEncode(record), returnsNormally);
      }
      expect(payment.toJson()['amountPaise'], '9007199254740993');
    });
  });

  group('unique keys', () {
    test('a write without exactly one unique key is refused', () async {
      await createUser('Ada');
      await createUser('Bob');

      for (final where in const [
        UserWhereUniqueInput(),
        UserWhereUniqueInput(id: 'x', email: 'ada@example.com'),
      ]) {
        await expectLater(
          prisma.user.update(
            where: where,
            data: const UpdateUserInput(name: 'x'),
          ),
          throwsA(isA<InvalidWhereUniqueException>()),
        );
        await expectLater(
          prisma.user.delete(where: where),
          throwsA(isA<InvalidWhereUniqueException>()),
        );
        await expectLater(
          prisma.user.findUnique(where: where),
          throwsA(isA<InvalidWhereUniqueException>()),
        );
      }

      final users = await prisma.user.findMany(
        orderBy: const UserOrderByInput(name: SortOrder.asc),
      );
      expect([for (final u in users) u.name], ['Ada', 'Bob']);
    });

    test('compound primary key and compound unique key', () async {
      final org = await prisma.organization.create(
        data: const CreateOrganizationInput(name: 'Acme'),
      );
      for (final year in [2029, 2030]) {
        await prisma.orgInvoiceCounter.create(
          data: CreateOrgInvoiceCounterInput(
            organizationId: org.id,
            fiscalYear: year,
          ),
        );
      }
      final where = OrgInvoiceCounterWhereUniqueInput(
        organizationId_fiscalYear:
            OrgInvoiceCounterOrganizationIdFiscalYearCompoundUnique(
          organizationId: org.id,
          fiscalYear: 2030,
        ),
      );
      final bumped = await prisma.orgInvoiceCounter.update(
        where: where,
        data: const UpdateOrgInvoiceCounterInput(next: 41),
      );
      expect(bumped.next, 41);
      expect(bumped.fiscalYear, 2030);
      await prisma.orgInvoiceCounter.delete(where: where);
      final left = await prisma.orgInvoiceCounter.findMany();
      expect(left.single.fiscalYear, 2029);
      expect(left.single.next, 1);
    });

    test('database errors arrive as typed exceptions', () async {
      await createUser('Ada');
      await expectLater(
        createUser('Ada'),
        throwsA(isA<UniqueConstraintException>()),
      );
      await expectLater(
        prisma.session.create(
          data: CreateSessionInput(
            token: 't',
            userId: 'no-such-user',
            expiresAt: DateTime.utc(2031),
          ),
        ),
        throwsA(isA<ForeignKeyException>()),
      );
    });
  });

  group('relations', () {
    late User ada;
    late User bob;
    late ConsultantProfile profile;
    late ClassPlan plan;
    late ClassModel firstClass;
    late ClassModel secondClass;
    late Appointment appointment;
    late Payment payment;
    late Payment sideCharge;
    late Payment refund;
    late Organization acme;
    late Organization globex;
    late Contract contract;
    late RateCard card;
    late SubDomain algebra;
    late Tag tagOne;
    late Topic topic;

    setUp(() async {
      ada = await createUser('Ada');
      bob = await createUser('Bob');
      for (final token in ['s2', 's1']) {
        await prisma.session.create(
          data: CreateSessionInput(
            token: token,
            userId: ada.id,
            expiresAt: DateTime.utc(2031),
          ),
        );
      }
      profile = await prisma.consultantProfile.create(
        data: CreateConsultantProfileInput(userId: ada.id),
      );
      plan = await prisma.classPlan.create(
        data: CreateClassPlanInput(
          title: 'Plan',
          consultantProfileId: profile.id,
        ),
      );
      firstClass = await prisma.classModel.create(
        data: CreateClassModelInput(
          classPlanId: plan.id,
          startsAt: DateTime.utc(2031, 1, 1),
        ),
      );
      secondClass = await prisma.classModel.create(
        data: CreateClassModelInput(
          classPlanId: plan.id,
          startsAt: DateTime.utc(2031, 1, 2),
          sharedRecordingsFromId: firstClass.id,
        ),
      );
      for (final title in ['m1', 'm2']) {
        await prisma.planMaterial.create(
          data: CreatePlanMaterialInput(
            title: title,
            classId: firstClass.id,
            classPlanId: plan.id,
          ),
        );
      }
      await prisma.planMaterial.create(
        data: const CreatePlanMaterialInput(title: 'loose'),
      );
      appointment = await prisma.appointment.create(
        data: CreateAppointmentInput(classId: firstClass.id),
      );
      payment = await prisma.payment.create(
        data: CreatePaymentInput(
          userId: ada.id,
          appointmentId: appointment.id,
          amountPaise: BigInt.from(1000),
        ),
      );
      sideCharge = await prisma.payment.create(
        data: CreatePaymentInput(
          userId: ada.id,
          amountPaise: BigInt.from(50),
          parentPaymentId: payment.id,
        ),
      );
      refund = await prisma.payment.create(
        data: CreatePaymentInput(
          userId: ada.id,
          amountPaise: BigInt.from(-1000),
          refundOfId: payment.id,
        ),
      );

      acme = await prisma.organization.create(
        data: const CreateOrganizationInput(name: 'Acme'),
      );
      globex = await prisma.organization.create(
        data: const CreateOrganizationInput(name: 'Globex'),
      );
      await prisma.organizationTaxInfo.create(
        data: CreateOrganizationTaxInfoInput(
          organizationId: acme.id,
          gstin: 'G1',
        ),
      );
      contract = await prisma.contract.create(
        data: CreateContractInput(organizationId: acme.id),
      );
      card = await prisma.rateCard.create(
        data: CreateRateCardInput(ownerContractId: contract.id),
      );
      contract = await prisma.contract.update(
        where: ContractWhereUniqueInput(id: contract.id),
        data: UpdateContractInput(rateCardId: card.id),
      );

      algebra = await prisma.subDomain.create(
        data: const CreateSubDomainInput(name: 'Algebra'),
      );
      final geometry = await prisma.subDomain.create(
        data: const CreateSubDomainInput(name: 'Geometry'),
      );
      tagOne = await prisma.tag.create(
        data: const CreateTagInput(name: 'one'),
      );
      await prisma.tag.create(data: const CreateTagInput(name: 'two'));
      topic = await prisma.topic.create(
        data: const CreateTopicInput(name: 'Sets'),
      );

      await link('ConsultantProfile', 'subDomains', profile.id, algebra.id);
      await link('ConsultantProfile', 'subDomains', profile.id, geometry.id);
      await link('ConsultantProfile', 'tags', profile.id, tagOne.id);
      await link('Topic', 'classPlans', topic.id, plan.id);
      // Ada follows Bob.
      await link('User', 'following', ada.id, bob.id);
    });

    test('one-to-many and its back-reference', () async {
      final users = await prisma.user.findMany(
        orderBy: const UserOrderByInput(name: SortOrder.asc),
        include: const UserInclude(sessions: SessionInclude()),
      );
      expect(
        [for (final s in users[0].sessions!) s.token],
        unorderedEquals(['s1', 's2']),
      );
      expect(users[1].sessions, isEmpty);

      final sessions = await prisma.session.findMany(
        include: const SessionInclude(user: UserInclude()),
      );
      expect(sessions, hasLength(2));
      expect({for (final s in sessions) s.user!.email}, {'ada@example.com'});
    });

    test('one-to-one: foreign key as primary key, and unique foreign key',
        () async {
      final withInfo = await prisma.organization.findUnique(
        where: OrganizationWhereUniqueInput(id: acme.id),
        include:
            const OrganizationInclude(taxInfo: OrganizationTaxInfoInclude()),
      );
      expect(withInfo!.taxInfo!.gstin, 'G1');
      final without = await prisma.organization.findUnique(
        where: OrganizationWhereUniqueInput(id: globex.id),
        include:
            const OrganizationInclude(taxInfo: OrganizationTaxInfoInclude()),
      );
      expect(without!.taxInfo, isNull);

      final info = await prisma.organizationTaxInfo.findUnique(
        where: OrganizationTaxInfoWhereUniqueInput(organizationId: acme.id),
        include: const OrganizationTaxInfoInclude(
          organization: OrganizationInclude(),
        ),
      );
      expect(info!.organization!.name, 'Acme');

      final user = await prisma.user.findUnique(
        where: UserWhereUniqueInput(id: ada.id),
        include: const UserInclude(profile: ConsultantProfileInclude()),
      );
      expect(user!.profile!.id, profile.id);
    });

    test('two named relations between the same pair of models', () async {
      final loaded = await prisma.contract.findUnique(
        where: ContractWhereUniqueInput(id: contract.id),
        include: const ContractInclude(
          rateCard: RateCardInclude(),
          ownedRateCards: RateCardInclude(),
          organization: OrganizationInclude(),
        ),
      );
      expect(loaded!.rateCard!.id, card.id);
      expect([for (final c in loaded.ownedRateCards!) c.id], [card.id]);
      expect(loaded.organization!.name, 'Acme');

      final loadedCard = await prisma.rateCard.findUnique(
        where: RateCardWhereUniqueInput(id: card.id),
        include: const RateCardInclude(
          ownerContract: ContractInclude(),
          contracts: ContractInclude(),
        ),
      );
      expect(loadedCard!.ownerContract!.id, contract.id);
      expect([for (final c in loadedCard.contracts!) c.id], [contract.id]);
    });

    test('self-relations', () async {
      final parent = await prisma.payment.findUnique(
        where: PaymentWhereUniqueInput(id: payment.id),
        include: const PaymentInclude(
          childPayments: PaymentInclude(),
          parentPayment: PaymentInclude(),
          refund: PaymentInclude(),
          refundOf: PaymentInclude(),
        ),
      );
      expect([for (final p in parent!.childPayments!) p.id], [sideCharge.id]);
      expect(parent.parentPayment, isNull);
      expect(parent.refund!.id, refund.id);
      expect(parent.refundOf, isNull);

      final byRefundKey = await prisma.payment.findUnique(
        where: PaymentWhereUniqueInput(refundOfId: payment.id),
        include: const PaymentInclude(refundOf: PaymentInclude()),
      );
      expect(byRefundKey!.id, refund.id);
      expect(byRefundKey.refundOf!.id, payment.id);

      final shared = await prisma.classModel.findUnique(
        where: ClassModelWhereUniqueInput(id: firstClass.id),
        include: const ClassModelInclude(
          sharedRecordingsTo: ClassModelInclude(),
          sharedRecordingsFrom: ClassModelInclude(),
        ),
      );
      expect(
        [for (final c in shared!.sharedRecordingsTo!) c.id],
        [secondClass.id],
      );
      expect(shared.sharedRecordingsFrom, isNull);
    });

    test('composite foreign key, through renamed members', () async {
      final loaded = await prisma.classModel.findUnique(
        where: ClassModelWhereUniqueInput(
          id_classPlanId: ClassModelIdClassPlanIdCompoundUnique(
            id: firstClass.id,
            classPlanId: plan.id,
          ),
        ),
        include: const ClassModelInclude(materials: PlanMaterialInclude()),
      );
      expect(
        [for (final m in loaded!.materials!) m.title],
        unorderedEquals(['m1', 'm2']),
      );

      final materials = await prisma.planMaterial.findMany(
        orderBy: const PlanMaterialOrderByInput(title: SortOrder.asc),
        include: const PlanMaterialInclude(classRef: ClassModelInclude()),
      );
      expect([for (final m in materials) m.title], ['loose', 'm1', 'm2']);
      expect(materials[0].classRef, isNull);
      expect(materials[1].classRef!.id, firstClass.id);
    });

    test('implicit many-to-many, both forms and both directions', () async {
      final loaded = await prisma.consultantProfile.findUnique(
        where: ConsultantProfileWhereUniqueInput(userId: ada.id),
        include: const ConsultantProfileInclude(
          subDomains: SubDomainInclude(),
          tags: TagInclude(),
        ),
      );
      expect(
        [for (final d in loaded!.subDomains!) d.name],
        unorderedEquals(['Algebra', 'Geometry']),
      );
      expect([for (final t in loaded.tags!) t.id], [tagOne.id]);

      final domain = await prisma.subDomain.findUnique(
        where: const SubDomainWhereUniqueInput(name: 'Algebra'),
        include: const SubDomainInclude(
          consultantProfiles: ConsultantProfileInclude(),
        ),
      );
      expect([for (final p in domain!.consultantProfiles!) p.id], [profile.id]);
      expect(domain.id, algebra.id);

      // The relation is named "TopicToClassPlan".
      final loadedTopic = await prisma.topic.findUnique(
        where: TopicWhereUniqueInput(id: topic.id),
        include: const TopicInclude(classPlans: ClassPlanInclude()),
      );
      expect([for (final p in loadedTopic!.classPlans!) p.id], [plan.id]);
      final loadedPlan = await prisma.classPlan.findUnique(
        where: ClassPlanWhereUniqueInput(id: plan.id),
        include: const ClassPlanInclude(topics: TopicInclude()),
      );
      expect([for (final t in loadedPlan!.topics!) t.id], [topic.id]);
    });

    test('many-to-many self-relation keeps its two sides apart', () async {
      const include = UserInclude(
        following: UserInclude(),
        followedBy: UserInclude(),
      );
      final follower = await prisma.user.findUnique(
        where: UserWhereUniqueInput(id: ada.id),
        include: include,
      );
      expect([for (final u in follower!.following!) u.id], [bob.id]);
      expect(follower.followedBy, isEmpty);

      final followed = await prisma.user.findUnique(
        where: UserWhereUniqueInput(id: bob.id),
        include: include,
      );
      expect(followed!.following, isEmpty);
      expect([for (final u in followed.followedBy!) u.id], [ada.id]);
    });

    test('self-relation: a raw join row lands on the side Prisma\'s rule gives',
        () async {
      // Prisma's rule (prisma/prisma-engines at commit d1b3f377):
      //  - psl/parser-database/src/relations.rs, ingest_relation: for a
      //    many-to-many self-relation, side A is the relation field whose
      //    name sorts first. Here that is `followedBy` (< `following`).
      //  - query-compiler/query-builders/sql-query-builder/src/
      //    model_extensions/relation.rs, identifier_columns / join_columns:
      //    for the field on side A, the record's own id is in column "A"
      //    and the related ids are in column "B"; reversed for side B.
      // So a row (A: x, B: y) means x.followedBy contains y and y.following
      // contains x: y follows x.
      //
      // The row is written with the literal column names, not through the
      // generated metadata, so this fails if the metadata has the sides the
      // wrong way round. Cyd and Dee are used so the pair differs from the
      // one written through the metadata in setUp.
      final cyd = await createUser('Cyd');
      final dee = await createUser('Dee');
      await raw.execute(
        'INSERT INTO "_UserFollows" ("A", "B") '
        'VALUES (${literal(cyd.id)}, ${literal(dee.id)})',
      );

      const include = UserInclude(
        following: UserInclude(),
        followedBy: UserInclude(),
      );
      final a = await prisma.user.findUnique(
        where: UserWhereUniqueInput(id: cyd.id),
        include: include,
      );
      final b = await prisma.user.findUnique(
        where: UserWhereUniqueInput(id: dee.id),
        include: include,
      );
      // x = Cyd (column A), y = Dee (column B): Dee follows Cyd.
      expect([for (final u in a!.followedBy!) u.id], [dee.id]);
      expect(a.following, isEmpty);
      expect([for (final u in b!.following!) u.id], [cyd.id]);
      expect(b.followedBy, isEmpty);

      // The relation filters use the same sides.
      final followers = await prisma.user.findMany(
        where: UserWhereInput(
          following: UserListRelationFilter(
            some: UserWhereInput(id: StringFilter(equals: cyd.id)),
          ),
        ),
      );
      expect([for (final u in followers) u.id], [dee.id]);

      // The same row, read back through the metadata's columns.
      final following = schemaMeta.model('User')!.relation('following')!;
      expect(following.localJoinColumn, 'B');
      expect(following.targetJoinColumn, 'A');
    });

    test('nested include through a capitalised relation field', () async {
      final user = await prisma.user.findUnique(
        where: UserWhereUniqueInput(id: ada.id),
        include: const UserInclude(
          payment: PaymentInclude(
            appointment: AppointmentInclude(
              classRef: ClassModelInclude(classPlan: ClassPlanInclude()),
            ),
          ),
        ),
      );
      final withAppointment = [
        for (final p in user!.payment!)
          if (p.appointment != null) p,
      ];
      expect(withAppointment.single.id, payment.id);
      final loadedClass = withAppointment.single.appointment!.classRef!;
      expect(loadedClass.id, firstClass.id);
      expect(loadedClass.classPlan!.title, 'Plan');
    });

    test('relation filters', () async {
      Future<List<String>> users(UserWhereInput where) async => [
            for (final u in await prisma.user.findMany(
              where: where,
              orderBy: const UserOrderByInput(name: SortOrder.asc),
            ))
              u.name,
          ];

      expect(
        await users(const UserWhereInput(
          sessions: SessionListRelationFilter(
            some: SessionWhereInput(token: StringFilter(equals: 's1')),
          ),
        )),
        ['Ada'],
      );
      expect(
        await users(const UserWhereInput(
          sessions: SessionListRelationFilter(none: SessionWhereInput()),
        )),
        ['Bob'],
      );
      expect(
        await users(const UserWhereInput(
          following: UserListRelationFilter(
            some: UserWhereInput(name: StringFilter(equals: 'Bob')),
          ),
        )),
        ['Ada'],
      );
      expect(
        await users(const UserWhereInput(
          profile: ConsultantProfileRelationFilter(isNull: true),
        )),
        ['Bob'],
      );
      expect(
        await users(const UserWhereInput(
          profile: ConsultantProfileRelationFilter(
            is_: ConsultantProfileWhereInput(
              tags: TagListRelationFilter(
                some: TagWhereInput(name: StringFilter(equals: 'one')),
              ),
            ),
          ),
        )),
        ['Ada'],
      );

      final children = await prisma.payment.findMany(
        where: const PaymentWhereInput(
          parentPayment: PaymentRelationFilter(is_: PaymentWhereInput()),
        ),
      );
      expect([for (final p in children) p.id], [sideCharge.id]);

      final organizations = await prisma.organization.findMany(
        where: const OrganizationWhereInput(
          taxInfo: OrganizationTaxInfoRelationFilter(isNull: false),
        ),
      );
      expect([for (final o in organizations) o.name], ['Acme']);
    });
  });

  group('transactions', () {
    test('a transaction commits all its writes', () async {
      final names = await prisma.$transaction((tx) async {
        final a = await tx.user.create(
          data: const CreateUserInput(name: 'Ada', email: 'ada@example.com'),
        );
        final b = await tx.user.create(
          data: const CreateUserInput(name: 'Bob', email: 'bob@example.com'),
        );
        // Not visible outside until commit.
        expect(await prisma.user.count(), 0);
        return [a.name, b.name];
      });
      expect(names, ['Ada', 'Bob']);
      expect(await prisma.user.count(), 2);
    });

    test('an error rolls everything back', () async {
      await expectLater(
        prisma.$transaction<void>((tx) async {
          await tx.user.create(
            data: const CreateUserInput(name: 'Ada', email: 'ada@example.com'),
          );
          await tx.user.create(
            data: const CreateUserInput(name: 'Ada', email: 'ada@example.com'),
          );
        }),
        throwsA(isA<UniqueConstraintException>()),
      );
      expect(await prisma.user.count(), 0);

      await expectLater(
        prisma.$transaction<void>(
          (tx) async {
            await tx.user.create(
              data:
                  const CreateUserInput(name: 'Bob', email: 'bob@example.com'),
            );
            await tx.user.delete(where: const UserWhereUniqueInput());
          },
          isolationLevel: IsolationLevel.serializable,
        ),
        throwsA(isA<InvalidWhereUniqueException>()),
      );
      expect(await prisma.user.count(), 0);
    });
  });
}
