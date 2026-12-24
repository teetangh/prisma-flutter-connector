/// 1.0.1: relations are resolved by relation name.
///
/// Before this release the registry generator decided "many-to-many" from
/// "the target has some list pointing back at me", and named every implicit
/// join table `_<A>To<B>` from the Dart model names. Both are wrong as soon as
/// two models are linked by more than one relation, a model relates to itself,
/// or a relation carries a name.
///
/// Prisma's rules, as implemented in `prisma/prisma-engines`
/// (`psl/parser-database/src/relations.rs` and
/// `walkers/relation/implicit_many_to_many.rs`):
/// - the join table is `_<relation name>`; an unnamed relation is called
///   `<A>To<B>` with the two model names in lexicographic order;
/// - column `A` references the model whose name sorts first, and in a
///   self-relation the field whose name sorts first.
library;

import 'package:prisma_flutter_connector/src/generator/cb_schema_registry_generator.dart';
import 'package:prisma_flutter_connector/src/generator/prisma_parser.dart';
import 'package:test/test.dart';

/// Collapse whitespace and drop the formatter's argument-list layout
/// (`( a, b, )` -> `(a, b)`) so assertions do not depend on line wrapping.
String _flatten(String code) => code
    .replaceAll(RegExp(r'\s+'), ' ')
    .replaceAll('( ', '(')
    .replaceAll(', )', ')');

String _registry(String schema) => _flatten(
    CbSchemaRegistryGenerator(PrismaParser().parse(schema)).generate());

/// The generated `RelationInfo.*(...)` call registered for [field], matched
/// by its `name:` argument (field names are unique within each test schema).
String _relation(String registry, String field) {
  final match = RegExp("RelationInfo\\.\\w+\\(name: '$field',[^)]*\\)")
      .firstMatch(registry);
  if (match == null) fail('no relation registered for "$field"');
  return match.group(0)!;
}

void main() {
  group('two relations between the same pair of models', () {
    // A one-to-many (SeedCatalogOwnerGrower) next to an unrelated relation in
    // the opposite direction (GrowerSeedCatalog). SeedCatalog has a `Grower[]`
    // list, which used to turn `ownedSeedCatalogs` into a many-to-many over a
    // `_GrowerToSeedCatalog` table that does not exist.
    const schema = '''
model Grower {
  id             String     @id
  seedCatalogId     String?
  seedCatalog       SeedCatalog?  @relation("GrowerSeedCatalog", fields: [seedCatalogId], references: [id])
  ownedSeedCatalogs SeedCatalog[] @relation("SeedCatalogOwnerGrower")
}

model SeedCatalog {
  id              String     @id
  ownerGrowerId String?
  ownerGrower   Grower?  @relation("SeedCatalogOwnerGrower", fields: [ownerGrowerId], references: [id])
  growers       Grower[] @relation("GrowerSeedCatalog")
}
''';

    late String registry;
    setUpAll(() => registry = _registry(schema));

    test('no many-to-many relation and no join table is invented', () {
      expect(registry, isNot(contains('RelationInfo.manyToMany')));
      expect(registry, isNot(contains('joinTable')));
    });

    test('each list is a one-to-many on the key of its own relation', () {
      expect(
        _relation(registry, 'ownedSeedCatalogs'),
        "RelationInfo.oneToMany(name: 'ownedSeedCatalogs', "
        "targetModel: 'SeedCatalog', foreignKey: 'ownerGrowerId')",
      );
      expect(
        _relation(registry, 'growers'),
        "RelationInfo.oneToMany(name: 'growers', "
        "targetModel: 'Grower', foreignKey: 'seedCatalogId')",
      );
    });

    test('each owning side is a many-to-one, not a one-to-one', () {
      expect(_relation(registry, 'seedCatalog'),
          startsWith('RelationInfo.manyToOne('));
      expect(_relation(registry, 'seedCatalog'),
          contains("foreignKey: 'seedCatalogId'"));
      expect(_relation(registry, 'ownerGrower'),
          startsWith('RelationInfo.manyToOne('));
      expect(_relation(registry, 'ownerGrower'),
          contains("foreignKey: 'ownerGrowerId'"));
    });
  });

  group('self-relations', () {
    test('a one-to-many self-relation is not a many-to-many', () {
      final registry = _registry('''
model NurseryPlant {
  id            String        @id
  motherPlantId String?
  motherPlant   NurseryPlant?  @relation("MotherCuttings", fields: [motherPlantId], references: [id])
  cuttings     NurseryPlant[] @relation("MotherCuttings")
}
''');

      expect(registry, isNot(contains('RelationInfo.manyToMany')));
      expect(
        _relation(registry, 'cuttings'),
        "RelationInfo.oneToMany(name: 'cuttings', "
        "targetModel: 'NurseryPlant', foreignKey: 'motherPlantId')",
      );
      expect(
        _relation(registry, 'motherPlant'),
        "RelationInfo.manyToOne(name: 'motherPlant', "
        "targetModel: 'NurseryPlant', foreignKey: 'motherPlantId')",
      );
    });

    test('a one-to-one self-relation pairs with its own opposite field', () {
      final registry = _registry('''
model Node {
  id     String  @id
  nextId String? @unique
  next   Node?   @relation("Chain", fields: [nextId], references: [id])
  prev   Node?   @relation("Chain")
}
''');

      expect(
        _relation(registry, 'next'),
        "RelationInfo.oneToOne(name: 'next', targetModel: 'Node', "
        "foreignKey: 'nextId', isOwner: true)",
      );
      expect(
        _relation(registry, 'prev'),
        "RelationInfo.oneToOne(name: 'prev', targetModel: 'Node', "
        "foreignKey: 'nextId', isOwner: false)",
      );
    });

    test('a many-to-many self-relation orders A/B by field name', () {
      final registry = _registry('''
model User {
  id         String @id
  following  User[] @relation("UserFollows")
  followedBy User[] @relation("UserFollows")
}
''');

      // "followedBy" < "following", so followedBy is side A: this row's id is
      // in column A and the related rows are in column B.
      expect(
        _relation(registry, 'followedBy'),
        "RelationInfo.manyToMany(name: 'followedBy', targetModel: 'User', "
        "joinTable: '_UserFollows', joinColumn: 'A', "
        "inverseJoinColumn: 'B')",
      );
      expect(
        _relation(registry, 'following'),
        "RelationInfo.manyToMany(name: 'following', targetModel: 'User', "
        "joinTable: '_UserFollows', joinColumn: 'B', "
        "inverseJoinColumn: 'A')",
      );
    });
  });

  group('implicit many-to-many join tables', () {
    test('an unnamed relation uses _<A>To<B> with sorted model names', () {
      final registry = _registry('''
model Post {
  id         String     @id
  categories Category[]
}

model Category {
  id    String @id
  posts Post[]
}
''');

      expect(
        _relation(registry, 'categories'),
        "RelationInfo.manyToMany(name: 'categories', "
        "targetModel: 'Category', joinTable: '_CategoryToPost', "
        "joinColumn: 'B', inverseJoinColumn: 'A')",
      );
      expect(
        _relation(registry, 'posts'),
        "RelationInfo.manyToMany(name: 'posts', targetModel: 'Post', "
        "joinTable: '_CategoryToPost', joinColumn: 'A', "
        "inverseJoinColumn: 'B')",
      );
    });

    test('a named relation uses _<RelationName>', () {
      final registry = _registry('''
model PlantBed {
  id     String  @id
  species Species[] @relation("SpeciesToPlantBed")
}

model Species {
  id         String      @id
  plantBeds PlantBed[] @relation("SpeciesToPlantBed")
}
''');

      // Not `_PlantBedToSpecies`: the name wins. A/B still follow the model
      // names (PlantBed < Species).
      expect(registry, isNot(contains('_PlantBedToSpecies')));
      expect(
        _relation(registry, 'species'),
        "RelationInfo.manyToMany(name: 'species', targetModel: 'Species', "
        "joinTable: '_SpeciesToPlantBed', joinColumn: 'A', "
        "inverseJoinColumn: 'B')",
      );
      expect(
        _relation(registry, 'plantBeds'),
        "RelationInfo.manyToMany(name: 'plantBeds', "
        "targetModel: 'PlantBed', joinTable: '_SpeciesToPlantBed', "
        "joinColumn: 'B', inverseJoinColumn: 'A')",
      );
    });

    test('two many-to-many relations between the same models stay apart', () {
      final registry = _registry('''
model Author {
  id       String @id
  written  Book[] @relation("Written")
  reviewed Book[] @relation("Reviewed")
}

model Book {
  id        String   @id
  writers   Author[] @relation("Written")
  reviewers Author[] @relation("Reviewed")
}
''');

      expect(_relation(registry, 'written'), contains("'_Written'"));
      expect(_relation(registry, 'writers'), contains("'_Written'"));
      expect(_relation(registry, 'reviewed'), contains("'_Reviewed'"));
      expect(_relation(registry, 'reviewers'), contains("'_Reviewed'"));
    });

    test('table name and A/B order use the schema model name, not the Dart one',
        () {
      // `Class` is a Dart reserved word, so the Dart model is `ClassModel`;
      // Prisma still names the table after `Class`. With the Dart name,
      // "ClassModel" would sort after "ClassLabel" and flip the columns.
      final parsed = PrismaParser().parse('''
model Class {
  id    String      @id
  labels ClassLabel[]
}

model ClassLabel {
  id      String  @id
  classes Class[]
}
''');
      expect(parsed.models.first.name, 'ClassModel');
      expect(parsed.models.first.originalName, 'Class');

      final registry = _flatten(CbSchemaRegistryGenerator(parsed).generate());

      expect(registry, isNot(contains('ClassModelTo')));
      expect(
        _relation(registry, 'labels'),
        "RelationInfo.manyToMany(name: 'labels', targetModel: 'ClassLabel', "
        "joinTable: '_ClassToClassLabel', joinColumn: 'A', "
        "inverseJoinColumn: 'B')",
      );
      expect(
        _relation(registry, 'classes'),
        "RelationInfo.manyToMany(name: 'classes', "
        "targetModel: 'ClassModel', joinTable: '_ClassToClassLabel', "
        "joinColumn: 'B', inverseJoinColumn: 'A')",
      );
    });

    test('a list is not many-to-many when the opposite side holds the key', () {
      final registry = _registry('''
model User {
  id    String @id
  posts Post[]
}

model Post {
  id       String @id
  authorId String
  author   User   @relation(fields: [authorId], references: [id])
}
''');

      expect(registry, isNot(contains('RelationInfo.manyToMany')));
      expect(
        _relation(registry, 'posts'),
        "RelationInfo.oneToMany(name: 'posts', targetModel: 'Post', "
        "foreignKey: 'authorId')",
      );
      expect(
        _relation(registry, 'author'),
        "RelationInfo.manyToOne(name: 'author', targetModel: 'User', "
        "foreignKey: 'authorId')",
      );
    });
  });

  group('referenced column', () {
    test('a key that references a column other than id is registered', () {
      final registry = _registry('''
model Greenhouse {
  id   String              @id
  zone MistingZoneConfig?
}

model MistingZoneConfig {
  greenhouseId String   @id
  greenhouse   Greenhouse  @relation(fields: [greenhouseId], references: [id])
  sensors    ZoneSensor[]
}

model ZoneSensor {
  id       String             @id
  configId String             @map("config_id")
  config   MistingZoneConfig @relation(fields: [configId], references: [greenhouseId])
}
''');

      // References `id`: nothing extra is emitted (the runtime default).
      expect(
        _relation(registry, 'greenhouse'),
        "RelationInfo.oneToOne(name: 'greenhouse', targetModel: 'Greenhouse', "
        "foreignKey: 'greenhouseId', isOwner: true)",
      );
      expect(
        _relation(registry, 'zone'),
        "RelationInfo.oneToOne(name: 'zone', "
        "targetModel: 'MistingZoneConfig', foreignKey: 'greenhouseId', "
        "isOwner: false)",
      );

      // References `greenhouseId`, the primary key of MistingZoneConfig.
      expect(
          _relation(registry, 'config'), contains("foreignKey: 'config_id'"));
      expect(
          _relation(registry, 'sensors'), contains("foreignKey: 'config_id'"));
      expect(registry, contains("references: ['greenhouseId']"));
      expect(
          RegExp(r"references: \['greenhouseId'\]").allMatches(registry).length,
          2);
    });
  });

  group('parser keeps the names written in the schema', () {
    test('renamed models and fields expose originalName', () {
      final parsed = PrismaParser().parse('''
model Class {
  id      String  @id
  Payment Receipt[]
}

model Receipt {
  id      String @id
  classId String
  class   Class  @relation(fields: [classId], references: [id])
}
''');

      final classModel = parsed.models[0];
      expect(classModel.name, 'ClassModel');
      expect(classModel.originalName, 'Class');
      final payment = classModel.fields.firstWhere((f) => f.name == 'payment');
      expect(payment.originalName, 'Payment');

      final receipt = parsed.models[1];
      expect(receipt.originalName, 'Receipt');
      expect(receipt.prismaName, isNull);
      final classRef = receipt.fields.firstWhere((f) => f.name == 'classRef');
      expect(classRef.originalName, 'class');
      final id = receipt.fields.firstWhere((f) => f.name == 'id');
      expect(id.originalName, 'id');
      expect(id.prismaName, isNull);
    });
  });
}
