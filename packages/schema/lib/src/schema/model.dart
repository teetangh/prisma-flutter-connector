/// Models, views, composite types and their keys and indexes.
library;

import 'package:pfc_schema/src/schema/field.dart';
import 'package:pfc_schema/src/source/source.dart';

/// Sort order of a field inside a key or an index.
enum IndexSortOrder {
  asc('Asc'),
  desc('Desc');

  const IndexSortOrder(this.prismaName);

  /// The name used in schema files (`sort: Desc`).
  final String prismaName;

  static IndexSortOrder? fromPrismaName(String name) {
    for (final order in values) {
      if (order.prismaName == name) return order;
    }
    return null;
  }
}

/// One field of a key or an index, with its per-field options.
final class IndexField {
  const IndexField({
    required this.name,
    this.sort,
    this.length,
    this.operatorClass,
  });

  /// Name of the field in the model. Dotted when it addresses a field of a
  /// composite type (`address.street`).
  final String name;

  /// `sort:` as written, or null.
  final IndexSortOrder? sort;

  /// `length:` as written (MySQL prefix length), or null.
  final int? length;

  /// `ops:` as written (PostgreSQL operator class), or null.
  final String? operatorClass;

  @override
  String toString() => name;
}

/// The primary key of a model: `@id` on one field or `@@id([...])`.
final class PrimaryKey {
  PrimaryKey({
    required List<IndexField> fields,
    required this.name,
    required this.dbName,
    required this.clustered,
    required this.isDefinedOnField,
    required this.span,
  }) : fields = List.unmodifiable(fields);

  final List<IndexField> fields;

  /// `name:` of `@@id`: the name of the compound key in the client API.
  final String? name;

  /// `map:`: the name of the constraint in the database.
  final String? dbName;

  /// `clustered:` as written (SQL Server), or null.
  final bool? clustered;

  /// True for `@id` on a field, false for `@@id([...])`.
  final bool isDefinedOnField;

  final SourceSpan span;

  List<String> get fieldNames => [for (final f in fields) f.name];

  bool get isComposite => fields.length > 1;
}

/// A unique constraint: `@unique` on one field or `@@unique([...])`.
final class UniqueConstraint {
  UniqueConstraint({
    required List<IndexField> fields,
    required this.name,
    required this.dbName,
    required this.clustered,
    required this.isDefinedOnField,
    required this.span,
  }) : fields = List.unmodifiable(fields);

  final List<IndexField> fields;

  /// `name:` of `@@unique`: the name of the compound key in the client API.
  final String? name;

  /// `map:`: the name of the constraint in the database.
  final String? dbName;

  /// `clustered:` as written (SQL Server), or null.
  final bool? clustered;

  /// True for `@unique` on a field, false for `@@unique([...])`.
  final bool isDefinedOnField;

  final SourceSpan span;

  List<String> get fieldNames => [for (final f in fields) f.name];

  bool get isComposite => fields.length > 1;
}

/// A non-unique index: `@@index([...])` or `@@fulltext([...])`.
final class Index {
  Index({
    required List<IndexField> fields,
    required this.name,
    required this.dbName,
    required this.algorithm,
    required this.clustered,
    required this.isFulltext,
    required this.span,
  }) : fields = List.unmodifiable(fields);

  final List<IndexField> fields;

  /// `name:` as written, or null.
  final String? name;

  /// `map:`: the name of the index in the database.
  final String? dbName;

  /// `type:` as written (`Hash`, `Gin`, `BTree`, ...), or null.
  final String? algorithm;

  /// `clustered:` as written (SQL Server), or null.
  final bool? clustered;

  /// True for `@@fulltext`.
  final bool isFulltext;

  final SourceSpan span;

  List<String> get fieldNames => [for (final f in fields) f.name];
}

/// Whether a [Model] is a table or a view.
enum ModelKind { model, view }

/// A `model` or `view`.
final class Model {
  Model({
    required this.name,
    required this.kind,
    required this.dbName,
    required this.schemaName,
    required this.isIgnored,
    required this.documentation,
    required List<Field> fields,
    required this.primaryKey,
    required List<UniqueConstraint> uniques,
    required List<Index> indexes,
    required this.span,
  })  : fields = List.unmodifiable(fields),
        uniques = List.unmodifiable(uniques),
        indexes = List.unmodifiable(indexes),
        _fieldsByName = {for (final f in fields) f.name: f};

  /// Name of the model in the schema.
  final String name;

  final ModelKind kind;

  /// The table name from `@@map("...")`, or null when it equals [name].
  final String? dbName;

  /// The database schema from `@@schema("...")`, or null.
  final String? schemaName;

  /// Whether the model carries `@@ignore`.
  final bool isIgnored;

  /// Text of the `///` comments on the model, or null.
  final String? documentation;

  /// All fields in declaration order.
  final List<Field> fields;

  /// The primary key, or null when the model has none.
  final PrimaryKey? primaryKey;

  /// Unique constraints in declaration order (field-level first).
  final List<UniqueConstraint> uniques;

  /// Non-unique indexes in declaration order.
  final List<Index> indexes;

  /// Where the model is declared.
  final SourceSpan span;

  final Map<String, Field> _fieldsByName;

  bool get isView => kind == ModelKind.view;

  /// The name of the table (or view) in the database.
  String get tableName => dbName ?? name;

  /// The field called [name], or null.
  Field? field(String name) => _fieldsByName[name];

  /// Column-backed fields in declaration order.
  Iterable<StoredField> get storedFields => fields.whereType<StoredField>();

  /// Relation fields in declaration order.
  Iterable<RelationField> get relationFields =>
      fields.whereType<RelationField>();

  /// Every set of fields that identifies one row: the primary key first,
  /// then each unique constraint.
  List<List<String>> get uniqueCriteria => [
        if (primaryKey != null) primaryKey!.fieldNames,
        for (final unique in uniques) unique.fieldNames,
      ];

  @override
  String toString() => '${kind.name} $name';
}

/// A composite `type`: a group of fields embedded in a model (MongoDB).
final class CompositeType {
  CompositeType({
    required this.name,
    required this.documentation,
    required List<Field> fields,
    required this.span,
  }) : fields = List.unmodifiable(fields);

  final String name;
  final String? documentation;
  final List<Field> fields;
  final SourceSpan span;

  /// The field called [name], or null.
  Field? field(String name) {
    for (final field in fields) {
      if (field.name == name) return field;
    }
    return null;
  }

  @override
  String toString() => 'type $name';
}
