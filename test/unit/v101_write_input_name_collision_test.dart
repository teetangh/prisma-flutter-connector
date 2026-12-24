/// 1.0.1: two relations must never generate the same nested-write class.
///
/// `<Model><Field>WriteInput` joins two names, so `Greenhouse.batchLabels`
/// and `GreenhouseBatch.labels` both spelled
/// `GreenhouseBatchLabelsWriteInput`. The generated barrel exports every
/// model file, and two classes with one name stop it compiling.
library;

import 'package:prisma_flutter_connector/src/generator/cb_model_generator.dart';
import 'package:prisma_flutter_connector/src/generator/prisma_parser.dart';
import 'package:test/test.dart';

const _schema = '''
datasource db {
  provider = "postgresql"
}

model Greenhouse {
  id              String                       @id
  batches        GreenhouseBatch[]
  batchLabels GreenhouseBatchLabel[]
  members         Member[]
}

model GreenhouseBatch {
  id             String                       @id
  greenhouseId String
  greenhouse   Greenhouse                 @relation(fields: [greenhouseId], references: [id])
  labels       GreenhouseBatchLabel[]
}

model GreenhouseBatchLabel {
  id             String              @id
  greenhouseId String
  batchId      String
  greenhouse   Greenhouse        @relation(fields: [greenhouseId], references: [id])
  batch        GreenhouseBatch @relation(fields: [batchId], references: [id])
}

model Member {
  id             String       @id
  greenhouseId String
  greenhouse   Greenhouse @relation(fields: [greenhouseId], references: [id])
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
      classesIn(sources['Greenhouse']!),
      contains('Greenhouse_BatchLabelsWriteInput'),
    );
    expect(
      classesIn(sources['GreenhouseBatch']!),
      contains('GreenhouseBatch_LabelsWriteInput'),
    );
    for (final source in sources.values) {
      expect(
        classesIn(source),
        isNot(contains('GreenhouseBatchLabelsWriteInput')),
      );
    }
  });

  test('the create and update inputs refer to the disambiguated class', () {
    final greenhouse = sources['Greenhouse']!;

    expect(
      greenhouse,
      contains('Greenhouse_BatchLabelsWriteInput? batchLabels'),
    );
  });

  test('a name that is not ambiguous is unchanged', () {
    final greenhouse = sources['Greenhouse']!;

    expect(classesIn(greenhouse), contains('GreenhouseMembersWriteInput'));
    expect(classesIn(greenhouse), contains('GreenhouseBatchesWriteInput'));
    expect(
      classesIn(sources['Member']!),
      contains('MemberGreenhouseWriteInput'),
    );
  });

  test('only a file with a disambiguated name ignores camel_case_types', () {
    expect(sources['Greenhouse'], contains('camel_case_types'));
    expect(sources['GreenhouseBatch'], contains('camel_case_types'));
    expect(sources['Member'], isNot(contains('camel_case_types')));
  });
}
