/// Mutable working state used while a schema is being resolved. Nothing in
/// this file is part of the public API.
library;

import 'package:pfc_schema/src/ast/ast.dart';
import 'package:pfc_schema/src/resolver/arguments.dart';
import 'package:pfc_schema/src/schema/defaults.dart';
import 'package:pfc_schema/src/schema/field.dart';
import 'package:pfc_schema/src/schema/model.dart';
import 'package:pfc_schema/src/schema/native_type.dart';
import 'package:pfc_schema/src/schema/relation.dart';
import 'package:pfc_schema/src/source/source.dart';

/// What a column-backed field's type turned out to be.
enum FieldKind { scalar, enumeration, composite, unsupported }

/// A column-backed field whose attributes are still being read.
final class StoredFieldDraft {
  StoredFieldDraft(this.declaration, this.kind);

  final FieldDeclaration declaration;
  final FieldKind kind;

  /// Set when [kind] is [FieldKind.scalar].
  ScalarType? scalar;

  /// Set when [kind] is [FieldKind.unsupported].
  String? databaseType;

  String? dbName;
  DefaultValue? defaultValue;
  NativeType? nativeType;
  bool isUpdatedAt = false;
  bool isIgnored = false;

  String get name => declaration.name.name;

  bool get isList => declaration.type.arity == FieldArity.list;
}

/// A primary key or unique constraint before it is frozen.
final class KeyDraft {
  KeyDraft({
    required this.fields,
    required this.name,
    required this.dbName,
    required this.clustered,
    required this.isDefinedOnField,
    required this.span,
  });

  final List<IndexField> fields;
  final String? name;
  final String? dbName;
  final bool? clustered;
  final bool isDefinedOnField;
  final SourceSpan span;
}

/// A relation field before it has been paired with its opposite side.
final class PendingRelationField {
  PendingRelationField({
    required this.owner,
    required this.declaration,
    required this.target,
  });

  /// The model declaring the field.
  final ModelDraft owner;

  final FieldDeclaration declaration;

  /// Name of the model the field points at.
  final String target;

  /// The `@relation` attribute, when one is written.
  Attribute? attribute;

  /// The name written in `@relation("...")`, or null.
  String? name;

  /// `fields: [...]`, or null when not written.
  List<FieldReference>? fields;

  /// `references: [...]`, or null when not written.
  List<FieldReference>? references;

  ReferentialAction? onDelete;
  ReferentialAction? onUpdate;
  String? constraintName;
  bool isIgnored = false;

  String get fieldName => declaration.name.name;

  bool get isList => declaration.type.arity == FieldArity.list;

  bool get isOptional => declaration.type.arity == FieldArity.optional;

  /// Whether `fields:` was written with at least one field.
  bool get hasFields => fields != null && fields!.isNotEmpty;

  /// Whether `references:` was written with at least one field.
  bool get hasReferences => references != null && references!.isNotEmpty;

  /// Where to point for problems with this relation field.
  SourceSpan get span => declaration.span;
}

/// A model or view (or composite type) while it is being resolved.
final class ModelDraft {
  ModelDraft(this.declaration);

  final ModelDeclaration declaration;

  /// Column-backed fields by name, in declaration order.
  final Map<String, StoredFieldDraft> stored = {};

  /// Relation fields in declaration order.
  final List<PendingRelationField> relations = [];

  /// Finished relation fields by name, filled in by the relation resolver.
  final Map<String, RelationField> resolvedRelations = {};

  final List<KeyDraft> fieldLevelIds = [];
  final List<KeyDraft> blockIds = [];
  final List<KeyDraft> fieldLevelUniques = [];
  final List<KeyDraft> blockUniques = [];
  final List<Index> indexes = [];

  /// The primary key chosen among [fieldLevelIds] and [blockIds].
  KeyDraft? primaryKey;

  String? dbName;
  String? schemaName;
  bool isIgnored = false;

  String get name => declaration.name.name;

  /// The relation field called [name], or null.
  PendingRelationField? relationNamed(String name) {
    for (final relation in relations) {
      if (relation.fieldName == name) return relation;
    }
    return null;
  }

  /// The single field forming the primary key, or null when there is no
  /// primary key or it is compound.
  StoredFieldDraft? get singleIdField {
    final key = primaryKey;
    if (key == null || key.fields.length != 1) return null;
    return stored[key.fields.single.name];
  }
}
