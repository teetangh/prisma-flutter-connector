/// Enums, configuration blocks and the resolved schema as a whole.
library;

import 'package:pfc_schema/src/schema/field.dart';
import 'package:pfc_schema/src/schema/model.dart';
import 'package:pfc_schema/src/schema/relation.dart';
import 'package:pfc_schema/src/source/source.dart';

/// One value of an enum.
final class EnumValue {
  const EnumValue({
    required this.name,
    required this.dbName,
    required this.documentation,
    required this.span,
  });

  /// Name of the value in the schema.
  final String name;

  /// The database label from `@map("...")`, or null when it equals [name].
  final String? dbName;

  final String? documentation;
  final SourceSpan span;

  /// The label stored in the database.
  String get databaseValue => dbName ?? name;

  @override
  String toString() => name;
}

/// An `enum`.
final class EnumDefinition {
  EnumDefinition({
    required this.name,
    required this.dbName,
    required this.schemaName,
    required this.documentation,
    required List<EnumValue> values,
    required this.span,
  }) : values = List.unmodifiable(values);

  /// Name of the enum in the schema.
  final String name;

  /// The database type name from `@@map("...")`, or null when it equals
  /// [name].
  final String? dbName;

  /// The database schema from `@@schema("...")`, or null.
  final String? schemaName;

  final String? documentation;

  /// Values in declaration order.
  final List<EnumValue> values;

  final SourceSpan span;

  /// The name of the enum type in the database.
  String get databaseName => dbName ?? name;

  /// The value called [name] in the schema, or null.
  EnumValue? value(String name) {
    for (final value in values) {
      if (value.name == name) return value;
    }
    return null;
  }

  @override
  String toString() => 'enum $name';
}

/// A value on the right-hand side of a `key = value` configuration line.
sealed class ConfigValue {
  const ConfigValue(this.span);

  final SourceSpan span;
}

/// `"text"`
final class ConfigString extends ConfigValue {
  const ConfigString(this.value, super.span);

  final String value;

  @override
  String toString() => value;
}

/// `env("NAME")`: read from the environment at run time.
final class ConfigEnv extends ConfigValue {
  const ConfigEnv(this.variable, super.span);

  /// Name of the environment variable.
  final String variable;

  @override
  String toString() => 'env("$variable")';
}

/// `["a", "b"]`
final class ConfigList extends ConfigValue {
  ConfigList(List<ConfigValue> values, super.span)
      : values = List.unmodifiable(values);

  final List<ConfigValue> values;

  /// The string elements of the list (other elements are skipped).
  List<String> get strings => [
        for (final value in values)
          if (value is ConfigString) value.value,
      ];

  @override
  String toString() => '$values';
}

/// Anything else (`true`, `5`, a bare name, a function call), kept as
/// written.
final class ConfigRaw extends ConfigValue {
  const ConfigRaw(this.text, super.span);

  final String text;

  @override
  String toString() => text;
}

/// A `datasource` block.
final class Datasource {
  Datasource({
    required this.name,
    required this.provider,
    required this.url,
    required this.directUrl,
    required this.relationMode,
    required List<String> schemas,
    required Map<String, ConfigValue> properties,
    required this.span,
  })  : schemas = List.unmodifiable(schemas),
        properties = Map.unmodifiable(properties);

  /// Name of the block (`db` in `datasource db { ... }`). Also the prefix of
  /// native type attributes (`@db.VarChar`).
  final String name;

  /// `provider`: `postgresql`, `mysql`, `sqlite`, ...
  final String provider;

  /// `url`, or null (Prisma 7 keeps it in `prisma.config.ts`).
  final ConfigValue? url;

  /// `directUrl`, or null.
  final ConfigValue? directUrl;

  /// `relationMode` (`foreignKeys` or `prisma`), or null.
  final String? relationMode;

  /// `schemas = [...]` for multi-schema databases. Empty when not set.
  final List<String> schemas;

  /// Every `key = value` line, by key.
  final Map<String, ConfigValue> properties;

  final SourceSpan span;

  @override
  String toString() => 'datasource $name';
}

/// A `generator` block.
final class GeneratorConfig {
  GeneratorConfig({
    required this.name,
    required this.provider,
    required this.output,
    required List<String> previewFeatures,
    required Map<String, ConfigValue> properties,
    required this.span,
  })  : previewFeatures = List.unmodifiable(previewFeatures),
        properties = Map.unmodifiable(properties);

  final String name;

  /// `provider`, or null when it is not a plain string.
  final String? provider;

  /// `output`, or null.
  final ConfigValue? output;

  /// `previewFeatures = [...]`. Empty when not set.
  final List<String> previewFeatures;

  /// Every `key = value` line, by key.
  final Map<String, ConfigValue> properties;

  final SourceSpan span;

  @override
  String toString() => 'generator $name';
}

/// A schema with every name resolved and every relation paired.
///
/// Instances are immutable. Collections are in declaration order (files in
/// the order given to the loader).
final class ResolvedSchema {
  ResolvedSchema({
    required List<Datasource> datasources,
    required List<GeneratorConfig> generators,
    required List<Model> models,
    required List<EnumDefinition> enums,
    required List<CompositeType> compositeTypes,
    required List<Relation> relations,
  })  : datasources = List.unmodifiable(datasources),
        generators = List.unmodifiable(generators),
        models = List.unmodifiable(models),
        enums = List.unmodifiable(enums),
        compositeTypes = List.unmodifiable(compositeTypes),
        relations = List.unmodifiable(relations),
        _modelsByName = {for (final m in models) m.name: m},
        _enumsByName = {for (final e in enums) e.name: e},
        _compositeTypesByName = {for (final t in compositeTypes) t.name: t},
        _relationsBySide = {
          for (final r in relations) ...{r.a: r, r.b: r},
        };

  final List<Datasource> datasources;
  final List<GeneratorConfig> generators;

  /// Models and views.
  final List<Model> models;

  final List<EnumDefinition> enums;
  final List<CompositeType> compositeTypes;

  /// Every relation once, in the order its first field is declared.
  final List<Relation> relations;

  final Map<String, Model> _modelsByName;
  final Map<String, EnumDefinition> _enumsByName;
  final Map<String, CompositeType> _compositeTypesByName;
  final Map<RelationSide, Relation> _relationsBySide;

  /// The datasource, or null when the schema declares none.
  Datasource? get datasource => datasources.isEmpty ? null : datasources.first;

  /// The model or view called [name], or null.
  Model? model(String name) => _modelsByName[name];

  /// The enum called [name], or null.
  EnumDefinition? enumDefinition(String name) => _enumsByName[name];

  /// The composite type called [name], or null.
  CompositeType? compositeType(String name) => _compositeTypesByName[name];

  /// The relation that [field] on [model] is one side of, or null.
  Relation? relationOf(String model, String field) =>
      _relationsBySide[RelationSide(model: model, field: field)];

  /// The relation of [field], which must be a relation field of [model].
  Relation? relationOfField(Model model, RelationField field) =>
      relationOf(model.name, field.name);

  /// Relations in which [model] takes part, in declaration order.
  Iterable<Relation> relationsOf(String model) =>
      relations.where((r) => r.a.model == model || r.b.model == model);

  /// Implicit many-to-many relations.
  Iterable<Relation> get manyToManyRelations =>
      relations.where((r) => r.isManyToMany);
}
