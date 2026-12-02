/// What the synthetic fixture resolves to.
///
/// The fixture (test/fixtures/synthetic/) reproduces, with made-up models,
/// the construct classes found in a large production schema that the 1.x
/// generator handled wrongly or not at all. Each group below pins one of
/// them. `dmmf_parity_test.dart` separately checks the whole fixture against
/// Prisma's own output.
library;

import 'package:pfc_schema/pfc_schema.dart';
import 'package:test/test.dart';

import 'support/fixtures.dart';

void main() {
  late ResolvedSchema schema;

  T field<T extends Field>(String model, String name) =>
      schema.model(model)!.field(name)! as T;

  setUpAll(() {
    final result = loadSyntheticFixture();
    expect(result.diagnostics.map((d) => d.toPrettyString()).toList(), isEmpty);
    schema = result.schema;
  });

  test('is read from several files as one schema', () {
    final files = {for (final model in schema.models) model.span.file.path};
    expect(files.length, greaterThan(2));
    expect(schema.models, hasLength(18));
    expect(schema.enums, hasLength(3));
    expect(schema.datasource!.provider, 'postgresql');
  });

  test('generator preview features', () {
    expect(schema.generators.single.previewFeatures, ['relationJoins']);
  });

  group('two relations between the same pair of models', () {
    test('each list belongs to its own one-to-many relation', () {
      final owned = schema.relationOf('Contract', 'ownedRateCards')!;
      expect(owned.kind, RelationKind.oneToMany);
      expect(owned.name, 'RateCardOwnerContract');
      expect(owned.a,
          const RelationSide(model: 'RateCard', field: 'ownerContract'));
      expect(owned.foreignKeyFields, ['ownerContractId']);

      final contracts = schema.relationOf('RateCard', 'contracts')!;
      expect(contracts.kind, RelationKind.oneToMany);
      expect(contracts.name, 'ContractRateCard');
      expect(contracts.a,
          const RelationSide(model: 'Contract', field: 'rateCard'));
      expect(contracts.foreignKeyFields, ['rateCardId']);
    });

    test('no join table is invented for them', () {
      final tables = [
        for (final relation in schema.manyToManyRelations)
          relation.joinTable!.name,
      ];
      expect(tables, isNot(contains('_ContractToRateCard')));
    });
  });

  group('self-relations', () {
    test('one-to-many', () {
      final relation = schema.relationOf('Class', 'sharedRecordingsTo')!;
      expect(relation.kind, RelationKind.oneToMany);
      expect(relation.isSelfRelation, isTrue);
      expect(relation.a,
          const RelationSide(model: 'Class', field: 'sharedRecordingsFrom'));
      expect(relation.foreignKeyFields, ['sharedRecordingsFromId']);
      expect(relation.onDelete, ReferentialAction.setNull);

      expect(schema.relationOf('Payment', 'childPayments')!.kind,
          RelationKind.oneToMany);
    });

    test('one-to-one', () {
      final relation = schema.relationOf('Payment', 'refund')!;
      expect(relation.kind, RelationKind.oneToOne);
      expect(
          relation.a, const RelationSide(model: 'Payment', field: 'refundOf'));
      expect(relation.b, const RelationSide(model: 'Payment', field: 'refund'));
      expect(relation.foreignKeyFields, ['refundOfId']);
    });

    test('many-to-many, ordered by field name', () {
      final relation = schema.relationOf('User', 'following')!;
      expect(relation.kind, RelationKind.manyToMany);
      expect(relation.joinTable!.name, '_UserFollows');
      expect(
          relation.a, const RelationSide(model: 'User', field: 'followedBy'));
      expect(relation.b, const RelationSide(model: 'User', field: 'following'));
    });
  });

  group('implicit many-to-many', () {
    test('unnamed relations use _<A>To<B>', () {
      final subDomains = schema.relationOf('ConsultantProfile', 'subDomains')!;
      expect(subDomains.isNameExplicit, isFalse);
      expect(subDomains.joinTable!.name, '_ConsultantProfileToSubDomain');
      expect(subDomains.a.model, 'ConsultantProfile');
      expect(subDomains.b.model, 'SubDomain');

      expect(schema.relationOf('Tag', 'consultantProfiles')!.joinTable!.name,
          '_ConsultantProfileToTag');
    });

    test('a named relation uses _<RelationName>', () {
      final relation = schema.relationOf('ClassPlan', 'topics')!;
      expect(relation.isNameExplicit, isTrue);
      expect(relation.joinTable!.name, '_TopicToClassPlan');
      // Sides still follow the model names: ClassPlan < Topic.
      expect(
          relation.a, const RelationSide(model: 'ClassPlan', field: 'topics'));
      expect(relation.joinColumnFor('Topic', 'classPlans'), 'B');
    });

    test('exactly these join tables exist', () {
      final tables = [
        for (final relation in schema.manyToManyRelations)
          relation.joinTable!.name,
      ]..sort();
      expect(tables, [
        '_ConsultantProfileToSubDomain',
        '_ConsultantProfileToTag',
        '_TopicToClassPlan',
        '_UserFollows',
      ]);
    });
  });

  group('keys', () {
    test('a foreign key used as the primary key', () {
      final key = field<ScalarField>('OrganizationTaxInfo', 'organizationId');
      expect(key.isId, isTrue);
      expect(key.hasDefault, isFalse);
      final relation =
          schema.relationOf('OrganizationTaxInfo', 'organization')!;
      expect(relation.kind, RelationKind.oneToOne);
      expect(relation.foreignKeyFields, ['organizationId']);
      expect(relation.onDelete, ReferentialAction.cascade);
    });

    test('primary keys without a default', () {
      expect(field<ScalarField>('EmailSuppression', 'email').isId, isTrue);
      expect(
          field<ScalarField>('EmailSuppression', 'email').hasDefault, isFalse);
      expect(
          field<ScalarField>('SupportCaseCounter', 'year').hasDefault, isFalse);
    });

    test('a compound primary key', () {
      final model = schema.model('OrgInvoiceCounter')!;
      expect(model.primaryKey!.fieldNames, ['organizationId', 'fiscalYear']);
      expect(model.primaryKey!.isComposite, isTrue);
      expect(model.tableName, 'org_invoice_counters');
    });

    test('a composite foreign key and the unique it references', () {
      final relation = schema.relationOf('PlanMaterial', 'class')!;
      expect(relation.foreignKeyFields, ['classId', 'classPlanId']);
      expect(relation.references, ['id', 'classPlanId']);
      expect(relation.isCompositeKey, isTrue);
      expect(relation.onDelete, ReferentialAction.cascade);
      expect(
        schema.model('Class')!.uniques.map((u) => u.fieldNames),
        contains(equals(['id', 'classPlanId'])),
      );
    });

    test('an index with a descending field', () {
      final index = schema.model('Session')!.indexes.single;
      expect(index.fieldNames, ['userId', 'expiresAt']);
      expect(index.fields.last.sort, IndexSortOrder.desc);
    });
  });

  group('names', () {
    test('a model named Class and a field named class', () {
      expect(schema.model('Class'), isNotNull);
      expect(
          field<RelationField>('PlanMaterial', 'class').relatedModel, 'Class');
      expect(
          field<RelationField>('Appointment', 'class').relatedModel, 'Class');
    });

    test('a PascalCase relation field', () {
      final payment = field<RelationField>('User', 'Payment');
      expect(payment.isList, isTrue);
      expect(payment.oppositeField, 'user');
    });

    test('table and column names', () {
      expect(schema.model('User')!.tableName, 'users');
      expect(schema.model('Class')!.tableName, 'Class');
      expect(field<ScalarField>('Session', 'userId').columnName, 'user_id');
      expect(field<EnumField>('Appointment', 'status').columnName,
          'requestStatus');
    });

    test('the foreign key of a relation can be a mapped column', () {
      final relation = schema.relationOf('Session', 'user')!;
      // Field names here; the column is on the field.
      expect(relation.foreignKeyFields, ['userId']);
    });
  });

  group('enums', () {
    test('@@map on the enum and @map on a value', () {
      final status = schema.enumDefinition('AppointmentStatus')!;
      expect(status.databaseName, 'RequestStatus');
      expect(status.value('IN_PROGRESS')!.databaseValue, 'in-progress');
      expect(status.value('PENDING')!.databaseValue, 'PENDING');
      expect(status.documentation, 'Kept under its old name in the database.');
    });

    test('enum fields, lists and defaults', () {
      expect(field<EnumField>('User', 'role').enumName, 'UserRole');
      final roles = field<EnumField>('User', 'roles');
      expect(roles.isList, isTrue);
      expect((roles.defaultValue! as ListDefault).values.single,
          isA<EnumDefault>().having((d) => d.value, 'value', 'CONSULTEE'));
    });
  });

  group('scalar types', () {
    test('Decimal with precision and scale', () {
      final rate = field<ScalarField>('RateCard', 'fxRate');
      expect(rate.type, ScalarType.decimal);
      expect(rate.nativeType!.name, 'Decimal');
      expect(rate.nativeType!.arguments, ['18', '6']);
      expect(rate.isOptional, isTrue);
    });

    test('timestamps with a time zone, with and without precision', () {
      expect(field<ScalarField>('User', 'createdAt').nativeType!.name,
          'Timestamptz');
      expect(field<ScalarField>('User', 'createdAt').nativeType!.arguments,
          isEmpty);
      expect(
          field<ScalarField>('User', 'updatedAt').nativeType!.arguments, ['3']);
      expect(field<ScalarField>('User', 'updatedAt').isUpdatedAt, isTrue);
      expect(
          field<ScalarField>('User', 'dateOfBirth').nativeType!.name, 'Date');
      // No native type: the provider's default for DateTime.
      expect(field<ScalarField>('EmailSuppression', 'createdAt').nativeType,
          isNull);
    });

    test('other native types', () {
      expect('${field<ScalarField>('User', 'bio').nativeType}', 'VarChar(160)');
      expect(field<ScalarField>('User', 'about').nativeType!.name, 'Text');
      expect(field<ScalarField>('User', 'loginCount').nativeType!.name,
          'SmallInt');
    });

    test('BigInt, Bytes and Json', () {
      final amount = field<ScalarField>('Payment', 'amountPaise');
      expect(amount.type, ScalarType.bigInt);
      final price = field<ScalarField>('ClassPlan', 'priceExclusive');
      expect((price.defaultValue! as NumberDefault).asBigInt, BigInt.zero);
      expect(
          field<ScalarField>('PlanMaterial', 'content').type, ScalarType.bytes);
      final metadata = field<ScalarField>('PlanMaterial', 'metadata');
      expect(metadata.type, ScalarType.json);
      expect((metadata.defaultValue! as StringDefault).value, '{}');
      expect(field<ScalarField>('Appointment', 'notes').isOptional, isTrue);
    });

    test('String lists', () {
      final interests = field<ScalarField>('User', 'interests');
      expect(interests.isList, isTrue);
      expect((interests.defaultValue! as ListDefault).values, isEmpty);
    });
  });

  group('defaults', () {
    FunctionDefault function(String model, String name) =>
        field<StoredField>(model, name).defaultValue! as FunctionDefault;

    test('cuid, uuid, autoincrement and now', () {
      expect(function('User', 'id').function, DefaultFunction.cuid);
      expect(function('Session', 'id').function, DefaultFunction.uuid);
      expect(function('Tag', 'id').function, DefaultFunction.autoincrement);
      expect(function('User', 'createdAt').function, DefaultFunction.now);
    });

    test('dbgenerated keeps its expression', () {
      final id = function('PlanMaterial', 'id');
      expect(id.function, DefaultFunction.dbgenerated);
      expect(id.expression, '(gen_random_uuid())::text');
      expect(id.isDatabaseGenerated, isTrue);
    });
  });

  test('every relation field has an opposite field that points back', () {
    for (final model in schema.models) {
      for (final field in model.relationFields) {
        final opposite = schema
            .model(field.relatedModel)!
            .field(field.oppositeField!)! as RelationField;
        expect(opposite.relatedModel, model.name,
            reason: '${model.name}.${field.name}');
        expect(opposite.oppositeField, field.name,
            reason: '${model.name}.${field.name}');
        expect(opposite.relationName, field.relationName);
        expect(schema.relationOf(model.name, field.name), isNotNull);
      }
    }
  });

  test('every foreign key names stored fields on both ends', () {
    for (final relation in schema.relations) {
      if (relation.isManyToMany) {
        expect(relation.foreignKeyFields, isEmpty);
        continue;
      }
      expect(relation.foreignKeyFields, isNotEmpty, reason: relation.name);
      expect(relation.foreignKeyFields.length, relation.references.length);
      for (final name in relation.foreignKeyFields) {
        expect(schema.model(relation.a.model)!.field(name), isA<StoredField>());
      }
      for (final name in relation.references) {
        expect(schema.model(relation.b.model)!.field(name), isA<StoredField>());
      }
    }
  });
}
