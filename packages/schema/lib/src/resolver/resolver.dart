/// Turns syntax trees into a [ResolvedSchema].
library;

import 'package:pfc_schema/src/ast/ast.dart';
import 'package:pfc_schema/src/diagnostics/diagnostic.dart';
import 'package:pfc_schema/src/resolver/arguments.dart';
import 'package:pfc_schema/src/resolver/defaults.dart';
import 'package:pfc_schema/src/resolver/drafts.dart';
import 'package:pfc_schema/src/resolver/native_types.dart';
import 'package:pfc_schema/src/resolver/relations.dart';
import 'package:pfc_schema/src/schema/field.dart';
import 'package:pfc_schema/src/schema/model.dart';
import 'package:pfc_schema/src/schema/native_type.dart';
import 'package:pfc_schema/src/schema/relation.dart';
import 'package:pfc_schema/src/schema/schema.dart';
import 'package:pfc_schema/src/source/source.dart';

/// A resolved schema together with everything reported while resolving it.
final class ResolveResult {
  ResolveResult({required this.schema, required List<Diagnostic> diagnostics})
      : diagnostics = List.unmodifiable(diagnostics);

  /// The resolved schema. When [hasErrors] is true it is a best-effort
  /// result: declarations that could not be resolved are left out.
  final ResolvedSchema schema;

  final List<Diagnostic> diagnostics;

  bool get hasErrors => diagnostics.any((d) => d.isError);
}

/// Resolves and validates one schema, which may be spread over several files.
///
/// Resolution runs in passes: collect the declared names; read the
/// configuration blocks and enums; read every model's fields, keys and
/// indexes; pair relation fields into relations; then check the rules that
/// need the whole picture (for example that every model can be addressed by
/// some unique key).
final class SchemaResolver {
  SchemaResolver._(this._asts, this._earlierDiagnostics);

  final List<SchemaAst> _asts;

  /// Problems found before resolution (lexing and parsing).
  final List<Diagnostic> _earlierDiagnostics;
  final DiagnosticSink _diagnostics = DiagnosticSink();

  /// Models, views, composite types and enums share one namespace.
  final Map<String, Declaration> _types = {};

  final List<Datasource> _datasources = [];
  final List<GeneratorConfig> _generators = [];
  final List<EnumDefinition> _enums = [];
  final Map<String, EnumDefinition> _enumsByName = {};
  final List<ModelDraft> _models = [];
  final Map<String, ModelDraft> _modelsByName = {};
  final List<CompositeType> _compositeTypes = [];

  static final RegExp _validName = RegExp(r'^[A-Za-z][A-Za-z0-9_]*$');

  /// Resolve the declarations of [asts] as one schema.
  ///
  /// [parseDiagnostics] are the problems found while parsing [asts]. They
  /// are not repeated in the result; they are used to avoid follow-on
  /// errors, such as "this model has no unique key" for a model whose key
  /// field could not be parsed.
  static ResolveResult resolve(
    List<SchemaAst> asts, {
    List<Diagnostic> parseDiagnostics = const [],
  }) =>
      SchemaResolver._(asts, parseDiagnostics)._run();

  ResolveResult _run() {
    _collectTypeNames();
    _resolveConfigBlocks();
    _resolveEnums();

    for (final declaration in _declarations<ModelDeclaration>()) {
      if (!identical(_types[declaration.name.name], declaration)) continue;
      if (declaration.keyword == ModelKeyword.type) {
        _compositeTypes.add(_resolveCompositeType(declaration));
      } else {
        final draft = _resolveModel(declaration);
        _models.add(draft);
        _modelsByName[draft.name] = draft;
      }
    }

    final relations = RelationResolver(
      models: _models,
      modelsByName: _modelsByName,
      diagnostics: _diagnostics,
    ).resolve();

    final models = [for (final draft in _models) _buildModel(draft)];
    _checkUniqueCriteria(models);

    return ResolveResult(
      schema: ResolvedSchema(
        datasources: _datasources,
        generators: _generators,
        models: models,
        enums: _enums,
        compositeTypes: _compositeTypes,
        relations: relations,
      ),
      diagnostics: _diagnostics.diagnostics,
    );
  }

  Iterable<T> _declarations<T extends Declaration>() sync* {
    for (final ast in _asts) {
      yield* ast.declarations.whereType<T>();
    }
  }

  // ---------------------------------------------------------------------
  // Pass 1: names
  // ---------------------------------------------------------------------

  void _collectTypeNames() {
    for (final ast in _asts) {
      for (final declaration in ast.declarations) {
        if (declaration is ConfigBlock) continue;
        final name = declaration.name;
        _checkName(name, _kindOf(declaration));
        final existing = _types[name.name];
        if (existing != null) {
          _diagnostics.error(
            DiagnosticCode.duplicateDeclaration,
            'The ${_kindOf(declaration)} "${name.name}" cannot be defined '
            'because a ${_kindOf(existing)} with that name already exists '
            '(${existing.name.span.display}).',
            name.span,
          );
          continue;
        }
        if (ScalarType.fromPrismaName(name.name) != null ||
            name.name == 'Unsupported') {
          _diagnostics.error(
            DiagnosticCode.invalidName,
            '"${name.name}" is the name of a built-in type and cannot be '
            'used for a ${_kindOf(declaration)}.',
            name.span,
          );
          continue;
        }
        _types[name.name] = declaration;
      }
    }
  }

  static String _kindOf(Declaration declaration) => switch (declaration) {
        ModelDeclaration(keyword: ModelKeyword.view) => 'view',
        ModelDeclaration(keyword: ModelKeyword.type) => 'composite type',
        ModelDeclaration() => 'model',
        EnumDeclaration() => 'enum',
        ConfigBlock(keyword: ConfigKeyword.datasource) => 'datasource',
        ConfigBlock() => 'generator',
      };

  void _checkName(Identifier name, String what) {
    if (_validName.hasMatch(name.name)) return;
    _diagnostics.error(
      DiagnosticCode.invalidName,
      'The name of a $what must start with a letter and contain only '
      'letters, digits and underscores; "${name.name}" does not.',
      name.span,
    );
  }

  // ---------------------------------------------------------------------
  // Pass 2: configuration blocks
  // ---------------------------------------------------------------------

  void _resolveConfigBlocks() {
    final seen = <String, ConfigBlock>{};
    for (final block in _declarations<ConfigBlock>()) {
      final key = '${block.keyword.name} ${block.name.name}';
      final existing = seen[key];
      if (existing != null) {
        _diagnostics.error(
          DiagnosticCode.duplicateDeclaration,
          'The ${block.keyword.name} "${block.name.name}" is already '
          'defined (${existing.name.span.display}).',
          block.name.span,
        );
        continue;
      }
      seen[key] = block;

      final properties = <String, ConfigValue>{};
      for (final property in block.properties) {
        if (properties.containsKey(property.name.name)) {
          _diagnostics.error(
            DiagnosticCode.duplicateField,
            'Key "${property.name.name}" is already defined in '
            '${block.keyword.name} "${block.name.name}".',
            property.name.span,
          );
          continue;
        }
        properties[property.name.name] = _configValue(property.value);
      }

      if (block.keyword == ConfigKeyword.datasource) {
        _addDatasource(block, properties);
      } else {
        _addGenerator(block, properties);
      }
    }
  }

  ConfigValue _configValue(Expression expression) {
    switch (expression) {
      case StringLiteral(:final value):
        return ConfigString(value, expression.span);
      case ArrayExpression(:final elements):
        return ConfigList(
          [for (final element in elements) _configValue(element)],
          expression.span,
        );
      case FunctionCall(name: 'env'):
        final argument = expression.firstPositional?.value;
        if (expression.arguments.length == 1 && argument is StringLiteral) {
          return ConfigEnv(argument.value, expression.span);
        }
        _diagnostics.error(
          DiagnosticCode.invalidConfigValue,
          'env(...) takes exactly one string: the name of the environment '
          'variable, for example env("DATABASE_URL").',
          expression.span,
        );
        return ConfigRaw(expression.span.text, expression.span);
      default:
        return ConfigRaw(expression.span.text, expression.span);
    }
  }

  void _addDatasource(ConfigBlock block, Map<String, ConfigValue> properties) {
    if (_datasources.isNotEmpty) {
      _diagnostics.error(
        DiagnosticCode.duplicateDatasource,
        'A schema can have only one datasource; "${_datasources.first.name}" '
        'is already defined (${_datasources.first.span.display}).',
        block.name.span,
      );
      return;
    }

    final providerValue = properties['provider'];
    String provider = '';
    if (providerValue is ConfigString) {
      provider = providerValue.value;
    } else {
      _diagnostics.error(
        DiagnosticCode.missingProvider,
        providerValue == null
            ? 'Datasource "${block.name.name}" has no provider. Add a line '
                'such as provider = "postgresql".'
            : 'The provider of datasource "${block.name.name}" must be a '
                'string, for example "postgresql".',
        providerValue?.span ?? block.name.span,
      );
    }

    final schemas = properties['schemas'];
    final relationMode = properties['relationMode'];
    _datasources.add(Datasource(
      name: block.name.name,
      provider: provider,
      url: properties['url'],
      directUrl: properties['directUrl'],
      relationMode: relationMode is ConfigString ? relationMode.value : null,
      schemas: schemas is ConfigList ? schemas.strings : const [],
      properties: properties,
      span: block.span,
    ));
  }

  void _addGenerator(ConfigBlock block, Map<String, ConfigValue> properties) {
    final provider = properties['provider'];
    if (provider == null) {
      _diagnostics.error(
        DiagnosticCode.missingProvider,
        'Generator "${block.name.name}" has no provider.',
        block.name.span,
      );
    }
    final previewFeatures = properties['previewFeatures'];
    _generators.add(GeneratorConfig(
      name: block.name.name,
      provider: provider is ConfigString ? provider.value : null,
      output: properties['output'],
      previewFeatures:
          previewFeatures is ConfigList ? previewFeatures.strings : const [],
      properties: properties,
      span: block.span,
    ));
  }

  // ---------------------------------------------------------------------
  // Pass 3: enums
  // ---------------------------------------------------------------------

  void _resolveEnums() {
    for (final declaration in _declarations<EnumDeclaration>()) {
      if (!identical(_types[declaration.name.name], declaration)) continue;
      final resolved = _resolveEnum(declaration);
      _enums.add(resolved);
      _enumsByName[resolved.name] = resolved;
    }
  }

  EnumDefinition _resolveEnum(EnumDeclaration declaration) {
    final values = <EnumValue>[];
    final seen = <String>{};
    for (final value in declaration.values) {
      _checkName(value.name, 'enum value');
      if (!seen.add(value.name.name)) {
        _diagnostics.error(
          DiagnosticCode.duplicateEnumValue,
          'Value "${value.name.name}" is already defined in enum '
          '"${declaration.name.name}".',
          value.name.span,
        );
        continue;
      }
      String? dbName;
      final attributes = _uniqueAttributes(value.attributes);
      for (final attribute in attributes) {
        if (attribute.name == 'map') {
          dbName = _mapName(attribute);
        } else {
          _unknownAttribute(attribute, 'an enum value');
        }
      }
      values.add(EnumValue(
        name: value.name.name,
        dbName: dbName,
        documentation: value.documentation,
        span: value.span,
      ));
    }

    if (declaration.values.isEmpty) {
      _diagnostics.error(
        DiagnosticCode.emptyEnum,
        'Enum "${declaration.name.name}" has no values. An enum needs at '
        'least one.',
        declaration.name.span,
      );
    }

    String? dbName;
    String? schemaName;
    for (final attribute in _uniqueAttributes(declaration.attributes)) {
      switch (attribute.name) {
        case 'map':
          dbName = _mapName(attribute);
        case 'schema':
          schemaName = _mapName(attribute);
        default:
          _unknownAttribute(attribute, 'an enum');
      }
    }

    return EnumDefinition(
      name: declaration.name.name,
      dbName: dbName,
      schemaName: schemaName,
      documentation: declaration.documentation,
      values: values,
      span: declaration.span,
    );
  }

  // ---------------------------------------------------------------------
  // Pass 4: models, views and composite types
  // ---------------------------------------------------------------------

  ModelDraft _resolveModel(ModelDeclaration declaration) {
    final draft = ModelDraft(declaration);
    final isView = declaration.keyword == ModelKeyword.view;

    final seen = <String>{};
    for (final field in declaration.fields) {
      _checkName(field.name, 'field');
      if (!seen.add(field.name.name)) {
        _diagnostics.error(
          DiagnosticCode.duplicateField,
          'Field "${field.name.name}" is already defined on '
          '${isView ? 'view' : 'model'} "${draft.name}".',
          field.name.span,
        );
        continue;
      }
      _resolveField(draft, field);
    }

    _resolveBlockAttributes(draft);
    return draft;
  }

  CompositeType _resolveCompositeType(ModelDeclaration declaration) {
    final draft = ModelDraft(declaration);
    final seen = <String>{};
    for (final field in declaration.fields) {
      _checkName(field.name, 'field');
      if (!seen.add(field.name.name)) {
        _diagnostics.error(
          DiagnosticCode.duplicateField,
          'Field "${field.name.name}" is already defined on composite type '
          '"${draft.name}".',
          field.name.span,
        );
        continue;
      }
      _resolveField(draft, field, inCompositeType: true);
    }
    for (final attribute in declaration.attributes) {
      _diagnostics.error(
        DiagnosticCode.attributeNotAllowed,
        'Composite types cannot have block attributes; '
        '@@${attribute.name} is not allowed here.',
        attribute.span,
      );
    }
    return CompositeType(
      name: draft.name,
      documentation: declaration.documentation,
      fields: [
        for (final field in declaration.fields)
          if (draft.stored[field.name.name] case final stored?
              when identical(stored.declaration, field))
            _buildStoredField(draft, stored),
      ],
      span: declaration.span,
    );
  }

  void _resolveField(
    ModelDraft draft,
    FieldDeclaration field, {
    bool inCompositeType = false,
  }) {
    final type = field.type;
    final typeName = type.name.name;

    if (type.isUnsupported) {
      final stored = StoredFieldDraft(field, FieldKind.unsupported)
        ..databaseType = type.unsupported;
      draft.stored[field.name.name] = stored;
      _resolveStoredAttributes(draft, stored, inCompositeType: inCompositeType);
      return;
    }

    final scalar = ScalarType.fromPrismaName(typeName);
    if (scalar != null) {
      final stored = StoredFieldDraft(field, FieldKind.scalar)..scalar = scalar;
      draft.stored[field.name.name] = stored;
      _resolveStoredAttributes(draft, stored, inCompositeType: inCompositeType);
      return;
    }

    final target = _types[typeName];
    switch (target) {
      case EnumDeclaration():
        final stored = StoredFieldDraft(field, FieldKind.enumeration);
        draft.stored[field.name.name] = stored;
        _resolveStoredAttributes(draft, stored,
            inCompositeType: inCompositeType);
      case ModelDeclaration(keyword: ModelKeyword.type):
        final stored = StoredFieldDraft(field, FieldKind.composite);
        draft.stored[field.name.name] = stored;
        _resolveStoredAttributes(draft, stored,
            inCompositeType: inCompositeType);
      case ModelDeclaration():
        if (inCompositeType) {
          _diagnostics.error(
            DiagnosticCode.invalidRelation,
            'Field "${field.name.name}" of composite type "${draft.name}" '
            'refers to model "$typeName". Composite types cannot have '
            'relations.',
            type.span,
          );
          return;
        }
        draft.relations.add(_resolveRelationAttributes(draft, field));
      default:
        _diagnostics.error(
          DiagnosticCode.unknownType,
          'Type "$typeName" of field "${field.name.name}" is neither a '
          'built-in type nor a model, view, composite type or enum of this '
          'schema.${_didYouMean(typeName)}',
          type.span,
        );
    }
  }

  String _didYouMean(String typeName) {
    final lower = typeName.toLowerCase();
    for (final scalar in ScalarType.values) {
      if (scalar.prismaName.toLowerCase() == lower) {
        return ' Did you mean "${scalar.prismaName}"?';
      }
    }
    for (final name in _types.keys) {
      if (name.toLowerCase() == lower) return ' Did you mean "$name"?';
    }
    return '';
  }

  /// Report repeated attributes and return each attribute once. Block
  /// attributes that may repeat (`@@unique`, `@@index`, `@@fulltext`) are
  /// kept as they are.
  List<Attribute> _uniqueAttributes(List<Attribute> attributes) {
    const repeatable = {'unique', 'index', 'fulltext'};
    final seen = <String>{};
    final result = <Attribute>[];
    for (final attribute in attributes) {
      if (attribute.path.isEmpty) continue; // already reported by the parser
      final isRepeatable =
          attribute.isBlockAttribute && repeatable.contains(attribute.name);
      if (!isRepeatable && !seen.add(attribute.name)) {
        final marker = attribute.isBlockAttribute ? '@@' : '@';
        _diagnostics.error(
          DiagnosticCode.duplicateAttribute,
          'Attribute $marker${attribute.name} is given more than once.',
          attribute.span,
        );
        continue;
      }
      result.add(attribute);
    }
    return result;
  }

  void _unknownAttribute(Attribute attribute, String where) {
    final marker = attribute.isBlockAttribute ? '@@' : '@';
    _diagnostics.error(
      DiagnosticCode.unknownAttribute,
      'Attribute $marker${attribute.name} is not known on $where.',
      attribute.span,
    );
  }

  ArgumentReader _reader(Attribute attribute) => ArgumentReader(
        owner: '${attribute.isBlockAttribute ? '@@' : '@'}${attribute.name}',
        arguments: attribute.arguments,
        span: attribute.span,
        diagnostics: _diagnostics,
      );

  /// The single string argument of `@map` / `@@map` / `@@schema`.
  String? _mapName(Attribute attribute) {
    final reader = _reader(attribute);
    final value = reader.string(
      reader.require('name', positional: true),
      'The name',
    );
    reader.finish();
    return value;
  }

  void _resolveStoredAttributes(
    ModelDraft draft,
    StoredFieldDraft stored, {
    required bool inCompositeType,
  }) {
    final field = stored.declaration;
    for (final attribute in _uniqueAttributes(field.attributes)) {
      switch (attribute.name) {
        case 'id':
          if (inCompositeType) {
            _notInCompositeType(attribute);
            break;
          }
          draft.fieldLevelIds.add(_fieldLevelKey(stored, attribute));
        case 'unique':
          if (inCompositeType) {
            _notInCompositeType(attribute);
            break;
          }
          draft.fieldLevelUniques.add(_fieldLevelKey(stored, attribute));
        case 'default':
          final reader = _reader(attribute);
          final value = reader.require('value', positional: true);
          // `map:` names the default constraint on SQL Server.
          reader.string(reader.take('map'), 'The "map" argument');
          reader.finish();
          if (value != null) {
            stored.defaultValue = DefaultResolver(
              diagnostics: _diagnostics,
              enumsByName: _enumsByName,
            ).resolve(stored, value);
          }
        case 'map':
          stored.dbName = _mapName(attribute);
        case 'updatedAt':
          _noArguments(attribute);
          if (stored.scalar != ScalarType.dateTime ||
              field.type.arity == FieldArity.list) {
            _diagnostics.error(
              DiagnosticCode.attributeNotAllowed,
              '@updatedAt can only be used on a DateTime field; '
              '"${field.name.name}" is ${_describeType(field)}.',
              attribute.span,
            );
          } else {
            stored.isUpdatedAt = true;
          }
        case 'ignore':
          _noArguments(attribute);
          stored.isIgnored = true;
        case 'relation':
          _diagnostics.error(
            DiagnosticCode.attributeNotAllowed,
            '@relation can only be used on a field whose type is a model; '
            '"${field.name.name}" is ${_describeType(field)}.',
            attribute.span,
          );
        case 'shardKey':
          _diagnostics.warning(
            DiagnosticCode.attributeNotAllowed,
            '@shardKey is not modelled by this library and is ignored.',
            attribute.span,
          );
        default:
          if (attribute.path.length == 2) {
            stored.nativeType = _nativeType(stored, attribute);
          } else {
            _unknownAttribute(attribute, 'a field');
          }
      }
    }
  }

  void _notInCompositeType(Attribute attribute) {
    _diagnostics.error(
      DiagnosticCode.attributeNotAllowed,
      '@${attribute.name} is not allowed on a field of a composite type.',
      attribute.span,
    );
  }

  void _noArguments(Attribute attribute) {
    if (attribute.arguments.isEmpty) return;
    _diagnostics.error(
      DiagnosticCode.unknownArgument,
      '@${attribute.name} does not take arguments.',
      attribute.arguments.first.span.to(attribute.arguments.last.span),
    );
  }

  static String _describeType(FieldDeclaration field) {
    final suffix = switch (field.type.arity) {
      FieldArity.list => '[]',
      FieldArity.optional => '?',
      FieldArity.required => '',
    };
    return '${field.type.name.name}$suffix';
  }

  KeyDraft _fieldLevelKey(StoredFieldDraft stored, Attribute attribute) {
    final reader = _reader(attribute);
    final map = reader.string(reader.take('map'), 'The "map" argument');
    final length =
        reader.integer(reader.take('length'), 'The "length" argument');
    final sort = _sortOrder(reader, reader.take('sort'));
    final clustered =
        reader.boolean(reader.take('clustered'), 'The "clustered" argument');
    reader.finish();
    return KeyDraft(
      fields: [
        IndexField(
          name: stored.declaration.name.name,
          sort: sort,
          length: length,
        ),
      ],
      name: null,
      dbName: map,
      clustered: clustered,
      isDefinedOnField: true,
      span: attribute.span,
    );
  }

  IndexSortOrder? _sortOrder(ArgumentReader reader, Expression? value) {
    final name = reader.constant(value, 'The "sort" argument');
    if (name == null) return null;
    final order = IndexSortOrder.fromPrismaName(name);
    if (order == null) {
      _diagnostics.error(
        DiagnosticCode.invalidAttributeArgument,
        'The "sort" argument must be Asc or Desc, not "$name".',
        value!.span,
      );
    }
    return order;
  }

  NativeType? _nativeType(StoredFieldDraft stored, Attribute attribute) {
    final prefix = attribute.path.first.name;
    final typeName = attribute.path.last.name;
    final datasource = _datasources.isEmpty ? null : _datasources.first;

    if (datasource != null && datasource.name != prefix) {
      _diagnostics.error(
        DiagnosticCode.unknownAttribute,
        'The prefix "$prefix" of @${attribute.name} is not the name of the '
        'datasource. Native types are written @${datasource.name}.<Type>.',
        attribute.path.first.span,
      );
      return null;
    }

    final arguments = <String>[];
    for (final argument in attribute.arguments) {
      if (argument.name != null) {
        _diagnostics.error(
          DiagnosticCode.invalidNativeType,
          'Native type arguments are positional; "${argument.name!.name}:" '
          'is not allowed in @${attribute.name}.',
          argument.span,
        );
        continue;
      }
      if (argument.value is InvalidExpression) continue;
      arguments.add(expressionText(argument.value));
    }

    final native = NativeType(
      name: typeName,
      arguments: arguments,
      span: attribute.span,
    );

    final table = nativeTypesFor(datasource?.provider);
    if (table == null) return native;

    final spec = table[typeName];
    if (spec == null) {
      _diagnostics.warning(
        DiagnosticCode.invalidNativeType,
        '"$typeName" is not a ${datasource!.provider} native type known to '
        'this library. It is recorded as written.',
        attribute.path.last.span,
      );
      return native;
    }
    if (stored.kind != FieldKind.scalar || stored.scalar != spec.scalar) {
      _diagnostics.error(
        DiagnosticCode.invalidNativeType,
        'Native type $typeName belongs to ${spec.scalar.prismaName} fields, '
        'but "${stored.declaration.name.name}" is '
        '${_describeType(stored.declaration)}.',
        attribute.span,
      );
      return native;
    }
    if (arguments.length < spec.minArgs || arguments.length > spec.maxArgs) {
      final expected = spec.minArgs == spec.maxArgs
          ? '${spec.maxArgs}'
          : '${spec.minArgs} to ${spec.maxArgs}';
      _diagnostics.error(
        DiagnosticCode.invalidNativeType,
        'Native type $typeName takes $expected argument'
        '${spec.maxArgs == 1 && spec.minArgs == 1 ? '' : 's'}, but '
        '${arguments.length} ${arguments.length == 1 ? 'was' : 'were'} '
        'given.',
        attribute.span,
      );
    }
    return native;
  }

  PendingRelationField _resolveRelationAttributes(
    ModelDraft draft,
    FieldDeclaration field,
  ) {
    final pending = PendingRelationField(
      owner: draft,
      declaration: field,
      target: field.type.name.name,
    );

    for (final attribute in _uniqueAttributes(field.attributes)) {
      switch (attribute.name) {
        case 'relation':
          pending.attribute = attribute;
          final reader = _reader(attribute);
          pending.name = reader.string(
            reader.take('name', positional: true),
            'The relation name',
          );
          if (pending.name != null && pending.name!.isEmpty) {
            _diagnostics.error(
              DiagnosticCode.invalidAttributeArgument,
              'A relation name cannot be empty.',
              attribute.span,
            );
            pending.name = null;
          }
          pending.fields =
              reader.fieldList(reader.take('fields'), 'The "fields" argument');
          pending.references = reader.fieldList(
              reader.take('references'), 'The "references" argument');
          pending.onDelete = _referentialAction(reader, 'onDelete');
          pending.onUpdate = _referentialAction(reader, 'onUpdate');
          pending.constraintName =
              reader.string(reader.take('map'), 'The "map" argument');
          reader.finish();
        case 'ignore':
          _noArguments(attribute);
          pending.isIgnored = true;
        case 'id' || 'unique' || 'default' || 'map' || 'updatedAt':
          _diagnostics.error(
            DiagnosticCode.attributeNotAllowed,
            '@${attribute.name} cannot be used on relation field '
            '"${field.name.name}": a relation field is not stored in a '
            'column. Put it on the scalar field that holds the key.',
            attribute.span,
          );
        default:
          if (attribute.path.length == 2) {
            _diagnostics.error(
              DiagnosticCode.attributeNotAllowed,
              'Native type @${attribute.name} cannot be used on relation '
              'field "${field.name.name}".',
              attribute.span,
            );
          } else {
            _unknownAttribute(attribute, 'a relation field');
          }
      }
    }
    return pending;
  }

  ReferentialAction? _referentialAction(ArgumentReader reader, String name) {
    final value = reader.take(name);
    final text = reader.constant(value, 'The "$name" argument');
    if (text == null) return null;
    final action = ReferentialAction.fromPrismaName(text);
    if (action == null) {
      _diagnostics.error(
        DiagnosticCode.unknownReferentialAction,
        '"$text" is not a referential action. Use one of: '
        '${ReferentialAction.values.map((a) => a.prismaName).join(', ')}.',
        value!.span,
      );
    }
    return action;
  }

  void _resolveBlockAttributes(ModelDraft draft) {
    final declaration = draft.declaration;
    for (final attribute in _uniqueAttributes(declaration.attributes)) {
      switch (attribute.name) {
        case 'map':
          draft.dbName = _mapName(attribute);
        case 'schema':
          draft.schemaName = _mapName(attribute);
        case 'ignore':
          _noArguments(attribute);
          draft.isIgnored = true;
        case 'id':
          final key = _blockKey(draft, attribute, allowName: true);
          if (key != null) draft.blockIds.add(key);
        case 'unique':
          final key = _blockKey(draft, attribute, allowName: true);
          if (key != null) draft.blockUniques.add(key);
        case 'index':
          final index = _blockIndex(draft, attribute, isFulltext: false);
          if (index != null) draft.indexes.add(index);
        case 'fulltext':
          final index = _blockIndex(draft, attribute, isFulltext: true);
          if (index != null) draft.indexes.add(index);
        case 'shardKey':
          _diagnostics.warning(
            DiagnosticCode.attributeNotAllowed,
            '@@shardKey is not modelled by this library and is ignored.',
            attribute.span,
          );
        default:
          _unknownAttribute(attribute,
              declaration.keyword == ModelKeyword.view ? 'a view' : 'a model');
      }
    }

    // Decide the primary key: one `@id` field or one `@@id`.
    final ids = [...draft.fieldLevelIds, ...draft.blockIds];
    if (ids.length > 1) {
      for (final extra in ids.skip(1)) {
        _diagnostics.error(
          DiagnosticCode.multipleIds,
          '${_what(draft)} "${draft.name}" has more than one primary key. '
          'Use @id on one field, or one @@id([...]) for a compound key.',
          extra.span,
        );
      }
    }
    if (ids.isNotEmpty) draft.primaryKey = ids.first;
  }

  static String _what(ModelDraft draft) =>
      draft.declaration.keyword == ModelKeyword.view ? 'View' : 'Model';

  KeyDraft? _blockKey(
    ModelDraft draft,
    Attribute attribute, {
    required bool allowName,
  }) {
    final reader = _reader(attribute);
    final fields = _keyFields(
      draft,
      reader,
      reader.require('fields', positional: true),
    );
    final name = allowName
        ? reader.string(reader.take('name'), 'The "name" argument')
        : null;
    final map = reader.string(reader.take('map'), 'The "map" argument');
    final clustered =
        reader.boolean(reader.take('clustered'), 'The "clustered" argument');
    reader.finish();
    if (fields == null) return null;
    return KeyDraft(
      fields: fields,
      name: name,
      dbName: map,
      clustered: clustered,
      isDefinedOnField: false,
      span: attribute.span,
    );
  }

  Index? _blockIndex(
    ModelDraft draft,
    Attribute attribute, {
    required bool isFulltext,
  }) {
    final reader = _reader(attribute);
    final fields = _keyFields(
      draft,
      reader,
      reader.require('fields', positional: true),
    );
    final name = reader.string(reader.take('name'), 'The "name" argument');
    final map = reader.string(reader.take('map'), 'The "map" argument');
    String? algorithm;
    bool? clustered;
    if (!isFulltext) {
      algorithm = reader.constant(reader.take('type'), 'The "type" argument');
      clustered =
          reader.boolean(reader.take('clustered'), 'The "clustered" argument');
      // Partial indexes: the predicate is kept out of the resolved model for
      // now, but the argument is part of the language.
      reader.take('where');
    }
    reader.finish();
    if (fields == null) return null;
    return Index(
      fields: fields,
      name: name,
      dbName: map,
      algorithm: algorithm,
      clustered: clustered,
      isFulltext: isFulltext,
      span: attribute.span,
    );
  }

  /// Read the field list of `@@id` / `@@unique` / `@@index`, checking that
  /// each entry is a column-backed field of the model.
  List<IndexField>? _keyFields(
    ModelDraft draft,
    ArgumentReader reader,
    Expression? value,
  ) {
    final references = reader.fieldList(value, 'The field list');
    if (references == null) return null;
    if (references.isEmpty) {
      _diagnostics.error(
        DiagnosticCode.invalidAttributeArgument,
        'The field list of ${reader.owner} is empty.',
        value!.span,
      );
      return null;
    }

    final fields = <IndexField>[];
    var valid = true;
    for (final reference in references) {
      final head = reference.name.split('.').first;
      if (draft.relationNamed(head) != null) {
        _diagnostics.error(
          DiagnosticCode.invalidKeyField,
          '${reader.owner} refers to relation field "$head". Keys and '
          'indexes are made of scalar fields: use the field that holds the '
          'foreign key instead.',
          reference.span,
        );
        valid = false;
        continue;
      }
      if (!draft.stored.containsKey(head)) {
        _diagnostics.error(
          DiagnosticCode.unknownField,
          '${reader.owner} refers to "$head", which is not a field of '
          '"${draft.name}".',
          reference.span,
        );
        valid = false;
        continue;
      }

      IndexSortOrder? sort;
      int? length;
      String? operatorClass;
      final options = reference.options;
      if (options != null) {
        final optionReader = ArgumentReader(
          owner: 'field "${reference.name}" in ${reader.owner}',
          arguments: options.arguments,
          span: options.span,
          diagnostics: _diagnostics,
        );
        sort = _sortOrder(optionReader, optionReader.take('sort'));
        length = optionReader.integer(
            optionReader.take('length'), 'The "length" argument');
        final ops = optionReader.take('ops');
        if (ops != null && ops is! InvalidExpression) {
          operatorClass = switch (ops) {
            Reference(:final name) => name,
            FunctionCall(name: 'raw') => switch (ops.firstPositional?.value) {
                StringLiteral(:final value) => value,
                _ => ops.span.text,
              },
            _ => ops.span.text,
          };
        }
        optionReader.finish();
      }
      fields.add(IndexField(
        name: reference.name,
        sort: sort,
        length: length,
        operatorClass: operatorClass,
      ));
    }
    return valid ? fields : null;
  }

  // ---------------------------------------------------------------------
  // Assembly
  // ---------------------------------------------------------------------

  Model _buildModel(ModelDraft draft) {
    final declaration = draft.declaration;
    final primaryKey = draft.primaryKey;

    final fields = <Field>[];
    for (final field in declaration.fields) {
      final name = field.name.name;
      final stored = draft.stored[name];
      if (stored != null && identical(stored.declaration, field)) {
        fields.add(_buildStoredField(draft, stored));
        continue;
      }
      final pending = draft.relationNamed(name);
      if (pending != null && identical(pending.declaration, field)) {
        final relation = draft.resolvedRelations[name];
        if (relation != null) fields.add(relation);
      }
    }

    return Model(
      name: draft.name,
      kind: declaration.keyword == ModelKeyword.view
          ? ModelKind.view
          : ModelKind.model,
      dbName: draft.dbName,
      schemaName: draft.schemaName,
      isIgnored: draft.isIgnored,
      documentation: declaration.documentation,
      fields: fields,
      primaryKey: primaryKey == null
          ? null
          : PrimaryKey(
              fields: primaryKey.fields,
              name: primaryKey.name,
              dbName: primaryKey.dbName,
              clustered: primaryKey.clustered,
              isDefinedOnField: primaryKey.isDefinedOnField,
              span: primaryKey.span,
            ),
      uniques: [
        for (final key in [...draft.fieldLevelUniques, ...draft.blockUniques])
          UniqueConstraint(
            fields: key.fields,
            name: key.name,
            dbName: key.dbName,
            clustered: key.clustered,
            isDefinedOnField: key.isDefinedOnField,
            span: key.span,
          ),
      ],
      indexes: draft.indexes,
      span: declaration.span,
    );
  }

  StoredField _buildStoredField(ModelDraft draft, StoredFieldDraft stored) {
    final field = stored.declaration;
    final name = field.name.name;
    final primaryKey = draft.primaryKey;
    final isId = primaryKey != null &&
        primaryKey.fields.length == 1 &&
        primaryKey.fields.single.name == name;
    final isUnique = [...draft.fieldLevelUniques, ...draft.blockUniques]
        .any((key) => key.fields.length == 1 && key.fields.single.name == name);

    switch (stored.kind) {
      case FieldKind.scalar:
        return ScalarField(
          name: name,
          arity: field.type.arity,
          isIgnored: stored.isIgnored,
          documentation: field.documentation,
          span: field.span,
          dbName: stored.dbName,
          defaultValue: stored.defaultValue,
          isId: isId,
          isUnique: isUnique,
          isUpdatedAt: stored.isUpdatedAt,
          nativeType: stored.nativeType,
          type: stored.scalar!,
        );
      case FieldKind.enumeration:
        return EnumField(
          name: name,
          arity: field.type.arity,
          isIgnored: stored.isIgnored,
          documentation: field.documentation,
          span: field.span,
          dbName: stored.dbName,
          defaultValue: stored.defaultValue,
          isId: isId,
          isUnique: isUnique,
          isUpdatedAt: stored.isUpdatedAt,
          nativeType: stored.nativeType,
          enumName: field.type.name.name,
        );
      case FieldKind.composite:
        return CompositeField(
          name: name,
          arity: field.type.arity,
          isIgnored: stored.isIgnored,
          documentation: field.documentation,
          span: field.span,
          dbName: stored.dbName,
          defaultValue: stored.defaultValue,
          isId: isId,
          isUnique: isUnique,
          isUpdatedAt: stored.isUpdatedAt,
          nativeType: stored.nativeType,
          compositeTypeName: field.type.name.name,
        );
      case FieldKind.unsupported:
        return UnsupportedField(
          name: name,
          arity: field.type.arity,
          isIgnored: stored.isIgnored,
          documentation: field.documentation,
          span: field.span,
          dbName: stored.dbName,
          defaultValue: stored.defaultValue,
          isId: isId,
          isUnique: isUnique,
          isUpdatedAt: stored.isUpdatedAt,
          nativeType: stored.nativeType,
          databaseType: stored.databaseType ?? '',
        );
    }
  }

  // ---------------------------------------------------------------------
  // Whole-schema checks
  // ---------------------------------------------------------------------

  /// Every model needs at least one key made only of required fields, or it
  /// cannot be addressed. Views and ignored models are exempt.
  void _checkUniqueCriteria(List<Model> models) {
    for (final model in models) {
      if (model.isView || model.isIgnored) continue;
      // A model that already has an error in its body may be missing its
      // key only because of that error.
      if (_hasErrorInside(model.span)) continue;
      final usable = model.uniqueCriteria.any((criteria) => criteria.every(
            (name) => model.field(name.split('.').first)?.isRequired ?? false,
          ));
      if (usable) continue;
      _diagnostics.error(
        DiagnosticCode.missingUniqueCriteria,
        'Model "${model.name}" has no unique key made only of required '
        'fields. Add @id to a field, an @@id([...]), a @unique or an '
        '@@unique([...]), or mark the model @@ignore.',
        _nameSpan(model.span, model.name),
      );
    }
  }

  bool _hasErrorInside(SourceSpan span) {
    bool inside(Diagnostic diagnostic) =>
        diagnostic.isError &&
        identical(diagnostic.span.file, span.file) &&
        diagnostic.span.start >= span.start &&
        diagnostic.span.start <= span.end;
    return _earlierDiagnostics.any(inside) ||
        _diagnostics.diagnostics.any(inside);
  }

  /// The span of [name] inside a declaration starting at [span] (the name
  /// follows the keyword), falling back to the start of the declaration.
  static SourceSpan _nameSpan(SourceSpan span, String name) {
    final index = span.text.indexOf(name);
    if (index < 0) return SourceSpan(span.file, span.start, span.start + 1);
    return SourceSpan(
        span.file, span.start + index, span.start + index + name.length);
  }
}
