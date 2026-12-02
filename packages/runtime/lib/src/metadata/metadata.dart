/// Runtime description of a schema.
///
/// Everything the runtime knows about tables, columns, keys and relations
/// comes from these objects. They are immutable and const-constructible, so
/// generated code can hold them as `const` values and pass them to the
/// client; there is no global registry. Types are never guessed from the
/// values of a query.
library;

/// The type of a column, as the schema declares it.
enum ScalarKind {
  string,
  boolean,
  int,
  bigInt,
  float,
  decimal,
  dateTime,
  json,
  bytes,

  /// A database enum; see [ColumnMeta.enumName].
  enumeration,
}

/// A value the client produces itself when a create leaves the field out.
enum GeneratedValue {
  /// `@default(cuid())`
  cuid,

  /// `@default(uuid())` / `@default(uuid(4))`
  uuidV4,

  /// A client-side default this runtime cannot produce yet (`uuid(7)`,
  /// `cuid(2)`, `nanoid()`, `ulid()`): the caller has to supply the value.
  unsupported,
}

/// One column-backed field of a model.
final class ColumnMeta {
  const ColumnMeta({
    required this.name,
    required this.column,
    required this.kind,
    this.nativeType,
    this.isList = false,
    this.isNullable = false,
    this.enumName,
    this.hasDatabaseDefault = false,
    this.generated,
    this.isUpdatedAt = false,
  });

  /// Field name in the schema (and in queries and result rows).
  final String name;

  /// Column name in the database.
  final String column;

  final ScalarKind kind;

  /// Native type name from `@db.<Name>` (`Timestamptz`, `Uuid`, `JsonB`,
  /// `Date`, ...), or null for the provider's default mapping.
  final String? nativeType;

  final bool isList;

  final bool isNullable;

  /// Schema name of the enum when [kind] is [ScalarKind.enumeration].
  final String? enumName;

  /// Whether the database fills the column when an insert leaves it out
  /// (`now()`, `autoincrement()`, `dbgenerated(...)`, a literal default).
  final bool hasDatabaseDefault;

  /// Set when the client fills the column itself on create.
  final GeneratedValue? generated;

  /// Whether the field carries `@updatedAt`.
  final bool isUpdatedAt;

  /// Whether a create may leave this field out.
  bool get isOptionalOnCreate =>
      isNullable ||
      isList ||
      hasDatabaseDefault ||
      isUpdatedAt ||
      (generated != null && generated != GeneratedValue.unsupported);
}

/// How a relation field is linked to its target.
enum RelationLink {
  /// This model holds the foreign key: [RelationMeta.localFields] are the
  /// key fields here, [RelationMeta.targetFields] what they reference.
  foreignKey,

  /// The target holds the foreign key: [RelationMeta.localFields] are the
  /// referenced fields here, [RelationMeta.targetFields] the key fields
  /// there.
  inverse,

  /// An implicit many-to-many relation through a join table.
  manyToMany,
}

/// One relation field of a model.
///
/// Whatever the [link], a target row belongs to a local row when
/// `local.localFields[i] == target.targetFields[i]` for every `i`; for
/// [RelationLink.manyToMany] the comparison goes through [joinTable].
final class RelationMeta {
  const RelationMeta({
    required this.name,
    required this.target,
    required this.isList,
    required this.link,
    required this.localFields,
    required this.targetFields,
    this.joinTable,
    this.localJoinColumn,
    this.targetJoinColumn,
  });

  /// Field name in the schema.
  final String name;

  /// Name of the related model.
  final String target;

  /// Whether the field holds many records.
  final bool isList;

  final RelationLink link;

  /// Field names on this model; see the class documentation.
  final List<String> localFields;

  /// Field names on [target]; see the class documentation.
  final List<String> targetFields;

  /// Name of the implicit join table, for [RelationLink.manyToMany].
  final String? joinTable;

  /// Join-table column holding this model's key (`A` or `B`).
  final String? localJoinColumn;

  /// Join-table column holding the target's key (`A` or `B`).
  final String? targetJoinColumn;
}

/// A model or view.
final class ModelMeta {
  const ModelMeta({
    required this.name,
    required this.table,
    this.schema,
    required this.columns,
    this.primaryKey = const [],
    this.uniques = const [],
    this.relations = const [],
  });

  /// Model name in the schema.
  final String name;

  /// Table (or view) name in the database.
  final String table;

  /// Database schema from `@@schema`, or null for the connection's default.
  final String? schema;

  /// Column-backed fields in declaration order. `@ignore` fields and
  /// `Unsupported` fields are not listed: they are never read or written.
  final List<ColumnMeta> columns;

  /// Field names of the primary key; empty when the model has none.
  final List<String> primaryKey;

  /// Field names of each unique constraint.
  final List<List<String>> uniques;

  final List<RelationMeta> relations;

  /// The column-backed field called [name], or null.
  ColumnMeta? column(String name) {
    for (final column in columns) {
      if (column.name == name) return column;
    }
    return null;
  }

  /// The relation field called [name], or null.
  RelationMeta? relation(String name) {
    for (final relation in relations) {
      if (relation.name == name) return relation;
    }
    return null;
  }

  /// Every set of fields that identifies one row: the primary key first,
  /// then each unique constraint.
  List<List<String>> get uniqueKeys => [
        if (primaryKey.isNotEmpty) primaryKey,
        ...uniques,
      ];
}

/// One value of an enum.
final class EnumValueMeta {
  const EnumValueMeta({required this.name, String? dbName})
      : dbName = dbName ?? name;

  /// Value name in the schema; this is what queries and rows use.
  final String name;

  /// Label stored in the database.
  final String dbName;
}

/// A database enum.
final class EnumMeta {
  const EnumMeta({
    required this.name,
    String? dbName,
    this.schema,
    required this.values,
  }) : dbName = dbName ?? name;

  /// Enum name in the schema.
  final String name;

  /// Name of the enum type in the database.
  final String dbName;

  /// Database schema from `@@schema`, or null.
  final String? schema;

  final List<EnumValueMeta> values;
}

/// A whole schema: models and enums.
final class SchemaMeta {
  const SchemaMeta({required this.models, this.enums = const []});

  final List<ModelMeta> models;
  final List<EnumMeta> enums;

  /// The model called [name], or null.
  ModelMeta? model(String name) {
    for (final model in models) {
      if (model.name == name) return model;
    }
    return null;
  }

  /// The enum called [name], or null.
  EnumMeta? enumMeta(String name) {
    for (final definition in enums) {
      if (definition.name == name) return definition;
    }
    return null;
  }
}
