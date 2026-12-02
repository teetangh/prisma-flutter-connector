/// Relations between models.
library;

import 'package:pfc_schema/src/source/source.dart';

/// What the database does to referencing rows when the referenced row is
/// deleted or its key is updated.
enum ReferentialAction {
  cascade('Cascade'),
  restrict('Restrict'),
  noAction('NoAction'),
  setNull('SetNull'),
  setDefault('SetDefault');

  const ReferentialAction(this.prismaName);

  /// The name used in schema files.
  final String prismaName;

  /// The action called [name] in a schema, or null.
  static ReferentialAction? fromPrismaName(String name) {
    for (final action in values) {
      if (action.prismaName == name) return action;
    }
    return null;
  }
}

/// The shape of a relation.
enum RelationKind {
  /// One record on each side. Side A holds the foreign key.
  oneToOne,

  /// Side A (many records) holds the foreign key to side B (one record).
  oneToMany,

  /// Many records on both sides, linked through an implicit join table.
  manyToMany,
}

/// One end of a relation: a relation field on a model.
final class RelationSide {
  const RelationSide({required this.model, required this.field});

  /// Name of the model.
  final String model;

  /// Name of the relation field on [model].
  final String field;

  @override
  bool operator ==(Object other) =>
      other is RelationSide && other.model == model && other.field == field;

  @override
  int get hashCode => Object.hash(model, field);

  @override
  String toString() => '$model.$field';
}

/// The hidden table Prisma keeps for an implicit many-to-many relation.
final class ImplicitJoinTable {
  const ImplicitJoinTable({required this.name});

  /// Table name: `_` followed by the relation name.
  final String name;

  /// Column referencing side A of the relation.
  String get columnA => 'A';

  /// Column referencing side B of the relation.
  String get columnB => 'B';

  @override
  String toString() => name;
}

/// A relation: two relation fields that are the two sides of one link.
///
/// The roles of [a] and [b] follow Prisma:
/// - one-to-one and one-to-many: [a] is the side that holds the foreign key
///   (the "many" side of a one-to-many), [b] is the referenced side;
/// - many-to-many: the two models in lexicographic order of their names, or,
///   for a self-relation, the two fields in lexicographic order. Column `A`
///   of the join table references [a]'s model.
final class Relation {
  Relation({
    required this.name,
    required this.isNameExplicit,
    required this.kind,
    required this.a,
    required this.b,
    required List<String> foreignKeyFields,
    required List<String> references,
    required this.onDelete,
    required this.onUpdate,
    required this.constraintName,
    required this.joinTable,
    required this.span,
  })  : foreignKeyFields = List.unmodifiable(foreignKeyFields),
        references = List.unmodifiable(references);

  /// The name from `@relation("...")`, or the generated `<A>To<B>` with the
  /// two model names in lexicographic order.
  final String name;

  /// Whether [name] was written in the schema.
  final bool isNameExplicit;

  final RelationKind kind;

  /// See the class documentation for which side is A.
  final RelationSide a;

  /// See the class documentation for which side is B.
  final RelationSide b;

  /// Fields of [a]'s model holding the foreign key. Empty for many-to-many.
  final List<String> foreignKeyFields;

  /// Fields of [b]'s model the key points at. Empty for many-to-many.
  final List<String> references;

  /// `onDelete:` as written, or null.
  final ReferentialAction? onDelete;

  /// `onUpdate:` as written, or null.
  final ReferentialAction? onUpdate;

  /// Name of the foreign-key constraint from `map:`, or null.
  final String? constraintName;

  /// The implicit join table. Non-null exactly for many-to-many relations.
  final ImplicitJoinTable? joinTable;

  /// Where side A's field is declared.
  final SourceSpan span;

  bool get isSelfRelation => a.model == b.model;

  bool get isManyToMany => kind == RelationKind.manyToMany;

  /// Whether the foreign key spans more than one column.
  bool get isCompositeKey => foreignKeyFields.length > 1;

  /// The side whose field is [field] on [model], or null.
  RelationSide? sideOf(String model, String field) {
    if (a.model == model && a.field == field) return a;
    if (b.model == model && b.field == field) return b;
    return null;
  }

  /// The other side, seen from [field] on [model].
  RelationSide opposite(String model, String field) =>
      (a.model == model && a.field == field) ? b : a;

  /// For a many-to-many relation: the join-table column holding the id of
  /// the record that owns [field] on [model] (`A` or `B`).
  ///
  /// Prisma's rule, from prisma/prisma-engines at commit d1b3f377:
  ///
  /// - `psl/parser-database/src/relations.rs`, `ingest_relation`: side A is
  ///   the field on the model whose name sorts first; "for self-relations
  ///   ... model A and model B are the same. The lexicographical order is on
  ///   field names", so side A is the field whose name sorts first.
  /// - `query-compiler/query-builders/sql-query-builder/src/
  ///   model_extensions/relation.rs`, `identifier_columns` / `join_columns`:
  ///   for the field on side A, the record's own id is in column `A` and the
  ///   related records' ids are in column `B`; the other way round for the
  ///   field on side B.
  ///
  /// Example: `followedBy User[]` / `following User[]` on `User`. Side A is
  /// `followedBy`. A row `(A: x, B: y)` means `x.followedBy` contains `y`
  /// and `y.following` contains `x`: y follows x.
  String joinColumnFor(String model, String field) =>
      (a.model == model && a.field == field) ? 'A' : 'B';

  /// For a many-to-many relation: the join-table column holding the ids of
  /// the records reached through [field] on [model].
  String inverseJoinColumnFor(String model, String field) =>
      (a.model == model && a.field == field) ? 'B' : 'A';

  @override
  String toString() => 'Relation($name: $a ${switch (kind) {
        RelationKind.oneToOne => '1-1',
        RelationKind.oneToMany => 'n-1',
        RelationKind.manyToMany => 'm-n',
      }} $b)';
}
