import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:pfc_generator/pfc_generator.dart';
import 'package:pfc_runtime/pfc_runtime.dart';
import 'package:pfc_schema/io.dart';
import 'package:pfc_schema/pfc_schema.dart' as schema;
import 'package:test/test.dart';

/// The synthetic fixture of packages/schema, whether tests start in the
/// package or at the workspace root.
String syntheticFixturePath() {
  for (final base in [
    '../schema/test/fixtures/synthetic',
    'packages/schema/test/fixtures/synthetic',
  ]) {
    final candidate = p.normalize(p.join(Directory.current.path, base));
    if (Directory(candidate).existsSync()) return candidate;
  }
  throw StateError(
    'Cannot find the synthetic fixture from ${Directory.current.path}.',
  );
}

SchemaMeta metaOf(String text) {
  final result = schema.loadSchemaString(text);
  if (result.hasErrors) {
    throw StateError('Schema has errors: ${result.errors.join('\n')}');
  }
  return buildSchemaMeta(result.schema);
}

void main() {
  final meta = buildSchemaMeta(
    loadSchemaFromPath(syntheticFixturePath()).schema,
  );
  ModelMeta model(String name) => meta.model(name)!;

  group('models', () {
    test('every fixture model is present with its table name', () {
      expect(meta.models, hasLength(18));
      expect(model('User').table, 'users');
      expect(model('Session').table, 'sessions');
      expect(model('Organization').table, 'organizations');
      expect(model('OrgInvoiceCounter').table, 'org_invoice_counters');
      expect(model('Payment').table, 'Payment');
      expect(model('User').schema, isNull);
    });

    test('columns are the stored fields, in order, under mapped names', () {
      expect(
        [for (final c in model('Session').columns) '${c.name}:${c.column}'],
        [
          'id:id',
          'token:token',
          'userId:user_id',
          'expiresAt:expiresAt',
          'ipAddress:ipAddress',
        ],
      );
      // Relation fields are not columns.
      expect(model('User').column('sessions'), isNull);
      expect(model('User').columns, hasLength(13));
      expect(model('Appointment').column('status')!.column, 'requestStatus');
    });

    test('primary keys and unique keys', () {
      expect(model('User').primaryKey, ['id']);
      expect(model('User').uniques, [
        ['email'],
      ]);
      expect(
        model('OrgInvoiceCounter').primaryKey,
        ['organizationId', 'fiscalYear'],
      );
      expect(model('Class').uniqueKeys, [
        ['id'],
        ['id', 'classPlanId'],
      ]);
      expect(model('OrganizationTaxInfo').primaryKey, ['organizationId']);
    });
  });

  group('columns', () {
    ColumnMeta column(String modelName, String field) =>
        model(modelName).column(field)!;

    test('scalar kinds, native types, lists, nullability', () {
      expect(column('User', 'name').kind, ScalarKind.string);
      expect(column('User', 'emailVerified').kind, ScalarKind.boolean);
      expect(column('User', 'loginCount').kind, ScalarKind.int);
      expect(column('User', 'loginCount').nativeType, 'SmallInt');
      expect(column('User', 'dateOfBirth').nativeType, 'Date');
      expect(column('User', 'dateOfBirth').isNullable, isTrue);
      expect(column('User', 'createdAt').nativeType, 'Timestamptz');
      expect(column('EmailSuppression', 'createdAt').nativeType, isNull);
      expect(column('Payment', 'amountPaise').kind, ScalarKind.bigInt);
      expect(
        column('Payment', 'exchangeRateAtCheckout').kind,
        ScalarKind.decimal,
      );
      expect(column('PlanMaterial', 'content').kind, ScalarKind.bytes);
      expect(column('PlanMaterial', 'metadata').kind, ScalarKind.json);
      expect(column('User', 'interests').isList, isTrue);
      expect(column('User', 'interests').isNullable, isFalse);
    });

    test('enum columns name their enum', () {
      final role = column('User', 'role');
      expect(role.kind, ScalarKind.enumeration);
      expect(role.enumName, 'UserRole');
      expect(role.isList, isFalse);
      final roles = column('User', 'roles');
      expect(roles.enumName, 'UserRole');
      expect(roles.isList, isTrue);
      expect(column('Class', 'status').enumName, 'AppointmentStatus');
    });

    test('defaults: client-generated, database, and none', () {
      expect(column('User', 'id').generated, GeneratedValue.cuid);
      expect(column('User', 'id').hasDatabaseDefault, isFalse);
      expect(column('Session', 'id').generated, GeneratedValue.uuidV4);

      // autoincrement(), now(), dbgenerated() and literals are the
      // database's.
      for (final (modelName, field) in [
        ('Tag', 'id'),
        ('User', 'createdAt'),
        ('PlanMaterial', 'id'),
        ('User', 'emailVerified'),
        ('User', 'role'),
        ('User', 'roles'),
        ('User', 'interests'),
        ('PlanMaterial', 'metadata'),
        ('Payment', 'currency'),
      ]) {
        final meta = column(modelName, field);
        expect(meta.hasDatabaseDefault, isTrue, reason: '$modelName.$field');
        expect(meta.generated, isNull, reason: '$modelName.$field');
        expect(meta.isOptionalOnCreate, isTrue, reason: '$modelName.$field');
      }

      final name = column('User', 'name');
      expect(name.hasDatabaseDefault, isFalse);
      expect(name.isOptionalOnCreate, isFalse);
      expect(column('User', 'bio').isOptionalOnCreate, isTrue);

      final updatedAt = column('User', 'updatedAt');
      expect(updatedAt.isUpdatedAt, isTrue);
      expect(updatedAt.isOptionalOnCreate, isTrue);

      // An id without a default must be supplied.
      expect(column('EmailSuppression', 'email').isOptionalOnCreate, isFalse);
      expect(column('SupportCaseCounter', 'year').isOptionalOnCreate, isFalse);
    });

    test('other id functions are marked unsupported, not silently replaced',
        () {
      final meta = metaOf('''
model A {
  id   String @id @default(uuid(7))
  c2   String @default(cuid(2))
  nano String @default(nanoid())
  ul   String @default(ulid())
  v4   String @default(uuid(4))
  v1   String @default(cuid(1))
}
''');
      final a = meta.model('A')!;
      expect(a.column('id')!.generated, GeneratedValue.unsupported);
      expect(a.column('c2')!.generated, GeneratedValue.unsupported);
      expect(a.column('nano')!.generated, GeneratedValue.unsupported);
      expect(a.column('ul')!.generated, GeneratedValue.unsupported);
      expect(a.column('v4')!.generated, GeneratedValue.uuidV4);
      expect(a.column('v1')!.generated, GeneratedValue.cuid);
    });
  });

  group('enums', () {
    test('names and database labels', () {
      expect(meta.enums, hasLength(3));
      final status = meta.enumMeta('AppointmentStatus')!;
      expect(status.dbName, 'RequestStatus');
      expect(
        {for (final v in status.values) v.name: v.dbName},
        {
          'PENDING': 'PENDING',
          'APPROVED': 'APPROVED',
          'IN_PROGRESS': 'in-progress',
          'CANCELLED': 'CANCELLED',
        },
      );
      expect(meta.enumMeta('UserRole')!.dbName, 'UserRole');
    });
  });

  group('relations', () {
    RelationMeta relation(String modelName, String field) =>
        model(modelName).relation(field)!;

    test('the side holding the foreign key', () {
      final user = relation('Session', 'user');
      expect(user.link, RelationLink.foreignKey);
      expect(user.target, 'User');
      expect(user.isList, isFalse);
      expect(user.localFields, ['userId']);
      expect(user.targetFields, ['id']);
      expect(user.joinTable, isNull);
    });

    test('the side without it', () {
      final sessions = relation('User', 'sessions');
      expect(sessions.link, RelationLink.inverse);
      expect(sessions.isList, isTrue);
      expect(sessions.localFields, ['id']);
      expect(sessions.targetFields, ['userId']);

      final taxInfo = relation('Organization', 'taxInfo');
      expect(taxInfo.link, RelationLink.inverse);
      expect(taxInfo.isList, isFalse);
      expect(taxInfo.targetFields, ['organizationId']);
    });

    test('two relations between the same models stay apart', () {
      expect(relation('Contract', 'rateCard').localFields, ['rateCardId']);
      expect(relation('Contract', 'rateCard').link, RelationLink.foreignKey);
      expect(
        relation('Contract', 'ownedRateCards').targetFields,
        ['ownerContractId'],
      );
      expect(relation('Contract', 'ownedRateCards').link, RelationLink.inverse);
      expect(relation('RateCard', 'contracts').targetFields, ['rateCardId']);
      expect(
        relation('RateCard', 'ownerContract').localFields,
        ['ownerContractId'],
      );
    });

    test('self-relations', () {
      expect(
        relation('Payment', 'parentPayment').localFields,
        ['parentPaymentId'],
      );
      expect(
        relation('Payment', 'childPayments').targetFields,
        ['parentPaymentId'],
      );
      expect(relation('Payment', 'refundOf').link, RelationLink.foreignKey);
      expect(relation('Payment', 'refund').link, RelationLink.inverse);
      expect(relation('Payment', 'refund').isList, isFalse);
      expect(relation('Payment', 'refund').targetFields, ['refundOfId']);
    });

    test('composite foreign key keeps field order', () {
      final owner = relation('PlanMaterial', 'class');
      expect(owner.localFields, ['classId', 'classPlanId']);
      expect(owner.targetFields, ['id', 'classPlanId']);
      final back = relation('Class', 'materials');
      expect(back.localFields, ['id', 'classPlanId']);
      expect(back.targetFields, ['classId', 'classPlanId']);
    });

    test('implicit many-to-many: join table and A/B columns', () {
      String describe(String modelName, String field) {
        final r = relation(modelName, field);
        expect(r.link, RelationLink.manyToMany);
        expect(r.isList, isTrue);
        return '${r.joinTable}:${r.localJoinColumn}>${r.targetJoinColumn}';
      }

      expect(
        describe('ConsultantProfile', 'subDomains'),
        '_ConsultantProfileToSubDomain:A>B',
      );
      expect(
        describe('SubDomain', 'consultantProfiles'),
        '_ConsultantProfileToSubDomain:B>A',
      );
      expect(
        describe('ConsultantProfile', 'tags'),
        '_ConsultantProfileToTag:A>B',
      );
      expect(
          describe('Tag', 'consultantProfiles'), '_ConsultantProfileToTag:B>A');
      // The relation name is kept; A is still the model that sorts first.
      expect(describe('ClassPlan', 'topics'), '_TopicToClassPlan:A>B');
      expect(describe('Topic', 'classPlans'), '_TopicToClassPlan:B>A');
      // Self-relation: A belongs to the field that sorts first.
      expect(describe('User', 'followedBy'), '_UserFollows:A>B');
      expect(describe('User', 'following'), '_UserFollows:B>A');
    });
  });

  group('left out', () {
    final meta = metaOf('''
model Kept {
  id      Int     @id
  hidden  String? @ignore
  shape   Unsupported("circle")?
  gone    Gone[]
  others  Other[]
}

model Gone {
  id     Int  @id
  keptId Int
  kept   Kept @relation(fields: [keptId], references: [id])

  @@ignore
}

model Other {
  id     Int  @id
  keptId Int
  kept   Kept @relation(fields: [keptId], references: [id])
}
''');

    test('ignored models, ignored fields and Unsupported fields', () {
      expect([for (final m in meta.models) m.name], ['Kept', 'Other']);
      final kept = meta.model('Kept')!;
      expect([for (final c in kept.columns) c.name], ['id']);
      // The relation to the ignored model goes too; the other stays.
      expect([for (final r in kept.relations) r.name], ['others']);
    });
  });
}
