/// Builds runtime metadata from a resolved schema.
///
/// The generator emits the result as the `const` metadata a generated client
/// carries. It lives here, not in `pfc_runtime`, so that the runtime (and a
/// server using it) does not depend on the schema parser.
library;

import 'package:pfc_runtime/pfc_runtime.dart';
import 'package:pfc_schema/pfc_schema.dart';

/// The runtime metadata for [schema].
///
/// Left out, because the runtime never reads or writes them: models with
/// `@@ignore`, fields with `@ignore`, `Unsupported(...)` fields,
/// composite-type fields, and relations whose other side is missing or
/// ignored.
SchemaMeta buildSchemaMeta(ResolvedSchema schema) {
  bool usable(Model model) => !model.isIgnored;

  return SchemaMeta(
    enums: [
      for (final definition in schema.enums)
        EnumMeta(
          name: definition.name,
          dbName: definition.databaseName,
          schema: definition.schemaName,
          values: [
            for (final value in definition.values)
              EnumValueMeta(name: value.name, dbName: value.databaseValue),
          ],
        ),
    ],
    models: [
      for (final model in schema.models)
        if (usable(model))
          ModelMeta(
            name: model.name,
            table: model.tableName,
            schema: model.schemaName,
            columns: [
              for (final field in model.storedFields)
                if (_isColumn(field)) _column(field),
            ],
            primaryKey: model.primaryKey?.fieldNames ?? const [],
            uniques: [for (final unique in model.uniques) unique.fieldNames],
            relations: [
              for (final field in model.relationFields)
                if (!field.isIgnored)
                  if (_relation(schema, model, field) case final relation?)
                    relation,
            ],
          ),
    ],
  );
}

bool _isColumn(StoredField field) =>
    !field.isIgnored && (field is ScalarField || field is EnumField);

ColumnMeta _column(StoredField field) {
  final defaultValue = field.defaultValue;
  var hasDatabaseDefault = false;
  GeneratedValue? generated;

  if (defaultValue is FunctionDefault) {
    switch (defaultValue.function) {
      case DefaultFunction.cuid:
        generated = (defaultValue.version ?? 1) == 1
            ? GeneratedValue.cuid
            : GeneratedValue.unsupported;
      case DefaultFunction.uuid:
        generated = (defaultValue.version ?? 4) == 4
            ? GeneratedValue.uuidV4
            : GeneratedValue.unsupported;
      case DefaultFunction.nanoid || DefaultFunction.ulid:
        generated = GeneratedValue.unsupported;
      case DefaultFunction.now ||
            DefaultFunction.autoincrement ||
            DefaultFunction.sequence ||
            DefaultFunction.dbgenerated ||
            DefaultFunction.auto:
        hasDatabaseDefault = true;
    }
  } else if (defaultValue != null) {
    // Literal defaults are column defaults in the database.
    hasDatabaseDefault = true;
  }

  return ColumnMeta(
    name: field.name,
    column: field.columnName,
    kind: switch (field) {
      ScalarField(:final type) => switch (type) {
          ScalarType.string => ScalarKind.string,
          ScalarType.boolean => ScalarKind.boolean,
          ScalarType.int => ScalarKind.int,
          ScalarType.bigInt => ScalarKind.bigInt,
          ScalarType.float => ScalarKind.float,
          ScalarType.decimal => ScalarKind.decimal,
          ScalarType.dateTime => ScalarKind.dateTime,
          ScalarType.json => ScalarKind.json,
          ScalarType.bytes => ScalarKind.bytes,
        },
      _ => ScalarKind.enumeration,
    },
    nativeType: field.nativeType?.name,
    isList: field.isList,
    isNullable: field.isOptional,
    enumName: field is EnumField ? field.enumName : null,
    hasDatabaseDefault: hasDatabaseDefault,
    generated: generated,
    isUpdatedAt: field.isUpdatedAt,
  );
}

RelationMeta? _relation(
    ResolvedSchema schema, Model model, RelationField field) {
  final relation = schema.relationOf(model.name, field.name);
  final target = schema.model(field.relatedModel);
  if (relation == null || target == null || target.isIgnored) return null;

  if (relation.isManyToMany) {
    final localKey = model.primaryKey;
    final targetKey = target.primaryKey;
    if (localKey == null ||
        targetKey == null ||
        localKey.isComposite ||
        targetKey.isComposite) {
      return null;
    }
    return RelationMeta(
      name: field.name,
      target: target.name,
      isList: true,
      link: RelationLink.manyToMany,
      localFields: localKey.fieldNames,
      targetFields: targetKey.fieldNames,
      joinTable: relation.joinTable!.name,
      localJoinColumn: relation.joinColumnFor(model.name, field.name),
      targetJoinColumn: relation.inverseJoinColumnFor(model.name, field.name),
    );
  }

  if (relation.foreignKeyFields.isEmpty) return null;
  final ownsKey = field.ownsForeignKey;
  return RelationMeta(
    name: field.name,
    target: target.name,
    isList: field.isList,
    link: ownsKey ? RelationLink.foreignKey : RelationLink.inverse,
    localFields: ownsKey ? relation.foreignKeyFields : relation.references,
    targetFields: ownsKey ? relation.references : relation.foreignKeyFields,
  );
}
