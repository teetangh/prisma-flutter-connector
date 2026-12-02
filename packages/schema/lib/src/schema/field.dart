/// Fields of a resolved model.
library;

import 'package:pfc_schema/src/ast/ast.dart' show FieldArity;
import 'package:pfc_schema/src/schema/defaults.dart';
import 'package:pfc_schema/src/schema/native_type.dart';
import 'package:pfc_schema/src/schema/relation.dart';
import 'package:pfc_schema/src/source/source.dart';

export 'package:pfc_schema/src/ast/ast.dart' show FieldArity;

/// The built-in scalar types of the Prisma schema language.
enum ScalarType {
  string('String'),
  boolean('Boolean'),
  int('Int'),
  bigInt('BigInt'),
  float('Float'),
  decimal('Decimal'),
  dateTime('DateTime'),
  json('Json'),
  bytes('Bytes');

  const ScalarType(this.prismaName);

  /// The name used in schema files.
  final String prismaName;

  /// The scalar type called [name] in a schema, or null.
  static ScalarType? fromPrismaName(String name) {
    for (final type in values) {
      if (type.prismaName == name) return type;
    }
    return null;
  }
}

/// A field of a model, view or composite type.
///
/// Either a [StoredField], which is backed by a column, or a
/// [RelationField], which is not.
sealed class Field {
  const Field({
    required this.name,
    required this.arity,
    required this.isIgnored,
    required this.documentation,
    required this.span,
  });

  /// Name of the field in the schema.
  final String name;

  final FieldArity arity;

  /// Whether the field carries `@ignore`.
  final bool isIgnored;

  /// Text of the `///` comments on the field, or null.
  final String? documentation;

  /// Where the field is declared.
  final SourceSpan span;

  bool get isRequired => arity == FieldArity.required;

  bool get isOptional => arity == FieldArity.optional;

  bool get isList => arity == FieldArity.list;

  /// The type as written in a schema, without `?` or `[]`.
  String get typeName;
}

/// A field that is stored in a column of its model's table.
sealed class StoredField extends Field {
  const StoredField({
    required super.name,
    required super.arity,
    required super.isIgnored,
    required super.documentation,
    required super.span,
    required this.dbName,
    required this.defaultValue,
    required this.isId,
    required this.isUnique,
    required this.isUpdatedAt,
    required this.nativeType,
  });

  /// The column name from `@map("...")`, or null when it equals [name].
  final String? dbName;

  /// The value from `@default(...)`, or null.
  final DefaultValue? defaultValue;

  /// Whether this single field is the primary key (`@id`, or an `@@id` over
  /// just this field).
  final bool isId;

  /// Whether this single field is unique (`@unique`, or an `@@unique` over
  /// just this field).
  final bool isUnique;

  /// Whether the field carries `@updatedAt`.
  final bool isUpdatedAt;

  /// The native database type from `@db.<Type>(...)`, or null.
  final NativeType? nativeType;

  /// The name of the column in the database.
  String get columnName => dbName ?? name;

  bool get hasDefault => defaultValue != null;
}

/// A field of a built-in scalar type.
final class ScalarField extends StoredField {
  const ScalarField({
    required super.name,
    required super.arity,
    required super.isIgnored,
    required super.documentation,
    required super.span,
    required super.dbName,
    required super.defaultValue,
    required super.isId,
    required super.isUnique,
    required super.isUpdatedAt,
    required super.nativeType,
    required this.type,
  });

  final ScalarType type;

  @override
  String get typeName => type.prismaName;
}

/// A field whose type is an enum declared in the schema.
final class EnumField extends StoredField {
  const EnumField({
    required super.name,
    required super.arity,
    required super.isIgnored,
    required super.documentation,
    required super.span,
    required super.dbName,
    required super.defaultValue,
    required super.isId,
    required super.isUnique,
    required super.isUpdatedAt,
    required super.nativeType,
    required this.enumName,
  });

  /// Name of the enum in the schema.
  final String enumName;

  @override
  String get typeName => enumName;
}

/// A field whose type is a composite `type` declared in the schema.
final class CompositeField extends StoredField {
  const CompositeField({
    required super.name,
    required super.arity,
    required super.isIgnored,
    required super.documentation,
    required super.span,
    required super.dbName,
    required super.defaultValue,
    required super.isId,
    required super.isUnique,
    required super.isUpdatedAt,
    required super.nativeType,
    required this.compositeTypeName,
  });

  /// Name of the composite type in the schema.
  final String compositeTypeName;

  @override
  String get typeName => compositeTypeName;
}

/// A field declared as `Unsupported("...")`: a column whose database type
/// has no equivalent in the schema language.
final class UnsupportedField extends StoredField {
  const UnsupportedField({
    required super.name,
    required super.arity,
    required super.isIgnored,
    required super.documentation,
    required super.span,
    required super.dbName,
    required super.defaultValue,
    required super.isId,
    required super.isUnique,
    required super.isUpdatedAt,
    required super.nativeType,
    required this.databaseType,
  });

  /// The database type written inside `Unsupported("...")`.
  final String databaseType;

  @override
  String get typeName => 'Unsupported("$databaseType")';
}

/// One side of a relation to another model. Not stored in a column itself;
/// the link is held by foreign-key fields or by an implicit join table.
final class RelationField extends Field {
  RelationField({
    required super.name,
    required super.arity,
    required super.isIgnored,
    required super.documentation,
    required super.span,
    required this.relatedModel,
    required this.relationName,
    required this.oppositeField,
    required List<String> foreignKeyFields,
    required List<String> references,
    required this.onDelete,
    required this.onUpdate,
    required this.constraintName,
  })  : foreignKeyFields = List.unmodifiable(foreignKeyFields),
        references = List.unmodifiable(references);

  /// Name of the model on the other side.
  final String relatedModel;

  /// Name of the relation: the one written in `@relation("...")`, or the
  /// generated `<A>To<B>`. Use it with the schema's relation lookup.
  final String relationName;

  /// Name of the field on [relatedModel] that is the other side of this
  /// relation, or null when the schema does not declare one (an error).
  final String? oppositeField;

  /// Scalar fields of this model holding the foreign key
  /// (`@relation(fields: [...])`). Empty on the side that does not own it.
  final List<String> foreignKeyFields;

  /// Fields of [relatedModel] that the key points at
  /// (`@relation(references: [...])`). Empty on the side that does not own
  /// the key.
  final List<String> references;

  /// `onDelete:` as written, or null when left to the default.
  final ReferentialAction? onDelete;

  /// `onUpdate:` as written, or null when left to the default.
  final ReferentialAction? onUpdate;

  /// Name of the foreign-key constraint from `@relation(map: "...")`.
  final String? constraintName;

  /// Whether this side holds the foreign key.
  bool get ownsForeignKey => foreignKeyFields.isNotEmpty;

  @override
  String get typeName => relatedModel;
}
