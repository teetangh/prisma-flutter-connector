/// 1.0.1: a primary key with no `@default` is part of the create input.
///
/// Before this release every `@id` field was dropped from `Create*Input`, so
/// a model whose key has to come from the caller (a natural key, or a foreign
/// key used as the primary key) could not be created through the typed API.
library;

import 'package:prisma_flutter_connector/src/generator/cb_model_generator.dart';
import 'package:prisma_flutter_connector/src/generator/prisma_parser.dart';
import 'package:test/test.dart';

String _flatten(String code) => code.replaceAll(RegExp(r'\s+'), ' ');

/// Source of the generated class [name], from its declaration up to the next
/// top-level `@freezed` class (or the end of the file).
String _classSource(String code, String name) {
  final start = code.indexOf('class $name with');
  if (start < 0) fail('class $name was not generated');
  final next = code.indexOf('@freezed', start);
  return code.substring(start, next < 0 ? code.length : next);
}

String _model(String schema, String model) {
  final parsed = PrismaParser().parse(schema);
  final generator = CbModelGenerator(parsed);
  return _flatten(generator
      .generateModel(parsed.models.firstWhere((m) => m.name == model)));
}

void main() {
  group('@id without @default', () {
    const schema = '''
model EmailSuppression {
  email     String   @id
  reason    String?
  createdAt DateTime @default(now())
}

model SupportCaseCounter {
  year Int @id
  next Int @default(1)
}

model LedgerCounter {
  fiscalYear BigInt @id
  next       Int    @default(1)
}
''';

    test('a String key is a required create field and is serialised', () {
      final code = _model(schema, 'EmailSuppression');
      final create = _classSource(code, 'CreateEmailSuppressionInput');

      expect(create, contains('required String email'));
      expect(create, contains("'email': email"));
      // Unrelated rules are unchanged.
      expect(create, contains('String? reason'));
      expect(create, isNot(contains('createdAt')));
    });

    test('an Int key is a required create field and is serialised', () {
      final code = _model(schema, 'SupportCaseCounter');
      final create = _classSource(code, 'CreateSupportCaseCounterInput');

      expect(create, contains('required int year'));
      expect(create, contains("'year': year"));
    });

    test('a BigInt key is serialised the same way as other BigInt fields', () {
      final code = _model(schema, 'LedgerCounter');
      final create = _classSource(code, 'CreateLedgerCounterInput');

      expect(create, contains('required BigInt fiscalYear'));
      expect(create, contains("'fiscalYear': fiscalYear.toString()"));
    });

    test('the key stays out of the update input', () {
      final code = _model(schema, 'EmailSuppression');
      final update = _classSource(code, 'UpdateEmailSuppressionInput');

      expect(update, isNot(contains('email')));
      expect(update, contains('String? reason'));
    });
  });

  group('foreign key used as the primary key', () {
    const schema = '''
model Organization {
  id      String               @id @default(cuid())
  taxInfo OrganizationTaxInfo?
}

model OrganizationTaxInfo {
  organizationId String       @id
  organization   Organization @relation(fields: [organizationId], references: [id])
  gstin          String?
}
''';

    test('the key is required on create, next to the nested relation write',
        () {
      final code = _model(schema, 'OrganizationTaxInfo');
      final create = _classSource(code, 'CreateOrganizationTaxInfoInput');

      expect(create, contains('required String organizationId'));
      expect(create, contains("'organizationId': organizationId"));
      expect(create,
          contains('OrganizationTaxInfoOrganizationWriteInput? organization'));
    });

    test('the key stays out of the update input', () {
      final code = _model(schema, 'OrganizationTaxInfo');
      final update = _classSource(code, 'UpdateOrganizationTaxInfoInput');

      expect(update, isNot(contains('organizationId')));
      expect(update, contains('String? gstin'));
    });
  });

  group('@id with a default is still supplied for the caller', () {
    const schema = '''
model User {
  id    String @id @default(uuid())
  name  String
}

model Tag {
  id   String @id @default(cuid())
  name String
}

model Event {
  id   Int    @id @default(autoincrement())
  name String
}

model Token {
  id   String @id @default(dbgenerated("(gen_random_uuid())::text"))
  name String
}
''';

    for (final model in ['User', 'Tag', 'Event', 'Token']) {
      test('$model.id is not part of the create or update input', () {
        final code = _model(schema, model);
        final create = _classSource(code, 'Create${model}Input');
        final update = _classSource(code, 'Update${model}Input');

        expect(create, isNot(contains(RegExp(r'\bid\b'))));
        expect(create, contains('required String name'));
        expect(update, isNot(contains(RegExp(r'\bid\b'))));
      });
    }
  });

  group('composite keys are unchanged', () {
    test('@@id fields remain required create fields', () {
      final code = _model('''
model OrgInvoiceCounter {
  organizationId String
  fiscalYear     Int
  next           Int    @default(1)

  @@id([organizationId, fiscalYear])
}
''', 'OrgInvoiceCounter');
      final create = _classSource(code, 'CreateOrgInvoiceCounterInput');

      expect(create, contains('required String organizationId'));
      expect(create, contains('required int fiscalYear'));
    });
  });
}
