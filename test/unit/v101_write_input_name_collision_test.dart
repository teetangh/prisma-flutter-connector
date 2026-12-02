/// 1.0.1: two relations must never generate the same nested-write class.
///
/// `<Model><Field>WriteInput` joins two names, so `Organization.invoiceReceipts`
/// and `OrganizationInvoice.receipts` both spelled
/// `OrganizationInvoiceReceiptsWriteInput`. The generated barrel exports every
/// model file, and two classes with one name stop it compiling.
library;

import 'package:prisma_flutter_connector/src/generator/cb_model_generator.dart';
import 'package:prisma_flutter_connector/src/generator/prisma_parser.dart';
import 'package:test/test.dart';

const _schema = '''
datasource db {
  provider = "postgresql"
}

model Organization {
  id              String                       @id
  invoices        OrganizationInvoice[]
  invoiceReceipts OrganizationInvoiceReceipt[]
  members         Member[]
}

model OrganizationInvoice {
  id             String                       @id
  organizationId String
  organization   Organization                 @relation(fields: [organizationId], references: [id])
  receipts       OrganizationInvoiceReceipt[]
}

model OrganizationInvoiceReceipt {
  id             String              @id
  organizationId String
  invoiceId      String
  organization   Organization        @relation(fields: [organizationId], references: [id])
  invoice        OrganizationInvoice @relation(fields: [invoiceId], references: [id])
}

model Member {
  id             String       @id
  organizationId String
  organization   Organization @relation(fields: [organizationId], references: [id])
}
''';

final _classDeclaration = RegExp(r'\bclass\s+(\w+)');

void main() {
  final parsed = PrismaParser().parse(_schema);
  final generator = CbModelGenerator(parsed);
  final sources = {
    for (final model in parsed.models)
      model.name: generator.generateModel(model),
  };

  Iterable<String> classesIn(String source) =>
      _classDeclaration.allMatches(source).map((m) => m.group(1)!);

  test('no class name is declared by two model files', () {
    final owners = <String, List<String>>{};
    sources.forEach((model, source) {
      for (final name in classesIn(source).toSet()) {
        owners.putIfAbsent(name, () => []).add(model);
      }
    });
    final shared = {
      for (final entry in owners.entries)
        if (entry.value.length > 1) entry.key: entry.value,
    };

    expect(shared, isEmpty);
  });

  test('relations that would share a name are told apart by the model', () {
    expect(
      classesIn(sources['Organization']!),
      contains('Organization_InvoiceReceiptsWriteInput'),
    );
    expect(
      classesIn(sources['OrganizationInvoice']!),
      contains('OrganizationInvoice_ReceiptsWriteInput'),
    );
    for (final source in sources.values) {
      expect(
        classesIn(source),
        isNot(contains('OrganizationInvoiceReceiptsWriteInput')),
      );
    }
  });

  test('the create and update inputs refer to the disambiguated class', () {
    final organization = sources['Organization']!;

    expect(
      organization,
      contains('Organization_InvoiceReceiptsWriteInput? invoiceReceipts'),
    );
  });

  test('a name that is not ambiguous is unchanged', () {
    final organization = sources['Organization']!;

    expect(classesIn(organization), contains('OrganizationMembersWriteInput'));
    expect(classesIn(organization), contains('OrganizationInvoicesWriteInput'));
    expect(
      classesIn(sources['Member']!),
      contains('MemberOrganizationWriteInput'),
    );
  });

  test('only a file with a disambiguated name ignores camel_case_types', () {
    expect(sources['Organization'], contains('camel_case_types'));
    expect(sources['OrganizationInvoice'], contains('camel_case_types'));
    expect(sources['Member'], isNot(contains('camel_case_types')));
  });
}
