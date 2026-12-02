/// Relations: how relation fields are paired, what kind of relation they
/// form, which side holds the key, and what the implicit join table is
/// called.
library;

import 'package:pfc_schema/pfc_schema.dart';
import 'package:test/test.dart';

import 'support/fixtures.dart';

RelationField relationField(
        ResolvedSchema schema, String model, String field) =>
    schema.model(model)!.field(field)! as RelationField;

void main() {
  group('one-to-many', () {
    late ResolvedSchema schema;

    setUpAll(() {
      schema = resolveClean('''
model User {
  id    Int    @id
  posts Post[]
}

model Post {
  id       Int  @id
  authorId Int
  author   User @relation(fields: [authorId], references: [id], onDelete: Cascade, onUpdate: NoAction, map: "post_author_fk")
}
''');
    });

    test('is one relation, with the key-holding side as side A', () {
      final relation = schema.relations.single;
      expect(relation.kind, RelationKind.oneToMany);
      expect(relation.name, 'PostToUser');
      expect(relation.isNameExplicit, isFalse);
      expect(relation.a, const RelationSide(model: 'Post', field: 'author'));
      expect(relation.b, const RelationSide(model: 'User', field: 'posts'));
      expect(relation.foreignKeyFields, ['authorId']);
      expect(relation.references, ['id']);
      expect(relation.joinTable, isNull);
      expect(relation.isSelfRelation, isFalse);
      expect(relation.isCompositeKey, isFalse);
    });

    test('referential actions and the constraint name are kept', () {
      final relation = schema.relations.single;
      expect(relation.onDelete, ReferentialAction.cascade);
      expect(relation.onUpdate, ReferentialAction.noAction);
      expect(relation.constraintName, 'post_author_fk');
    });

    test('both fields know the relation and each other', () {
      final author = relationField(schema, 'Post', 'author');
      expect(author.relatedModel, 'User');
      expect(author.relationName, 'PostToUser');
      expect(author.oppositeField, 'posts');
      expect(author.ownsForeignKey, isTrue);
      expect(author.foreignKeyFields, ['authorId']);
      expect(author.references, ['id']);
      expect(author.onDelete, ReferentialAction.cascade);
      expect(author.isRequired, isTrue);

      final posts = relationField(schema, 'User', 'posts');
      expect(posts.relatedModel, 'Post');
      expect(posts.oppositeField, 'author');
      expect(posts.ownsForeignKey, isFalse);
      expect(posts.foreignKeyFields, isEmpty);
      expect(posts.references, isEmpty);
      expect(posts.isList, isTrue);
    });

    test('the schema finds the relation from either side', () {
      final relation = schema.relations.single;
      expect(schema.relationOf('Post', 'author'), same(relation));
      expect(schema.relationOf('User', 'posts'), same(relation));
      expect(schema.relationOf('User', 'id'), isNull);
      expect(schema.relationsOf('User'), [relation]);
      expect(relation.opposite('Post', 'author'), relation.b);
      expect(relation.opposite('User', 'posts'), relation.a);
    });

    test('relation fields are not stored fields', () {
      final post = schema.model('Post')!;
      expect(post.storedFields.map((f) => f.name), ['id', 'authorId']);
      expect(post.relationFields.map((f) => f.name), ['author']);
      expect(post.fields.map((f) => f.name), ['id', 'authorId', 'author']);
    });
  });

  group('one-to-one', () {
    test('the side with fields/references is side A', () {
      final schema = resolveClean('''
model User {
  id      Int      @id
  profile Profile?
}

model Profile {
  id     Int  @id
  userId Int  @unique
  user   User @relation(fields: [userId], references: [id])
}
''');
      final relation = schema.relations.single;
      expect(relation.kind, RelationKind.oneToOne);
      expect(relation.name, 'ProfileToUser');
      expect(relation.a, const RelationSide(model: 'Profile', field: 'user'));
      expect(relation.b, const RelationSide(model: 'User', field: 'profile'));
      expect(relation.foreignKeyFields, ['userId']);
      expect(relationField(schema, 'User', 'profile').ownsForeignKey, isFalse);
    });

    test('a foreign key that is also the primary key', () {
      final schema = resolveClean('''
model Organization {
  id      String               @id
  taxInfo OrganizationTaxInfo?
}

model OrganizationTaxInfo {
  organizationId String       @id
  organization   Organization @relation(fields: [organizationId], references: [id])
}
''');
      final relation = schema.relations.single;
      expect(relation.kind, RelationKind.oneToOne);
      expect(relation.foreignKeyFields, ['organizationId']);
      final key = schema.model('OrganizationTaxInfo')!.field('organizationId')!
          as ScalarField;
      expect(key.isId, isTrue);
      expect(key.hasDefault, isFalse);
    });
  });

  group('implicit many-to-many', () {
    test('unnamed: table _<A>To<B>, models in alphabetical order', () {
      final schema = resolveClean('''
model Post {
  id         Int        @id
  categories Category[]
}

model Category {
  id    Int    @id
  posts Post[]
}
''');
      final relation = schema.relations.single;
      expect(relation.kind, RelationKind.manyToMany);
      expect(relation.name, 'CategoryToPost');
      expect(relation.isNameExplicit, isFalse);
      expect(relation.joinTable!.name, '_CategoryToPost');
      expect(relation.joinTable!.columnA, 'A');
      expect(relation.joinTable!.columnB, 'B');
      // Category < Post, so Category is side A wherever it is declared.
      expect(relation.a, const RelationSide(model: 'Category', field: 'posts'));
      expect(
          relation.b, const RelationSide(model: 'Post', field: 'categories'));
      expect(relation.foreignKeyFields, isEmpty);
      expect(relation.references, isEmpty);
      expect(schema.manyToManyRelations, [relation]);
    });

    test('join columns seen from each field', () {
      final schema = resolveClean('''
model Post {
  id         Int        @id
  categories Category[]
}

model Category {
  id    Int    @id
  posts Post[]
}
''');
      final relation = schema.relations.single;
      // A category's own id is in column A; its posts are in column B.
      expect(relation.joinColumnFor('Category', 'posts'), 'A');
      expect(relation.inverseJoinColumnFor('Category', 'posts'), 'B');
      expect(relation.joinColumnFor('Post', 'categories'), 'B');
      expect(relation.inverseJoinColumnFor('Post', 'categories'), 'A');
    });

    test('named: table _<RelationName>, sides still by model name', () {
      final schema = resolveClean('''
model ClassPlan {
  id     Int     @id
  topics Topic[] @relation("TopicToClassPlan")
}

model Topic {
  id         Int         @id
  classPlans ClassPlan[] @relation("TopicToClassPlan")
}
''');
      final relation = schema.relations.single;
      expect(relation.name, 'TopicToClassPlan');
      expect(relation.isNameExplicit, isTrue);
      expect(relation.joinTable!.name, '_TopicToClassPlan');
      expect(relation.a.model, 'ClassPlan');
      expect(relation.b.model, 'Topic');
    });

    test('model names are compared as written (case-sensitive)', () {
      final schema = resolveClean('''
model b {
  id Int @id
  as A[]
}

model A {
  id Int @id
  bs b[]
}
''');
      // "A" (0x41) sorts before "b" (0x62).
      final relation = schema.relations.single;
      expect(relation.name, 'ATob');
      expect(relation.a.model, 'A');
    });

    test('two many-to-many relations between the same models', () {
      final schema = resolveClean('''
model Author {
  id       Int    @id
  written  Book[] @relation("Written")
  reviewed Book[] @relation("Reviewed")
}

model Book {
  id        Int      @id
  writers   Author[] @relation("Written")
  reviewers Author[] @relation("Reviewed")
}
''');
      expect(schema.relations.map((r) => r.joinTable!.name),
          ['_Written', '_Reviewed']);
      expect(schema.relationOf('Book', 'reviewers')!.name, 'Reviewed');
      expect(
          relationField(schema, 'Author', 'written').oppositeField, 'writers');
    });
  });

  group('self-relations', () {
    test('one-to-many', () {
      final schema = resolveClean('''
model SupportCase {
  id            Int           @id
  problemCaseId Int?
  problemCase   SupportCase?  @relation("ProblemIncidents", fields: [problemCaseId], references: [id], onDelete: SetNull)
  incidents     SupportCase[] @relation("ProblemIncidents")
}
''');
      final relation = schema.relations.single;
      expect(relation.kind, RelationKind.oneToMany);
      expect(relation.isSelfRelation, isTrue);
      expect(relation.a,
          const RelationSide(model: 'SupportCase', field: 'problemCase'));
      expect(relation.b,
          const RelationSide(model: 'SupportCase', field: 'incidents'));
      expect(relation.foreignKeyFields, ['problemCaseId']);
      expect(relation.joinTable, isNull);
      expect(relationField(schema, 'SupportCase', 'incidents').oppositeField,
          'problemCase');
    });

    test('one-to-one', () {
      final schema = resolveClean('''
model Node {
  id     Int   @id
  nextId Int?  @unique
  next   Node? @relation("Chain", fields: [nextId], references: [id])
  prev   Node? @relation("Chain")
}
''');
      final relation = schema.relations.single;
      expect(relation.kind, RelationKind.oneToOne);
      expect(relation.a, const RelationSide(model: 'Node', field: 'next'));
      expect(relation.b, const RelationSide(model: 'Node', field: 'prev'));
    });

    test('many-to-many: side A is the field whose name sorts first', () {
      final schema = resolveClean('''
model User {
  id         Int    @id
  following  User[] @relation("UserFollows")
  followedBy User[] @relation("UserFollows")
}
''');
      final relation = schema.relations.single;
      expect(relation.kind, RelationKind.manyToMany);
      expect(relation.joinTable!.name, '_UserFollows');
      // "followedBy" < "following", although it is declared second.
      expect(
          relation.a, const RelationSide(model: 'User', field: 'followedBy'));
      expect(relation.b, const RelationSide(model: 'User', field: 'following'));
      expect(relation.joinColumnFor('User', 'followedBy'), 'A');
      expect(relation.joinColumnFor('User', 'following'), 'B');
    });

    test('an unnamed self-relation is called <Model>To<Model>', () {
      final schema = resolveClean('''
model Employee {
  id        Int        @id
  managerId Int?
  manager   Employee?  @relation(fields: [managerId], references: [id])
  reports   Employee[]
}
''');
      expect(schema.relations.single.name, 'EmployeeToEmployee');
    });
  });

  group('several relations between the same models', () {
    // The case the 1.x generator got wrong: RateCard has a `Contract[]`
    // list, but it belongs to a different relation than `ownedRateCards`.
    late ResolvedSchema schema;

    setUpAll(() {
      schema = resolveClean('''
model Contract {
  id             Int        @id
  rateCardId     Int?
  rateCard       RateCard?  @relation("ContractRateCard", fields: [rateCardId], references: [id])
  ownedRateCards RateCard[] @relation("RateCardOwnerContract")
}

model RateCard {
  id              Int        @id
  ownerContractId Int?
  ownerContract   Contract?  @relation("RateCardOwnerContract", fields: [ownerContractId], references: [id])
  contracts       Contract[] @relation("ContractRateCard")
}
''');
    });

    test('are paired by name, never across names', () {
      expect(schema.relations, hasLength(2));
      expect(schema.relations.map((r) => r.kind),
          everyElement(RelationKind.oneToMany));
      expect(schema.manyToManyRelations, isEmpty);

      final owner = schema.relationOf('Contract', 'ownedRateCards')!;
      expect(owner.name, 'RateCardOwnerContract');
      expect(owner.a,
          const RelationSide(model: 'RateCard', field: 'ownerContract'));
      expect(owner.foreignKeyFields, ['ownerContractId']);

      final card = schema.relationOf('RateCard', 'contracts')!;
      expect(card.name, 'ContractRateCard');
      expect(card.a, const RelationSide(model: 'Contract', field: 'rateCard'));
      expect(card.foreignKeyFields, ['rateCardId']);
    });

    test('each list field points at the right opposite field', () {
      expect(relationField(schema, 'Contract', 'ownedRateCards').oppositeField,
          'ownerContract');
      expect(relationField(schema, 'RateCard', 'contracts').oppositeField,
          'rateCard');
    });

    test('one named and one unnamed relation can coexist', () {
      final mixed = resolveClean('''
model User {
  id       Int    @id
  posts    Post[]
  favorite Post[] @relation("Favorites")
}

model Post {
  id       Int    @id
  authorId Int
  author   User   @relation(fields: [authorId], references: [id])
  fans     User[] @relation("Favorites")
}
''');
      expect(mixed.relationOf('User', 'posts')!.kind, RelationKind.oneToMany);
      expect(mixed.relationOf('User', 'posts')!.name, 'PostToUser');
      expect(
          mixed.relationOf('User', 'favorite')!.kind, RelationKind.manyToMany);
      expect(
          mixed.relationOf('User', 'favorite')!.joinTable!.name, '_Favorites');
    });
  });

  group('composite foreign keys', () {
    test('all columns and their references are kept, in order', () {
      final schema = resolveClean('''
model Class {
  id          Int            @id
  classPlanId Int
  materials   PlanMaterial[]

  @@unique([id, classPlanId])
}

model PlanMaterial {
  id          Int    @id
  classId     Int?
  classPlanId Int?
  class       Class? @relation(fields: [classId, classPlanId], references: [id, classPlanId])
}
''');
      final relation = schema.relations.single;
      expect(relation.kind, RelationKind.oneToMany);
      expect(relation.isCompositeKey, isTrue);
      expect(relation.foreignKeyFields, ['classId', 'classPlanId']);
      expect(relation.references, ['id', 'classPlanId']);
      final field = relationField(schema, 'PlanMaterial', 'class');
      expect(field.foreignKeyFields, ['classId', 'classPlanId']);
      expect(field.references, ['id', 'classPlanId']);
    });

    test('a key may reference a unique field other than the id', () {
      final schema = resolveClean('''
model User {
  id    Int    @id
  email String @unique
  notes Note[]
}

model Note {
  id        Int    @id
  userEmail String
  user      User   @relation(fields: [userEmail], references: [email])
}
''');
      expect(schema.relations.single.references, ['email']);
    });
  });

  group('names that need care in generated code', () {
    test('a model called Class and a field called class', () {
      final schema = resolveClean('''
model Class {
  id       Int       @id
  Students Student[]
}

model Student {
  id      Int   @id
  classId Int
  class   Class @relation(fields: [classId], references: [id])
}
''');
      // Names are kept exactly as written; renaming is the generator's job.
      expect(schema.model('Class'), isNotNull);
      expect(schema.model('Student')!.field('class'), isA<RelationField>());
      expect(schema.model('Class')!.field('Students'), isA<RelationField>());
      expect(schema.relations.single.name, 'ClassToStudent');
    });
  });

  group('relations to views', () {
    test('a view can be the referenced side', () {
      final result = loadSchemaString('''
model User {
  id      Int          @id
  summary UserSummary?
}

view UserSummary {
  userId Int  @unique
  user   User @relation(fields: [userId], references: [id])
}
''');
      expect(result.errors, isEmpty);
      expect(result.schema.relations.single.kind, RelationKind.oneToOne);
    });
  });

  group('errors', () {
    test('a relation field without an opposite field', () {
      final result = loadSchemaString('''
model User {
  id Int @id
}

model Post {
  id       Int  @id
  authorId Int
  author   User @relation(fields: [authorId], references: [id])
}
''');
      final diagnostic = result.diagnostics.single;
      expect(diagnostic.code, DiagnosticCode.missingOppositeRelationField);
      expect(diagnostic.span.display, 'schema.prisma:8:3');
      expect(diagnostic.message, contains('"author" on "Post"'));
      expect(diagnostic.message, contains('on "User"'));
      // The field is still in the model, just without an opposite side.
      final field =
          result.schema.model('Post')!.field('author')! as RelationField;
      expect(field.oppositeField, isNull);
      expect(result.schema.relations, isEmpty);
    });

    test('a self-relation with only one field', () {
      expect(
        codesOf('''
model Employee {
  id        Int       @id
  managerId Int?
  manager   Employee? @relation(fields: [managerId], references: [id])
}
'''),
        [DiagnosticCode.missingOppositeRelationField],
      );
    });

    test('two unnamed relations between the same models are ambiguous', () {
      final result = loadSchemaString('''
model User {
  id       Int    @id
  written  Post[]
  reviewed Post[]
}

model Post {
  id         Int  @id
  authorId   Int
  reviewerId Int
  author     User @relation(fields: [authorId], references: [id])
  reviewer   User @relation(fields: [reviewerId], references: [id])
}
''');
      expect(result.diagnostics.map((d) => d.code).toSet(),
          {DiagnosticCode.ambiguousRelation});
      // One diagnostic per field involved.
      expect(result.diagnostics, hasLength(4));
      expect(result.diagnostics.first.message, contains('@relation("<name>")'));
    });

    test('the same name used by three fields of a self-relation', () {
      expect(
        codesOf('''
model Node {
  id Int    @id
  a  Node[] @relation("R")
  b  Node[] @relation("R")
  c  Node[] @relation("R")
}
''').toSet(),
        {DiagnosticCode.ambiguousRelation},
      );
    });

    test('names that do not match leave both sides unpaired', () {
      expect(
        codesOf('''
model User {
  id    Int    @id
  posts Post[] @relation("Written")
}

model Post {
  id       Int  @id
  authorId Int
  author   User @relation("Authored", fields: [authorId], references: [id])
}
'''),
        [
          DiagnosticCode.missingOppositeRelationField,
          DiagnosticCode.missingOppositeRelationField,
        ],
      );
    });

    test('a one-to-many relation without fields/references', () {
      final result = loadSchemaString('''
model User {
  id    Int    @id
  posts Post[]
}

model Post {
  id     Int  @id
  author User
}
''');
      expect(result.diagnostics.single.code, DiagnosticCode.invalidRelation);
      expect(result.diagnostics.single.message,
          contains('@relation(fields: [...], references: [...])'));
    });

    test('fields on the list side of a one-to-many relation', () {
      expect(
        codesOf('''
model User {
  id     Int    @id
  postId Int
  posts  Post[] @relation(fields: [postId], references: [id])
}

model Post {
  id       Int  @id
  authorId Int
  author   User @relation(fields: [authorId], references: [id])
}
'''),
        [DiagnosticCode.invalidRelation],
      );
    });

    test('a one-to-one relation where neither side declares the key', () {
      expect(
        codesOf('''
model User {
  id      Int      @id
  profile Profile?
}

model Profile {
  id   Int   @id
  user User?
}
'''),
        [DiagnosticCode.invalidRelation],
      );
    });

    test('a one-to-one relation where both sides declare the key', () {
      expect(
        codesOf('''
model User {
  id        Int      @id
  profileId Int?     @unique
  profile   Profile? @relation(fields: [profileId], references: [id])
}

model Profile {
  id     Int   @id
  userId Int?  @unique
  user   User? @relation(fields: [userId], references: [id])
}
'''),
        [DiagnosticCode.invalidRelation],
      );
    });

    test('a required field on the side without the key of a one-to-one', () {
      final result = loadSchemaString('''
model User {
  id      Int     @id
  profile Profile
}

model Profile {
  id     Int  @id
  userId Int  @unique
  user   User @relation(fields: [userId], references: [id])
}
''');
      expect(result.diagnostics.single.code, DiagnosticCode.invalidRelation);
      expect(result.diagnostics.single.message, contains('"Profile?"'));
    });

    test('fields/references on an implicit many-to-many relation', () {
      expect(
        codesOf('''
model Post {
  id         Int        @id
  categoryId Int
  categories Category[] @relation(fields: [categoryId], references: [id])
}

model Category {
  id    Int    @id
  posts Post[]
}
'''),
        [DiagnosticCode.invalidRelation],
      );
    });

    test('an implicit many-to-many relation needs single-field ids', () {
      final result = loadSchemaString('''
model Post {
  a          Int
  b          Int
  categories Category[]

  @@id([a, b])
}

model Category {
  id    Int    @id
  posts Post[]
}
''');
      expect(result.diagnostics.single.code, DiagnosticCode.invalidRelation);
      expect(result.diagnostics.single.message,
          contains('has no single-field @id'));
    });

    test('a different number of fields and references', () {
      expect(
        codesOf('''
model User {
  id    Int    @id
  posts Post[]
}

model Post {
  id       Int  @id
  authorId Int
  tenantId Int
  author   User @relation(fields: [authorId, tenantId], references: [id])
}
'''),
        [DiagnosticCode.relationFieldCountMismatch],
      );
    });

    test('unknown fields in fields/references', () {
      final result = loadSchemaString('''
model User {
  id    Int    @id
  posts Post[]
}

model Post {
  id       Int  @id
  authorId Int
  author   User @relation(fields: [writerId], references: [uuid])
}
''');
      expect(result.diagnostics.map((d) => d.code), [
        DiagnosticCode.unknownField,
        DiagnosticCode.unknownField,
      ]);
      expect(result.diagnostics.first.message, contains('"writerId"'));
      expect(result.diagnostics.first.span.text, 'writerId');
      expect(result.diagnostics.last.message, contains('"uuid"'));
    });

    test('a relation field listed in fields', () {
      expect(
        codesOf('''
model User {
  id    Int    @id
  posts Post[]
}

model Post {
  id       Int  @id
  authorId Int
  author   User @relation(fields: [author], references: [id])
}
'''),
        [DiagnosticCode.invalidRelation],
      );
    });

    test('an unknown referential action', () {
      final result = loadSchemaString('''
model User {
  id    Int    @id
  posts Post[]
}

model Post {
  id       Int  @id
  authorId Int
  author   User @relation(fields: [authorId], references: [id], onDelete: Destroy)
}
''');
      expect(result.diagnostics.single.code,
          DiagnosticCode.unknownReferentialAction);
      expect(result.diagnostics.single.message,
          contains('Cascade, Restrict, NoAction, SetNull, SetDefault'));
    });

    test('referential actions on the side without the key', () {
      expect(
        codesOf('''
model User {
  id    Int    @id
  posts Post[] @relation(onDelete: Cascade)
}

model Post {
  id       Int  @id
  authorId Int
  author   User @relation(fields: [authorId], references: [id])
}
'''),
        [DiagnosticCode.invalidRelation],
      );
    });

    test('an unknown @relation argument', () {
      expect(
        codesOf('''
model User {
  id    Int    @id
  posts Post[]
}

model Post {
  id       Int  @id
  authorId Int
  author   User @relation(fields: [authorId], references: [id], cascade: true)
}
'''),
        [DiagnosticCode.unknownArgument],
      );
    });

    test('@relation on a scalar field', () {
      expect(
        codesOf('''
model User {
  id   Int    @id
  name String @relation("x")
}
'''),
        [DiagnosticCode.attributeNotAllowed],
      );
    });

    test('scalar attributes on a relation field', () {
      expect(
        codesOf('''
model User {
  id    Int    @id
  posts Post[] @map("user_posts")
}

model Post {
  id       Int  @id
  authorId Int
  author   User @unique @relation(fields: [authorId], references: [id])
}
'''),
        [
          DiagnosticCode.attributeNotAllowed,
          DiagnosticCode.attributeNotAllowed
        ],
      );
    });

    test('a relation to a model that does not exist is an unknown type', () {
      final result = loadSchemaString('''
model Post {
  id     Int  @id
  author User
}
''');
      expect(result.diagnostics.single.code, DiagnosticCode.unknownType);
      expect(result.diagnostics.single.span.text, 'User');
    });
  });
}
