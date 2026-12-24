/// SQL Compiler for Prisma queries.
///
/// This compiles Prisma's JSON protocol queries into SQL statements.
/// This is a simplified Dart-native implementation of Prisma's query compiler.
///
/// For production use, this could be replaced with Prisma's WASM compiler
/// via FFI, but this pure Dart version is easier to debug and works everywhere.
library;

import 'dart:convert';

import 'package:prisma_flutter_connector/src/runtime/adapters/types.dart';
import 'package:prisma_flutter_connector/src/runtime/errors/prisma_exceptions.dart';
import 'package:prisma_flutter_connector/src/runtime/ids/cuid.dart';
import 'package:prisma_flutter_connector/src/runtime/query/json_protocol.dart';
import 'package:prisma_flutter_connector/src/runtime/query/relation_compiler.dart';
import 'package:prisma_flutter_connector/src/runtime/schema/schema_registry.dart';

/// Cached regex pattern for ISO 8601 year validation.
final _yearPattern = RegExp(r'^\d{4}-');

/// Compiles JSON queries to SQL.
class SqlCompiler {
  final String provider;
  final String? schemaName;
  final SchemaRegistry? schema;

  /// Enable strict model name validation.
  ///
  /// When enabled, the compiler will throw an [ArgumentError] if a PascalCase
  /// model name (e.g., 'User') is used but not registered in the SchemaRegistry.
  /// This helps catch common mistakes when using JsonQueryBuilder manually
  /// without Prisma code generation.
  ///
  /// Defaults to `false` for backwards compatibility. Set to `true` to enable
  /// helpful error messages for model name mismatches.
  ///
  /// Example:
  /// ```dart
  /// SqlCompiler.strictModelValidation = true; // Enable globally
  ///
  /// // Or per-instance:
  /// final compiler = SqlCompiler(
  ///   provider: 'postgresql',
  ///   strictModelValidation: true,
  /// );
  /// ```
  static bool strictModelValidation = false;

  /// Instance-level override for strict model validation.
  final bool? _strictModelValidation;

  /// Lazily created relation compiler.
  RelationCompiler? _relationCompiler;

  SqlCompiler({
    required this.provider,
    this.schemaName,
    this.schema,
    bool? strictModelValidation,
  }) : _strictModelValidation = strictModelValidation;

  /// Get or create relation compiler.
  /// Uses startingCounter: 1 since t0 is reserved for the base table.
  RelationCompiler get relationCompiler =>
      _relationCompiler ??= RelationCompiler(
        schema: schema ?? schemaRegistry,
        provider: provider,
        startingCounter: 1,
      );

  /// Resolve a model name to its actual database table name.
  ///
  /// Uses SchemaRegistry if available, otherwise returns the model name as-is.
  /// This handles @@map directives transparently.
  ///
  /// Throws [ArgumentError] with a helpful message if the model appears to be
  /// a PascalCase name but isn't registered in the schema (common mistake when
  /// using JsonQueryBuilder manually without code generation).
  String _resolveTableName(String modelName) {
    final effectiveSchema = schema ?? schemaRegistry;
    final tableName = effectiveSchema.getTableName(modelName);

    if (tableName != null) {
      return tableName;
    }

    // Check if this looks like a PascalCase model name that should be registered
    _validateModelName(modelName, effectiveSchema);

    return modelName;
  }

  /// Resolve a Dart field name to its database column name via the registry.
  ///
  /// Handles field-level @map directives transparently (e.g. Dart field
  /// `status` → column `inspectionStatus`). Falls back to the field name as-is,
  /// so callers that already pass real column names (legacy JsonQueryBuilder
  /// usage) keep working unchanged.
  String _resolveColumnName(String? modelName, String field) {
    if (modelName == null) return field;
    final effectiveSchema = schema ?? schemaRegistry;
    final column =
        effectiveSchema.getModel(modelName)?.fields[field]?.columnName;
    return column ?? field;
  }

  /// Check if strict model validation is enabled (instance or global).
  bool get _isStrictValidationEnabled =>
      _strictModelValidation ?? strictModelValidation;

  /// Validates that a model name is properly registered or is a valid table name.
  ///
  /// When using JsonQueryBuilder without code generation, users often mistakenly
  /// use PascalCase model names (e.g., 'User') instead of the actual PostgreSQL
  /// table names (e.g., 'users'). This method detects this pattern and provides
  /// a helpful error message.
  ///
  /// This validation only runs when [strictModelValidation] is enabled.
  void _validateModelName(String modelName, SchemaRegistry effectiveSchema) {
    // Skip validation if not in strict mode
    if (!_isStrictValidationEnabled) return;

    // If the schema has any registered models, we expect all models to be registered
    final hasRegisteredModels = effectiveSchema.modelNames.isNotEmpty;

    // Check if this looks like a PascalCase Prisma model name
    final isPascalCase = _isPascalCase(modelName);

    if (isPascalCase) {
      final suggestedTableName = _toSnakeCase(modelName);

      if (hasRegisteredModels) {
        // Schema is populated but this model isn't registered
        throw ArgumentError(
          'Model "$modelName" is not registered in SchemaRegistry.\n'
          'Available models: ${effectiveSchema.modelNames.join(", ")}.\n\n'
          'Did you mean to use one of the registered models, or did you forget '
          'to register "$modelName"?',
        );
      } else {
        // Schema is empty - likely using JsonQueryBuilder without code generation
        throw ArgumentError(
          'Model "$modelName" not found in SchemaRegistry (registry is empty).\n\n'
          'When using JsonQueryBuilder without Prisma code generation, you must use '
          'the actual PostgreSQL table name instead of the Prisma model name.\n\n'
          'Try: .model(\'$suggestedTableName\') instead of .model(\'$modelName\')\n\n'
          'Alternatively, run "dart run prisma_flutter_connector:generate" to '
          'populate the SchemaRegistry with model-to-table mappings.',
        );
      }
    }
  }

  /// Check if a string is PascalCase (starts with uppercase, contains lowercase).
  bool _isPascalCase(String s) {
    if (s.isEmpty) return false;
    // Starts with uppercase and contains at least one lowercase letter
    return s[0] == s[0].toUpperCase() &&
        s[0] != s[0].toLowerCase() &&
        s.contains(RegExp(r'[a-z]'));
  }

  /// Convert PascalCase to snake_case.
  ///
  /// Handles acronyms correctly:
  /// - "User" -> "user"
  /// - "URLShortener" -> "url_shortener"
  /// - "HTTPSConnection" -> "https_connection"
  String _toSnakeCase(String input) {
    return input
        // Handle acronyms followed by a word: "URLShortener" -> "URL_Shortener"
        .replaceAllMapped(
            RegExp(r'([A-Z]+)([A-Z][a-z])'), (m) => '${m[1]}_${m[2]}')
        // Handle lowercase followed by uppercase: "myURL" -> "my_URL"
        .replaceAllMapped(RegExp(r'([a-z\d])([A-Z])'), (m) => '${m[1]}_${m[2]}')
        .toLowerCase();
  }

  /// Compile a JSON query to SQL.
  SqlQuery compile(JsonQuery query) {
    _refuseIgnoredArguments(query);
    switch (query.action) {
      case 'findUnique':
      case 'findUniqueOrThrow':
      case 'findFirst':
      case 'findFirstOrThrow':
        return _compileFindQuery(query, single: true);

      case 'findMany':
        return _compileFindQuery(query, single: false);

      case 'create':
        return _compileCreateQuery(query);

      case 'createMany':
        return _compileCreateManyQuery(query);

      case 'createManyAndReturn':
        return _compileCreateManyQuery(query, andReturn: true);

      case 'update':
        return _compileUpdateQuery(query);

      case 'updateMany':
        return _compileUpdateManyQuery(query);

      case 'delete':
        return _compileDeleteQuery(query);

      case 'deleteMany':
        return _compileDeleteManyQuery(query);

      case 'count':
        return _compileCountQuery(query);

      case 'aggregate':
        return _compileAggregateQuery(query);

      case 'groupBy':
        return _compileGroupByQuery(query);

      case 'upsert':
        return _compileUpsertQuery(query);

      default:
        throw UnsupportedError('Action ${query.action} not yet implemented');
    }
  }

  /// Refuse the arguments that select or limit rows on actions that cannot
  /// apply them: a `deleteMany` that ignores `take` deletes every match.
  ///
  /// `orderBy` is accepted on `count`, where it cannot change the result.
  void _refuseIgnoredArguments(JsonQuery query) {
    final isCount = query.action == 'count';
    if (!isCount &&
        !const {'update', 'updateMany', 'delete', 'deleteMany'}
            .contains(query.action)) {
      return;
    }

    final args = query.args.arguments ?? const {};
    final ignored = [
      for (final name in const ['take', 'skip', 'cursor', 'distinct'])
        if (args[name] != null && args[name] != false) '`$name`',
      if (!isCount && args['orderBy'] != null) '`orderBy`',
    ];
    if (ignored.isEmpty) return;
    final advice = isCount
        ? 'Leave it out to count every match, or use findMany and count the '
            'rows it returns.'
        : 'To limit the write, select the rows with findMany first and pass '
            'their keys, for example `{\'id\': {\'in\': ids}}`.';
    throw UnsupportedError(
      '${ignored.join(', ')} is not supported on ${query.modelName}.'
      '${query.action}: the query would run on every row that matches `where`. '
      '$advice',
    );
  }

  /// Whether [action] is a find that must be addressed by a unique key.
  bool _isUniqueFind(String action) =>
      action == 'findUnique' || action == 'findUniqueOrThrow';

  /// Compile a SELECT query (findUnique, findFirst, findMany).
  SqlQuery _compileFindQuery(JsonQuery query, {required bool single}) {
    final args = query.args.arguments ?? {};
    // Use model name as-is (don't convert to snake_case)
    // Prisma schemas can have PascalCase or snake_case table names
    final tableName = _resolveTableName(query.modelName);

    // Check for selectFields (v0.2.5+)
    final selectFieldsList = args['selectFields'] as List<dynamic>?;
    final hasSelectFields =
        selectFieldsList != null && selectFieldsList.isNotEmpty;

    // Check for computed fields (v0.2.6+)
    final computedFields = args['_computed'] as Map<String, dynamic>?;
    final hasComputedFields =
        computedFields != null && computedFields.isNotEmpty;

    // Check for DISTINCT (v0.2.9+)
    final distinctArg = args['distinct'] as bool? ?? false;
    final distinctFields = args['distinctFields'] as List<dynamic>?;

    // Check for include directive (relations)
    final include = _extractInclude(query.args.selection);
    final hasRelations = include != null && include.isNotEmpty;

    // Check if WHERE clause contains relationPath filters (v0.2.9+)
    final where = args['where'] as Map<String, dynamic>?;
    final hasRelationPath = _containsRelationPath(where);

    // Determine if we need a table alias (for computed fields, relations,
    // or relationPath filters which generate JOINs requiring base alias)
    final needsAlias = hasComputedFields || hasRelations || hasRelationPath;
    const baseAlias = 't0';

    // Build SELECT clause and JOIN clauses if relations are included
    String selectClause;
    String joinClauses = '';
    CompiledRelations? compiledRelations;

    if (hasRelations &&
        (schema != null || schemaRegistry.hasModel(query.modelName))) {
      // Use relation compiler for JOINs
      compiledRelations = relationCompiler.compile(
        baseModel: query.modelName,
        baseAlias: baseAlias,
        include: include,
      );

      if (compiledRelations.isNotEmpty) {
        if (hasSelectFields) {
          // Use selectFields with relation support
          selectClause = _buildSelectFieldsWithRelations(
            selectFieldsList.cast<String>(),
            baseAlias,
            compiledRelations,
          );
        } else {
          selectClause = relationCompiler.generateSelectColumns(
            compiledRelations.columnAliases,
          );
        }
        joinClauses = compiledRelations.joinClauses;
      } else {
        // Fall back to simple select
        if (hasSelectFields) {
          selectClause =
              _buildSelectFieldsFromList(selectFieldsList.cast<String>());
        } else {
          final selectFields = _buildSelectFields(query.args.selection);
          selectClause = selectFields.isEmpty ? '*' : selectFields.join(', ');
        }
      }
    } else {
      if (hasRelations) {
        throw ArgumentError(
          'Cannot include "${include.keys.join('", "')}": the model '
          '${query.modelName} is not in the schema registry, so its relations '
          'are unknown.',
        );
      }
      // Simple select without relations
      if (hasSelectFields) {
        if (needsAlias) {
          selectClause = _buildSelectFieldsWithAlias(
            selectFieldsList.cast<String>(),
            baseAlias,
          );
        } else {
          selectClause =
              _buildSelectFieldsFromList(selectFieldsList.cast<String>());
        }
      } else {
        if (needsAlias) {
          selectClause = '"$baseAlias".*';
        } else {
          final selectFields = _buildSelectFields(query.args.selection);
          selectClause = selectFields.isEmpty ? '*' : selectFields.join(', ');
        }
      }
    }

    // Append computed fields to SELECT clause and collect their parameters
    var computedArgs = <dynamic>[];
    var computedTypes = <ArgType>[];
    if (hasComputedFields) {
      final (computedClauses, cArgs, cTypes) = _buildComputedFieldsClauses(
        computedFields,
        baseAlias,
      );
      computedArgs = cArgs;
      computedTypes = cTypes;
      if (computedClauses.isNotEmpty) {
        selectClause = '$selectClause, $computedClauses';
      }
    }

    // Build WHERE clause
    // Determine if pagination + to-many include requires a parent subquery so
    // LIMIT/OFFSET apply to parent rows before 1:N or M:N JOINs multiply rows.
    final take = args['take'] as int?;
    final skip = args['skip'] as int?;
    final cursor = args['cursor'];
    if (cursor != null && cursor is! Map<String, dynamic>) {
      throw ArgumentError(
        '`cursor` must be a map of a unique key, got: ${cursor.runtimeType}.',
      );
    }
    final hasCursor = cursor is Map<String, dynamic> && cursor.isNotEmpty;
    final hasPagination = take != null || skip != null || hasCursor;
    final useParentSubquery = !single &&
        compiledRelations != null &&
        compiledRelations.isNotEmpty &&
        _includeHasToMany(query.modelName, include) &&
        hasPagination;

    final whereBaseAlias = useParentSubquery
        ? (hasRelationPath ? baseAlias : null)
        : (needsAlias ? baseAlias : null);

    // Start param index after computed field params
    // Note: 'where' already extracted above for hasRelationPath check
    final (whereClause, whereArgs, whereTypes) = _buildWhereClause(
      where,
      modelName: query.modelName,
      baseAlias: whereBaseAlias,
      startIndex: computedArgs.length + 1,
    );

    // Cursor pagination (#69): derive a keyset predicate from `cursor` + the
    // orderBy sequence and AND it onto the WHERE clause. Inclusive of the
    // cursor row (use `skip: 1` to exclude it, matching Prisma semantics).
    var effectiveWhere = whereClause;
    var cursorArgs = <dynamic>[];
    var cursorTypes = <ArgType>[];
    if (hasCursor) {
      final (cc, cv, ct) = _buildCursorClause(
        cursor,
        args['orderBy'],
        modelName: query.modelName,
        baseAlias: whereBaseAlias,
        startIndex: computedArgs.length + 1 + whereArgs.length,
      );
      if (cc.isNotEmpty) {
        effectiveWhere =
            effectiveWhere.isEmpty ? cc : '($effectiveWhere) AND ($cc)';
        cursorArgs = cv;
        cursorTypes = ct;
      }
    }

    // findUnique must select by a key: with no predicate it would return an
    // arbitrary row (`SELECT ... LIMIT 1`).
    if (_isUniqueFind(query.action) && effectiveWhere.isEmpty) {
      throw InvalidWhereUniqueException.emptyKey(
        operation: query.action,
        model: query.modelName,
      );
    }

    // Build ORDER BY clause
    // Pass baseAlias when JOINs are present to disambiguate column names
    final orderBy = args['orderBy'];
    final orderByClause = _buildOrderByClause(
      orderBy,
      baseAlias: whereBaseAlias,
      modelName: query.modelName,
    );

    // Construct SQL with optional table alias
    // Build DISTINCT clause (v0.2.9+)
    String distinctClause = '';
    if (distinctArg) {
      if (distinctFields != null && distinctFields.isNotEmpty) {
        // PostgreSQL-specific: DISTINCT ON (field1, field2, ...)
        if (provider == 'postgresql' || provider == 'supabase') {
          final quotedFields = distinctFields
              .map((f) => _quoteIdentifier(f.toString()))
              .join(', ');
          distinctClause = 'DISTINCT ON ($quotedFields) ';
        } else {
          // MySQL/SQLite: Just use DISTINCT (ignore specific fields)
          distinctClause = 'DISTINCT ';
        }
      } else {
        distinctClause = 'DISTINCT ';
      }
    }

    final sql = StringBuffer();
    if (useParentSubquery) {
      final innerSql = StringBuffer(
          'SELECT $distinctClause* FROM ${_quoteIdentifier(tableName)}');
      if (hasRelationPath) {
        innerSql.write(' "$baseAlias"');
      }
      if (effectiveWhere.isNotEmpty) {
        innerSql.write(' WHERE $effectiveWhere');
      }
      if (orderByClause.isNotEmpty) {
        innerSql.write(' ORDER BY $orderByClause');
      }
      if (take != null) {
        innerSql.write(' LIMIT $take');
      }
      if (skip != null) {
        innerSql.write(' OFFSET $skip');
      }

      sql.write(
          'SELECT $selectClause FROM (${innerSql.toString()}) AS "$baseAlias"');
      if (joinClauses.isNotEmpty) {
        sql.write(' $joinClauses');
      }
      final outerOrderByClause = _buildOrderByClause(
        orderBy,
        baseAlias: baseAlias,
        modelName: query.modelName,
      );
      if (outerOrderByClause.isNotEmpty) {
        sql.write(' ORDER BY $outerOrderByClause');
      }
    } else {
      if (needsAlias) {
        sql.write(
            'SELECT $distinctClause$selectClause FROM ${_quoteIdentifier(tableName)} "$baseAlias"');
        if (joinClauses.isNotEmpty) {
          sql.write(' $joinClauses');
        }
      } else {
        sql.write(
            'SELECT $distinctClause$selectClause FROM ${_quoteIdentifier(tableName)}');
      }

      if (effectiveWhere.isNotEmpty) {
        sql.write(' WHERE $effectiveWhere');
      }

      if (orderByClause.isNotEmpty) {
        sql.write(' ORDER BY $orderByClause');
      }

      // `single` (findUnique/findFirst) normally caps at one row — but a to-many
      // include multiplies rows via JOIN, so LIMIT 1 would truncate the child
      // collection. Suppress it then and let the deserializer group + the caller
      // take the first parent. To-one-only includes stay capped.
      final singleWithToMany =
          single && _includeHasToMany(query.modelName, include);
      if (single && !singleWithToMany) {
        sql.write(' LIMIT 1');
      } else if (take != null) {
        sql.write(' LIMIT $take');
      }

      if (skip != null) {
        sql.write(' OFFSET $skip');
      }
    }

    // Combine computed field args (first), WHERE args, then cursor args.
    final allArgs = [...computedArgs, ...whereArgs, ...cursorArgs];
    final allTypes = [...computedTypes, ...whereTypes, ...cursorTypes];

    // Collect computed field names for preservation during relation deserialization
    final computedFieldNamesList =
        hasComputedFields ? computedFields.keys.toList() : <String>[];

    return SqlQuery(
      sql: sql.toString(),
      args: allArgs,
      argTypes: allTypes,
      relationMetadata: compiledRelations,
      computedFieldNames: computedFieldNamesList,
    );
  }

  /// Extract include from selection.
  Map<String, dynamic>? _extractInclude(JsonSelection? selection) {
    if (selection == null || selection.fields == null) return null;

    final include = <String, dynamic>{};

    for (final entry in selection.fields!.entries) {
      final fieldSelection = entry.value;
      // A field is an include if it has nested selection (means it's a relation)
      if (fieldSelection.selection != null) {
        include[entry.key] = {
          if (fieldSelection.arguments != null) ...fieldSelection.arguments!,
          if (fieldSelection.selection!.fields != null)
            'include': _extractInclude(fieldSelection.selection),
        };
        if (include[entry.key] is Map && (include[entry.key] as Map).isEmpty) {
          include[entry.key] = true;
        }
      }
    }

    return include.isEmpty ? null : include;
  }

  /// Fill in `@default(uuid()/cuid()/now())` and `@updatedAt` values not
  /// supplied by the caller. Shared by `create` and `createMany`.
  void _autofillCreateDefaults(Map<String, dynamic> data, ModelSchema? model) {
    if (model == null) return;
    final isPg = provider == 'postgresql' || provider == 'supabase';
    for (final field in model.fields.values) {
      if (data.containsKey(field.name) || data.containsKey(field.columnName)) {
        continue;
      }
      if (field.defaultValue == 'cuid()') {
        // cuid() has no database-side generator: Prisma Client creates the
        // value itself, so do the same on every provider.
        data[field.name] = Cuid.generate();
      } else if (field.defaultValue == 'uuid()') {
        if (isPg) data[field.name] = const _RawSql('gen_random_uuid()');
      } else if (field.defaultValue == 'now()' || field.isUpdatedAt) {
        data[field.name] = isPg
            ? const _RawSql('NOW()')
            : DateTime.now().toUtc().toIso8601String();
      }
    }
  }

  /// Whether an `include` tree contains any to-many relation (which multiplies
  /// JOIN rows). Recurses into nested includes.
  bool _includeHasToMany(String modelName, Map<String, dynamic>? include) {
    if (include == null || include.isEmpty) return false;
    final effectiveSchema = schema ?? schemaRegistry;
    for (final entry in include.entries) {
      if (entry.value == false) continue;
      final relation = effectiveSchema.getRelation(modelName, entry.key);
      if (relation == null) continue;
      if (relation.type == RelationType.oneToMany ||
          relation.type == RelationType.manyToMany) {
        return true;
      }
      // Recurse into nested include on a to-one relation.
      final v = entry.value;
      if (v is Map<String, dynamic> && v['include'] is Map<String, dynamic>) {
        if (_includeHasToMany(
            relation.targetModel, v['include'] as Map<String, dynamic>)) {
          return true;
        }
      }
    }
    return false;
  }

  /// Compile a CREATE query.
  SqlQuery _compileCreateQuery(JsonQuery query) {
    final args = query.args.arguments ?? {};
    final data = args['data'] as Map<String, dynamic>?;

    if (data == null) {
      throw ArgumentError('CREATE requires data');
    }

    // Auto-generate @default(uuid()), @default(cuid()), @default(now()) and
    // @updatedAt values. @updatedAt columns are NOT NULL with no database
    // default — Prisma clients supply the timestamp on every create.
    final effectiveSchema = schema ?? schemaRegistry;
    _autofillCreateDefaults(data, effectiveSchema.getModel(query.modelName));

    final tableName = _resolveTableName(query.modelName);
    final columns = <String>[];
    final placeholders = <String>[];
    final values = <dynamic>[];
    final types = <ArgType>[];

    var paramIndex = 1;
    for (final entry in data.entries) {
      // Resolve @map-ed Dart field names to column names
      columns.add(
          _quoteIdentifier(_resolveColumnName(query.modelName, entry.key)));
      if (entry.value is _RawSql) {
        // Raw SQL expression (e.g., gen_random_uuid(), NOW())
        placeholders.add((entry.value as _RawSql).sql);
      } else {
        placeholders.add(_placeholder(paramIndex++));
        values.add(entry.value);
        types.add(_inferArgType(entry.value));
      }
    }

    final sql = 'INSERT INTO ${_quoteIdentifier(tableName)} '
        '(${columns.join(', ')}) '
        'VALUES (${placeholders.join(', ')})';

    // Add RETURNING clause for PostgreSQL/Supabase
    final sqlWithReturning =
        (provider == 'postgresql' || provider == 'supabase')
            ? '$sql RETURNING *'
            : sql;

    return SqlQuery(
      sql: sqlWithReturning,
      args: values,
      argTypes: types,
    );
  }

  /// Compile a CREATE MANY query.
  ///
  /// [andReturn] appends `RETURNING *` (Postgres/Supabase) for
  /// `createManyAndReturn`. `skipDuplicates: true` emits `ON CONFLICT DO
  /// NOTHING` so pre-existing rows are silently ignored.
  SqlQuery _compileCreateManyQuery(JsonQuery query, {bool andReturn = false}) {
    final args = query.args.arguments ?? {};
    final skipDuplicates = args['skipDuplicates'] == true;

    // Handle both direct list and wrapped {'data': [...]} format
    // The delegate_generator wraps data in {'data': ...}, but sql_compiler
    // expects a direct list
    var dataArg = args['data'];
    if (dataArg is Map && dataArg.containsKey('data')) {
      dataArg = dataArg['data'];
    }
    final dataList = dataArg as List<dynamic>?;

    if (dataList == null || dataList.isEmpty) {
      throw ArgumentError('CREATE MANY requires data array');
    }

    final tableName = _resolveTableName(query.modelName);

    // Autofill @default(uuid()/now())/@updatedAt per row (as `create` does),
    // then emit a uniform column list. Prisma requires uniform-shaped rows.
    final model = (schema ?? schemaRegistry).getModel(query.modelName);
    final rows = dataList
        .map((r) => Map<String, dynamic>.from(r as Map<String, dynamic>))
        .toList();
    for (final r in rows) {
      _autofillCreateDefaults(r, model);
    }

    final fieldOrder = rows.first.keys.toList();
    // Resolve @map-ed Dart field names to column names
    final columns = fieldOrder
        .map((k) => _quoteIdentifier(_resolveColumnName(query.modelName, k)))
        .toList();

    final valueSets = <String>[];
    final values = <dynamic>[];
    final types = <ArgType>[];

    var paramIndex = 1;
    for (final row in rows) {
      final placeholders = <String>[];
      for (final field in fieldOrder) {
        final value = row[field];
        if (value is _RawSql) {
          placeholders.add(value.sql);
        } else {
          placeholders.add(_placeholder(paramIndex++));
          values.add(value);
          types.add(_inferArgType(value));
        }
      }
      valueSets.add('(${placeholders.join(', ')})');
    }

    final isPg = provider == 'postgresql' || provider == 'supabase';
    final sql = StringBuffer('INSERT INTO ${_quoteIdentifier(tableName)} '
        '(${columns.join(', ')}) '
        'VALUES ${valueSets.join(', ')}');
    if (skipDuplicates) sql.write(' ON CONFLICT DO NOTHING');
    if (andReturn && isPg) sql.write(' RETURNING *');

    return SqlQuery(
      sql: sql.toString(),
      args: values,
      argTypes: types,
    );
  }

  /// Compile an UPDATE query.
  SqlQuery _compileUpdateQuery(JsonQuery query) {
    final args = query.args.arguments ?? {};
    final where = args['where'] as Map<String, dynamic>?;
    final data = args['data'] as Map<String, dynamic>?;

    if (data == null) {
      throw ArgumentError('UPDATE requires data');
    }

    final tableName = _resolveTableName(query.modelName);

    // Prisma semantics: @updatedAt columns refresh on every update unless
    // the caller supplied them explicitly.
    final model = (schema ?? schemaRegistry).getModel(query.modelName);
    if (model != null) {
      for (final field in model.fields.values) {
        if (field.isUpdatedAt &&
            !data.containsKey(field.name) &&
            !data.containsKey(field.columnName)) {
          data[field.name] = DateTime.now().toUtc().toIso8601String();
        }
      }
    }

    // Build SET clause
    final setClauses = <String>[];
    final values = <dynamic>[];
    final types = <ArgType>[];
    var paramIndex = 1;

    for (final entry in data.entries) {
      final col =
          _quoteIdentifier(_resolveColumnName(query.modelName, entry.key));

      // Atomic numeric update ops: {increment/decrement/multiply/divide/set: n}.
      final atomic = _atomicUpdateOp(entry.value);
      if (atomic != null) {
        final (op, operand) = atomic;
        if (op == 'set') {
          setClauses.add('$col = ${_placeholder(paramIndex++)}');
        } else {
          const sqlOp = {
            'increment': '+',
            'decrement': '-',
            'multiply': '*',
            'divide': '/',
          };
          setClauses
              .add('$col = $col ${sqlOp[op]} ${_placeholder(paramIndex++)}');
        }
        values.add(operand);
        types.add(_inferArgType(operand));
        continue;
      }

      // Resolve @map-ed Dart field names to column names
      setClauses.add('$col = ${_placeholder(paramIndex++)}');
      values.add(entry.value);
      types.add(_inferArgType(entry.value));
    }

    // Build WHERE clause
    final (whereClause, whereArgs, whereTypes) = _buildWhereClause(
      where,
      startIndex: paramIndex,
      modelName: query.modelName,
    );
    values.addAll(whereArgs);
    types.addAll(whereTypes);

    // A unique-keyed update must never run without a predicate: an empty key
    // would otherwise become a table-wide UPDATE. updateMany may still omit
    // WHERE on purpose.
    if (query.action == 'update' && whereClause.isEmpty) {
      throw InvalidWhereUniqueException.emptyKey(
        operation: 'update',
        model: query.modelName,
      );
    }

    final sql = 'UPDATE ${_quoteIdentifier(tableName)} '
        'SET ${setClauses.join(', ')}'
        '${whereClause.isNotEmpty ? ' WHERE $whereClause' : ''}';

    // Add RETURNING clause for PostgreSQL/Supabase to get updated row
    final sqlWithReturning =
        (provider == 'postgresql' || provider == 'supabase')
            ? '$sql RETURNING *'
            : sql;

    return SqlQuery(
      sql: sqlWithReturning,
      args: values,
      argTypes: types,
    );
  }

  /// Recognize a Prisma atomic numeric update op (`{increment: n}`, etc.).
  /// Returns (operator, operand) or null when the value is a plain assignment.
  (String, dynamic)? _atomicUpdateOp(dynamic value) {
    if (value is! Map<String, dynamic> || value.length != 1) return null;
    const ops = {'increment', 'decrement', 'multiply', 'divide', 'set'};
    final key = value.keys.first;
    if (!ops.contains(key)) return null;
    return (key, value.values.first);
  }

  /// Compile an UPDATE MANY query.
  SqlQuery _compileUpdateManyQuery(JsonQuery query) {
    // Same as UPDATE but without LIMIT
    return _compileUpdateQuery(query);
  }

  /// Compile a DELETE query.
  SqlQuery _compileDeleteQuery(JsonQuery query) {
    final args = query.args.arguments ?? {};
    final where = args['where'] as Map<String, dynamic>?;

    final tableName = _resolveTableName(query.modelName);
    final (whereClause, whereArgs, whereTypes) = _buildWhereClause(
      where,
      modelName: query.modelName,
    );

    // Same guard as update: `delete` needs a key, `deleteMany` does not.
    if (query.action == 'delete' && whereClause.isEmpty) {
      throw InvalidWhereUniqueException.emptyKey(
        operation: 'delete',
        model: query.modelName,
      );
    }

    final sql = 'DELETE FROM ${_quoteIdentifier(tableName)}'
        '${whereClause.isNotEmpty ? ' WHERE $whereClause' : ''}';

    return SqlQuery(
      sql: sql,
      args: whereArgs,
      argTypes: whereTypes,
    );
  }

  /// Compile a DELETE MANY query.
  SqlQuery _compileDeleteManyQuery(JsonQuery query) {
    return _compileDeleteQuery(query);
  }

  /// Compile a COUNT query.
  SqlQuery _compileCountQuery(JsonQuery query) {
    final args = query.args.arguments ?? {};
    final where = args['where'] as Map<String, dynamic>?;

    final tableName = _resolveTableName(query.modelName);
    final (whereClause, whereArgs, whereTypes) = _buildWhereClause(
      where,
      modelName: query.modelName,
    );

    final sql = 'SELECT COUNT(*) FROM ${_quoteIdentifier(tableName)}'
        '${whereClause.isNotEmpty ? ' WHERE $whereClause' : ''}';

    return SqlQuery(
      sql: sql,
      args: whereArgs,
      argTypes: whereTypes,
    );
  }

  /// Compile an AGGREGATE query.
  ///
  /// Supports: _count, _avg, _sum, _min, _max with optional FILTER clause.
  ///
  /// Example (basic):
  /// ```dart
  /// JsonQueryBuilder()
  ///   .model('Product')
  ///   .action(QueryAction.aggregate)
  ///   .aggregation({
  ///     '_count': true,
  ///     '_avg': {'price': true},
  ///     '_sum': {'quantity': true},
  ///     '_min': {'price': true},
  ///     '_max': {'price': true},
  ///   })
  ///   .build();
  /// ```
  ///
  /// Example (with FILTER clause for conditional aggregations):
  /// ```dart
  /// JsonQueryBuilder()
  ///   .model('GrowerReview')
  ///   .action(QueryAction.aggregate)
  ///   .aggregation({
  ///     '_count': true,  // Total count
  ///     '_avg': {'rating': true},
  ///     '_countFiltered': [
  ///       {'alias': 'fiveStar', 'filter': {'rating': 5}},
  ///       {'alias': 'fourStar', 'filter': {'rating': 4}},
  ///       {'alias': 'threeStar', 'filter': {'rating': 3}},
  ///     ],
  ///   })
  ///   .build();
  /// // Generates: SELECT COUNT(*), AVG("rating"),
  /// //   COUNT(*) FILTER (WHERE "rating" = $1) AS "fiveStar",
  /// //   COUNT(*) FILTER (WHERE "rating" = $2) AS "fourStar", ...
  /// ```
  SqlQuery _compileAggregateQuery(JsonQuery query) {
    final args = query.args.arguments ?? {};
    final where = args['where'] as Map<String, dynamic>?;
    final agg = args['_aggregate'] as Map<String, dynamic>? ?? {};

    final tableName = _resolveTableName(query.modelName);
    // Resolve @map-ed Dart field names to DB columns for function args;
    // aliases keep the Dart field name so result keys stay stable.
    String col(Object f) => _resolveColumnName(query.modelName, f.toString());
    final functions = <String>[];
    final filterValues = <dynamic>[];
    final filterTypes = <ArgType>[];

    // Build WHERE clause first to determine parameter offset for FILTER clauses
    final (whereClause, whereArgs, whereTypes) = _buildWhereClause(
      where,
      modelName: query.modelName,
    );

    // FILTER parameters start after WHERE parameters
    var filterParamIndex = whereArgs.length + 1;

    // _count
    if (agg['_count'] == true) {
      functions.add('COUNT(*) AS "_count"');
    } else if (agg['_count'] is Map) {
      // Count specific fields
      final countFields = agg['_count'] as Map<String, dynamic>;
      for (final field in countFields.keys) {
        if (countFields[field] == true) {
          functions.add(
            'COUNT(${_quoteIdentifier(col(field))}) AS "_count_$field"',
          );
        }
      }
    }

    // _countFiltered - COUNT with FILTER clause (PostgreSQL only)
    if (agg['_countFiltered'] is List && _supportsFilterClause()) {
      final countFilters = agg['_countFiltered'] as List<dynamic>;
      for (final filterSpec in countFilters) {
        if (filterSpec is Map<String, dynamic>) {
          final alias = filterSpec['alias'] as String?;
          final filter = filterSpec['filter'] as Map<String, dynamic>?;
          if (alias != null && filter != null) {
            final filterClause = _buildSimpleFilterCondition(
              filter,
              filterParamIndex,
              filterValues,
              filterTypes,
            );
            filterParamIndex = whereArgs.length + filterValues.length + 1;
            functions.add(
              'COUNT(*) FILTER (WHERE $filterClause) AS ${_quoteIdentifier(alias)}',
            );
          }
        }
      }
    }

    // _avg
    if (agg['_avg'] is Map) {
      final avgFields = agg['_avg'] as Map<String, dynamic>;
      for (final field in avgFields.keys) {
        if (avgFields[field] == true) {
          functions
              .add('AVG(${_quoteIdentifier(col(field))}) AS "_avg_$field"');
        }
      }
    }

    // _avgFiltered - AVG with FILTER clause (PostgreSQL only)
    if (agg['_avgFiltered'] is List && _supportsFilterClause()) {
      final avgFilters = agg['_avgFiltered'] as List<dynamic>;
      for (final filterSpec in avgFilters) {
        if (filterSpec is Map<String, dynamic>) {
          final alias = filterSpec['alias'] as String?;
          final field = filterSpec['field'] as String?;
          final filter = filterSpec['filter'] as Map<String, dynamic>?;
          if (alias != null && field != null && filter != null) {
            final filterClause = _buildSimpleFilterCondition(
              filter,
              filterParamIndex,
              filterValues,
              filterTypes,
            );
            filterParamIndex = whereArgs.length + filterValues.length + 1;
            functions.add(
              'AVG(${_quoteIdentifier(col(field))}) FILTER (WHERE $filterClause) AS ${_quoteIdentifier(alias)}',
            );
          }
        }
      }
    }

    // _sum
    if (agg['_sum'] is Map) {
      final sumFields = agg['_sum'] as Map<String, dynamic>;
      for (final field in sumFields.keys) {
        if (sumFields[field] == true) {
          functions
              .add('SUM(${_quoteIdentifier(col(field))}) AS "_sum_$field"');
        }
      }
    }

    // _min
    if (agg['_min'] is Map) {
      final minFields = agg['_min'] as Map<String, dynamic>;
      for (final field in minFields.keys) {
        if (minFields[field] == true) {
          functions
              .add('MIN(${_quoteIdentifier(col(field))}) AS "_min_$field"');
        }
      }
    }

    // _max
    if (agg['_max'] is Map) {
      final maxFields = agg['_max'] as Map<String, dynamic>;
      for (final field in maxFields.keys) {
        if (maxFields[field] == true) {
          functions
              .add('MAX(${_quoteIdentifier(col(field))}) AS "_max_$field"');
        }
      }
    }

    // Default to COUNT(*) if no aggregations specified
    if (functions.isEmpty) {
      functions.add('COUNT(*) AS "_count"');
    }

    // Combine filter values with where values
    final allArgs = [...whereArgs, ...filterValues];
    final allTypes = [...whereTypes, ...filterTypes];

    final sql =
        'SELECT ${functions.join(', ')} FROM ${_quoteIdentifier(tableName)}'
        '${whereClause.isNotEmpty ? ' WHERE $whereClause' : ''}';

    return SqlQuery(
      sql: sql,
      args: allArgs,
      argTypes: allTypes,
    );
  }

  /// Build a simple filter condition for FILTER clause.
  ///
  /// Returns the condition string and adds values/types to the provided lists.
  String _buildSimpleFilterCondition(
    Map<String, dynamic> filter,
    int startParamIndex,
    List<dynamic> values,
    List<ArgType> types,
  ) {
    final conditions = <String>[];
    var paramIndex = startParamIndex;

    for (final entry in filter.entries) {
      final field = entry.key;
      final value = entry.value;
      if (value is Map<String, dynamic> &&
          value.isNotEmpty &&
          value.keys.every(_nullChecks.contains)) {
        for (final MapEntry(key: operator, value: operand) in value.entries) {
          conditions.add(
              _nullCheck(_quoteIdentifier(field), operator, operand, field));
        }
        continue;
      }
      conditions
          .add('${_quoteIdentifier(field)} = ${_placeholder(paramIndex++)}');
      values.add(value);
      types.add(_inferArgType(value));
    }

    return conditions.join(' AND ');
  }

  /// Check if the database provider supports FILTER clause.
  bool _supportsFilterClause() {
    return provider == 'postgresql' || provider == 'supabase';
  }

  /// Compile a GROUP BY query.
  ///
  /// Example:
  /// ```dart
  /// JsonQueryBuilder()
  ///   .model('Order')
  ///   .action(QueryAction.groupBy)
  ///   .groupBy(['status', 'category'])
  ///   .aggregation({
  ///     '_count': true,
  ///     '_sum': {'amount': true},
  ///   })
  ///   .build();
  /// ```
  SqlQuery _compileGroupByQuery(JsonQuery query) {
    final args = query.args.arguments ?? {};
    final where = args['where'] as Map<String, dynamic>?;
    final groupByFields = args['by'] as List<dynamic>? ?? [];
    final agg = args['_aggregate'] as Map<String, dynamic>? ?? {};
    if (args['having'] != null) {
      throw UnsupportedError('`having` is not supported on groupBy.');
    }
    final orderBy = args['orderBy'];

    final tableName = _resolveTableName(query.modelName);

    // Build SELECT clause with group by fields and aggregations
    final selectParts = <String>[];

    // Resolve a Dart field name to its DB column (pass-through for names
    // that are already columns), for @map-ed fields in by/aggregates.
    String col(Object field) =>
        _resolveColumnName(query.modelName, field.toString());

    // Add group by fields to SELECT, aliasing @map-ed columns back to the
    // Dart field name so the result map stays keyed by the field.
    for (final field in groupByFields) {
      final f = field.toString();
      final c = col(f);
      selectParts.add(c == f
          ? _quoteIdentifier(c)
          : '${_quoteIdentifier(c)} AS ${_quoteIdentifier(f)}');
    }

    // Add aggregation functions
    if (agg['_count'] == true) {
      selectParts.add('COUNT(*) AS "_count"');
    }
    if (agg['_avg'] is Map) {
      for (final field in (agg['_avg'] as Map).keys) {
        selectParts
            .add('AVG(${_quoteIdentifier(col(field))}) AS "_avg_$field"');
      }
    }
    if (agg['_sum'] is Map) {
      for (final field in (agg['_sum'] as Map).keys) {
        selectParts
            .add('SUM(${_quoteIdentifier(col(field))}) AS "_sum_$field"');
      }
    }
    if (agg['_min'] is Map) {
      for (final field in (agg['_min'] as Map).keys) {
        selectParts
            .add('MIN(${_quoteIdentifier(col(field))}) AS "_min_$field"');
      }
    }
    if (agg['_max'] is Map) {
      for (final field in (agg['_max'] as Map).keys) {
        selectParts
            .add('MAX(${_quoteIdentifier(col(field))}) AS "_max_$field"');
      }
    }

    final (whereClause, whereArgs, whereTypes) = _buildWhereClause(
      where,
      modelName: query.modelName,
    );

    final sql = StringBuffer(
        'SELECT ${selectParts.join(', ')} FROM ${_quoteIdentifier(tableName)}');

    if (whereClause.isNotEmpty) {
      sql.write(' WHERE $whereClause');
    }

    if (groupByFields.isNotEmpty) {
      sql.write(
          ' GROUP BY ${groupByFields.map((f) => _quoteIdentifier(col(f))).join(', ')}');
    }

    final orderByClause = _buildOrderByClause(
      orderBy,
      modelName: query.modelName,
      resultColumns: {
        if (agg['_count'] == true) '_count',
        for (final op in const ['_avg', '_sum', '_min', '_max'])
          if (agg[op] is Map)
            for (final field in (agg[op] as Map).keys) '${op}_$field',
      },
    );
    if (orderByClause.isNotEmpty) {
      sql.write(' ORDER BY $orderByClause');
    }

    return SqlQuery(
      sql: sql.toString(),
      args: whereArgs,
      argTypes: whereTypes,
    );
  }

  /// Compile an UPSERT query.
  ///
  /// Generates INSERT ... ON CONFLICT DO UPDATE for PostgreSQL/Supabase.
  /// Example:
  /// ```dart
  /// JsonQueryBuilder()
  ///   .model('User')
  ///   .action(QueryAction.upsert)
  ///   .where({'email': 'user@example.com'})
  ///   .data({
  ///     'create': {'email': 'user@example.com', 'name': 'New User'},
  ///     'update': {'name': 'Updated User'},
  ///   })
  ///   .build();
  /// ```
  SqlQuery _compileUpsertQuery(JsonQuery query) {
    final args = query.args.arguments ?? {};
    final where = args['where'] as Map<String, dynamic>? ?? {};
    final data = args['data'] as Map<String, dynamic>? ?? {};
    final createData = Map<String, dynamic>.from(
        data['create'] as Map<String, dynamic>? ?? {});
    final updateData = Map<String, dynamic>.from(
        data['update'] as Map<String, dynamic>? ?? {});

    final tableName = _resolveTableName(query.modelName);

    // Get the conflict key(s) from the where clause
    final conflictKeys = where.keys.toList();
    if (conflictKeys.isEmpty) {
      throw InvalidWhereUniqueException.emptyKey(
        operation: 'upsert',
        model: query.modelName,
      );
    }

    // Autofill @default(uuid()/cuid()/now()) + @updatedAt on the CREATE arm,
    // and refresh @updatedAt on the UPDATE arm — mirroring create/update.
    final pgLike = provider == 'postgresql' || provider == 'supabase';
    final model = (schema ?? schemaRegistry).getModel(query.modelName);
    if (model != null) {
      for (final field in model.fields.values) {
        final present = createData.containsKey(field.name) ||
            createData.containsKey(field.columnName);
        if (!present) {
          if (field.defaultValue == 'cuid()') {
            createData[field.name] = Cuid.generate();
          } else if (field.defaultValue == 'uuid()') {
            if (pgLike) {
              createData[field.name] = const _RawSql('gen_random_uuid()');
            }
          } else if (field.defaultValue == 'now()' || field.isUpdatedAt) {
            createData[field.name] = pgLike
                ? const _RawSql('NOW()')
                : DateTime.now().toUtc().toIso8601String();
          }
        }
        if (field.isUpdatedAt &&
            !updateData.containsKey(field.name) &&
            !updateData.containsKey(field.columnName)) {
          updateData[field.name] = pgLike
              ? const _RawSql('NOW()')
              : DateTime.now().toUtc().toIso8601String();
        }
      }
    }

    // Build INSERT columns and values
    final columns = <String>[];
    final valuePlaceholders = <String>[];
    final values = <dynamic>[];
    final types = <ArgType>[];
    var paramIndex = 1;

    for (final entry in createData.entries) {
      columns.add(
          _quoteIdentifier(_resolveColumnName(query.modelName, entry.key)));
      if (entry.value is _RawSql) {
        valuePlaceholders.add((entry.value as _RawSql).sql);
      } else {
        valuePlaceholders.add(_placeholder(paramIndex++));
        values.add(entry.value);
        types.add(_inferArgType(entry.value));
      }
    }

    // Build UPDATE SET clause
    final updateSetClauses = <String>[];
    for (final entry in updateData.entries) {
      final col =
          _quoteIdentifier(_resolveColumnName(query.modelName, entry.key));
      if (entry.value is _RawSql) {
        updateSetClauses.add('$col = ${(entry.value as _RawSql).sql}');
      } else {
        updateSetClauses.add('$col = ${_placeholder(paramIndex++)}');
        values.add(entry.value);
        types.add(_inferArgType(entry.value));
      }
    }

    // @map-resolved conflict target columns
    final conflictCols =
        conflictKeys.map((k) => _resolveColumnName(query.modelName, k));

    // Generate SQL based on provider
    String sql;
    if (provider == 'postgresql' || provider == 'supabase') {
      // PostgreSQL: INSERT ... ON CONFLICT DO UPDATE
      sql = '''
INSERT INTO ${_quoteIdentifier(tableName)} (${columns.join(', ')})
VALUES (${valuePlaceholders.join(', ')})
ON CONFLICT (${conflictCols.map(_quoteIdentifier).join(", ")})
DO UPDATE SET ${updateSetClauses.join(', ')}
RETURNING *
'''
          .trim();
    } else if (provider == 'mysql') {
      // MySQL: INSERT ... ON DUPLICATE KEY UPDATE
      sql = '''
INSERT INTO ${_quoteIdentifier(tableName)} (${columns.join(', ')})
VALUES (${valuePlaceholders.join(', ')})
ON DUPLICATE KEY UPDATE ${updateSetClauses.join(', ')}
'''
          .trim();
    } else if (provider == 'sqlite') {
      // SQLite: INSERT ... ON CONFLICT DO UPDATE (since SQLite 3.24.0)
      // RETURNING * requires SQLite 3.35.0+ (2021-03-12)
      sql = '''
INSERT INTO ${_quoteIdentifier(tableName)} (${columns.join(', ')})
VALUES (${valuePlaceholders.join(', ')})
ON CONFLICT (${conflictCols.map(_quoteIdentifier).join(", ")})
DO UPDATE SET ${updateSetClauses.join(', ')}
RETURNING *
'''
          .trim();
    } else {
      throw UnsupportedError('Upsert not supported for provider: $provider');
    }

    return SqlQuery(
      sql: sql,
      args: values,
      argTypes: types,
    );
  }

  /// Compile a mutation query with potential relation operations.
  ///
  /// This is used when CREATE or UPDATE queries include `connect` or
  /// `disconnect` operations for many-to-many relations.
  ///
  /// Example:
  /// ```dart
  /// final query = JsonQueryBuilder()
  ///     .model('GreenhouseShift')
  ///     .action(QueryAction.create)
  ///     .data({
  ///       'id': 'shift-123',
  ///       'startsAt': DateTime.now(),
  ///       'users': {
  ///         'connect': [{'id': 'user-1'}, {'id': 'user-2'}],
  ///       },
  ///     })
  ///     .build();
  /// ```
  CompiledMutation compileWithRelations(JsonQuery query) {
    final mainQuery = _compileCleanMainMutation(query);
    // Compile-time parent id (may be null on create-with-@default(uuid)); the
    // atomic executor rebuilds these from the RETURNING row for correctness.
    return CompiledMutation(
      mainQuery: mainQuery,
      relationMutations:
          _buildRelationMutations(query, _compileTimeParentId(query)),
    );
  }

  /// Build the main INSERT/UPDATE with relation-op keys stripped from `data`
  /// (a 1:1 `connect` sets the FK on this row so it stays in the main query).
  SqlQuery _compileCleanMainMutation(JsonQuery query) {
    final args = query.args.arguments ?? {};
    final data = args['data'] as Map<String, dynamic>? ?? {};
    final effectiveSchema = schema ?? schemaRegistry;
    final cleanData = <String, dynamic>{};

    for (final entry in data.entries) {
      final value = entry.value;
      if (_isRelationOp(value)) {
        final relation =
            effectiveSchema.getRelation(query.modelName, entry.key);
        // 1:1/N:1 connect where THIS row owns the FK → set it inline.
        if (relation != null &&
            (relation.type == RelationType.oneToOne ||
                relation.type == RelationType.manyToOne) &&
            (value as Map<String, dynamic>).containsKey('connect')) {
          final connectData = value['connect'] as Map<String, dynamic>;
          // Inject the FK keyed by its Dart field name and drop any
          // user-supplied FK (field or column) so it isn't emitted twice.
          final fkKey = effectiveSchema
                  .getModel(query.modelName)
                  ?.fields
                  .values
                  .where((f) => f.columnName == relation.foreignKey)
                  .map((f) => f.name)
                  .firstOrNull ??
              relation.foreignKey;
          cleanData
            ..remove(fkKey)
            ..remove(relation.foreignKey);
          cleanData[fkKey] = connectData.values.first;
        }
        // A belongsTo `create` (this row owns the FK) requires creating the
        // parent first and inlining its generated id — parent-first ordering
        // the main-first engine can't express. Fail loudly instead of
        // silently dropping the nested data.
        else if (relation != null &&
            relation.type == RelationType.manyToOne &&
            (value as Map<String, dynamic>).containsKey('create')) {
          throw UnsupportedError(
            'Nested `create` on the to-one relation "${entry.key}" of '
            '${query.modelName} is not supported: create the referenced '
            '${relation.targetModel} first and use `connect`.',
          );
        }
        // Other relation ops become separate mutations (not in main query).
      } else {
        cleanData[entry.key] = value;
      }
    }

    final cleanArgs = Map<String, dynamic>.from(args)..['data'] = cleanData;
    return compile(JsonQuery(
      modelName: query.modelName,
      action: query.action,
      args: JsonQueryArgs(arguments: cleanArgs),
    ));
  }

  bool _isRelationOp(dynamic value) =>
      value is Map<String, dynamic> &&
      (value.containsKey('connect') ||
          value.containsKey('disconnect') ||
          value.containsKey('set') ||
          value.containsKey('create'));

  /// Parent PK value known at compile time (from `data` on create or `where`
  /// on update); null when the id is DB-generated on create.
  dynamic _compileTimeParentId(JsonQuery query) {
    final args = query.args.arguments ?? {};
    final data = args['data'] as Map<String, dynamic>? ?? {};
    final effectiveSchema = schema ?? schemaRegistry;
    final parentModel = effectiveSchema.getModel(query.modelName);
    final pkField = parentModel?.primaryKeys.isNotEmpty == true
        ? parentModel!.primaryKeys.first.name
        : 'id';
    if (query.action == 'update') {
      return (args['where'] as Map<String, dynamic>?)?[pkField];
    }
    return data[pkField];
  }

  /// Rebuild relation mutations using the parent id from the main mutation's
  /// RETURNING row — this fixes nested writes on a create whose PK is
  /// DB-generated (`@default(uuid())`), where the id isn't known at compile.
  List<SqlQuery> buildRelationMutationsFromResult(
    JsonQuery query,
    Map<String, dynamic>? resultRow,
  ) {
    final effectiveSchema = schema ?? schemaRegistry;
    final parentModel = effectiveSchema.getModel(query.modelName);
    final pkCol = parentModel?.primaryKeys.isNotEmpty == true
        ? parentModel!.primaryKeys.first.columnName
        : 'id';
    final parentId = resultRow?[pkCol] ?? _compileTimeParentId(query);
    return _buildRelationMutations(query, parentId);
  }

  /// Compile the m2m connect/disconnect and 1:N/1:1 `create` relation
  /// mutations for [query] given the resolved [parentId].
  List<SqlQuery> _buildRelationMutations(JsonQuery query, dynamic parentId) {
    if (parentId == null) return const [];
    final args = query.args.arguments ?? {};
    final data = args['data'] as Map<String, dynamic>? ?? {};
    final effectiveSchema = schema ?? schemaRegistry;
    final mutations = <SqlQuery>[];

    for (final entry in data.entries) {
      final value = entry.value;
      if (!_isRelationOp(value)) continue;
      final relation = effectiveSchema.getRelation(query.modelName, entry.key);
      if (relation == null) continue;
      final v = value as Map<String, dynamic>;

      if (relation.type == RelationType.manyToMany) {
        final parentModel = effectiveSchema.getModel(query.modelName);
        final parentPkField = parentModel?.primaryKeys.isNotEmpty == true
            ? parentModel!.primaryKeys.first
            : null;
        // `set`: replace the full relation — clear all junction rows for the
        // parent, then connect exactly the given targets.
        if (v.containsKey('set')) {
          final clear =
              _compileJunctionClear(relation, parentId, parentPkField);
          if (clear != null) mutations.add(clear);
          mutations.addAll(_compileConnectOperations(
            parentId: parentId,
            parentPkField: parentPkField,
            relation: relation,
            connectItems: _normalizeConnectDisconnect(v['set']),
            effectiveSchema: effectiveSchema,
          ));
        }
        if (v.containsKey('connect')) {
          mutations.addAll(_compileConnectOperations(
            parentId: parentId,
            parentPkField: parentPkField,
            relation: relation,
            connectItems: _normalizeConnectDisconnect(v['connect']),
            effectiveSchema: effectiveSchema,
          ));
        }
        if (v.containsKey('disconnect')) {
          mutations.addAll(_compileDisconnectOperations(
            parentId: parentId,
            parentPkField: parentPkField,
            relation: relation,
            disconnectItems: _normalizeConnectDisconnect(v['disconnect']),
            effectiveSchema: effectiveSchema,
          ));
        }
      } else if (relation.type == RelationType.oneToMany ||
          relation.type == RelationType.oneToOne) {
        if (v.containsKey('set')) {
          throw UnsupportedError(
            'Nested `set` on the ${relation.type.name} relation '
            '"${entry.key}" is only supported for many-to-many relations '
            '(1:N re-parenting is not implemented).',
          );
        }
        // Nested create: child rows carry the FK back to the parent.
        if (v.containsKey('create')) {
          final creates = v['create'];
          final createList = creates is List
              ? List<Map<String, dynamic>>.from(creates)
              : [creates as Map<String, dynamic>];
          final targetModel = effectiveSchema.getModel(relation.targetModel);
          // The relation's foreignKey is a COLUMN name; child data uses Dart
          // FIELD names. Resolve the FK field so we inject exactly one FK entry
          // (keyed by field) and strip any user-supplied value under either the
          // field or column name — otherwise both resolve to the same column
          // and Postgres rejects "column specified more than once".
          final fkField = targetModel?.fields.values
              .where((f) => f.columnName == relation.foreignKey)
              .map((f) => f.name)
              .firstOrNull;
          final fkKey = fkField ?? relation.foreignKey;
          for (final createData in createList) {
            final childData = Map<String, dynamic>.from(createData)
              ..remove(relation.foreignKey)
              ..remove(fkKey);
            childData[fkKey] = parentId;
            if (targetModel != null) {
              for (final field in targetModel.fields.values) {
                if (childData.containsKey(field.name)) continue;
                if (field.defaultValue == 'cuid()') {
                  childData[field.name] = Cuid.generate();
                } else if (field.defaultValue == 'uuid()') {
                  if (provider == 'postgresql' || provider == 'supabase') {
                    childData[field.name] = const _RawSql('gen_random_uuid()');
                  }
                } else if (field.defaultValue == 'now()' || field.isUpdatedAt) {
                  childData[field.name] =
                      (provider == 'postgresql' || provider == 'supabase')
                          ? const _RawSql('NOW()')
                          : DateTime.now().toUtc().toIso8601String();
                }
              }
            }
            mutations.add(compile(JsonQuery(
              modelName: targetModel?.tableName ?? relation.targetModel,
              action: 'create',
              args: JsonQueryArgs(arguments: {'data': childData}),
            )));
          }
        }
      }
    }
    return mutations;
  }

  /// Infer the [ArgType] for a primary-key value in relation mutations.
  ArgType _inferPkArgType(dynamic id, [FieldInfo? pkField]) {
    if (id is int) return ArgType.int64;
    if (id is BigInt) return ArgType.int64;
    if (id is String) return ArgType.string;
    if (pkField != null) {
      final t = pkField.type.toLowerCase();
      if (t == 'int' || t == 'integer' || t == 'bigint') {
        return ArgType.int64;
      }
      if (t == 'string' || t == 'uuid') {
        return ArgType.string;
      }
    }
    return _inferArgType(id);
  }

  /// DELETE all junction rows for [parentId] on an m2m relation (the clear
  /// half of a nested `set`). Returns null when the relation lacks junction
  /// metadata.
  SqlQuery? _compileJunctionClear(
    RelationInfo relation,
    dynamic parentId, [
    FieldInfo? parentPkField,
  ]) {
    if (relation.joinTable == null || relation.joinColumn == null) return null;
    return SqlQuery(
      sql: 'DELETE FROM ${_quoteIdentifier(relation.joinTable!)} '
          'WHERE ${_quoteIdentifier(relation.joinColumn!)} = ${_placeholder(1)}',
      args: [parentId],
      argTypes: [_inferPkArgType(parentId, parentPkField)],
    );
  }

  /// Normalize connect/disconnect input to a list of maps.
  ///
  /// Handles both single item and array formats:
  /// - `{'id': 'user-1'}` -> `[{'id': 'user-1'}]`
  /// - `[{'id': 'user-1'}, {'id': 'user-2'}]` -> as-is
  List<Map<String, dynamic>> _normalizeConnectDisconnect(dynamic input) {
    if (input is List) {
      // Use List.from() for type safety - validates all elements immediately
      // instead of cast<>() which is a lazy view that fails at access time
      return List<Map<String, dynamic>>.from(input);
    } else if (input is Map<String, dynamic>) {
      return [input];
    }
    return [];
  }

  /// Compile M2M connect operations into INSERT statements for junction table.
  ///
  /// For each item to connect, generates:
  /// ```sql
  /// INSERT INTO "_JunctionTable" ("A", "B") VALUES ($1, $2) ON CONFLICT DO NOTHING
  /// ```
  List<SqlQuery> _compileConnectOperations({
    required dynamic parentId,
    FieldInfo? parentPkField,
    required RelationInfo relation,
    required List<Map<String, dynamic>> connectItems,
    required SchemaRegistry effectiveSchema,
  }) {
    final queries = <SqlQuery>[];

    if (relation.joinTable == null ||
        relation.joinColumn == null ||
        relation.inverseJoinColumn == null) {
      return queries; // Invalid M2M relation configuration
    }

    final junctionTable = _quoteIdentifier(relation.joinTable!);
    final joinCol = _quoteIdentifier(relation.joinColumn!);
    final inverseCol = _quoteIdentifier(relation.inverseJoinColumn!);

    // Get target model's primary key field name (fallback to 'id' for compatibility)
    final targetModel = effectiveSchema.getModel(relation.targetModel);
    final targetPkField = targetModel?.primaryKeys.isNotEmpty == true
        ? targetModel!.primaryKeys.first
        : null;
    final targetPkFieldName = targetPkField?.name ?? 'id';
    final parentArgType = _inferPkArgType(parentId, parentPkField);

    for (final item in connectItems) {
      final targetId = item[targetPkFieldName];
      if (targetId == null) continue;

      // Generate INSERT with ON CONFLICT DO NOTHING to handle duplicates
      // Use _placeholder() for correct database-specific placeholders
      final valuesClause = 'VALUES (${_placeholder(1)}, ${_placeholder(2)})';

      String sql;
      if (provider == 'postgresql' || provider == 'supabase') {
        sql = 'INSERT INTO $junctionTable ($joinCol, $inverseCol) '
            '$valuesClause ON CONFLICT DO NOTHING';
      } else if (provider == 'mysql') {
        sql = 'INSERT IGNORE INTO $junctionTable ($joinCol, $inverseCol) '
            '$valuesClause';
      } else if (provider == 'sqlite') {
        sql = 'INSERT OR IGNORE INTO $junctionTable ($joinCol, $inverseCol) '
            '$valuesClause';
      } else {
        sql = 'INSERT INTO $junctionTable ($joinCol, $inverseCol) '
            '$valuesClause';
      }

      queries.add(SqlQuery(
        sql: sql,
        args: [parentId, targetId],
        argTypes: [parentArgType, _inferPkArgType(targetId, targetPkField)],
      ));
    }

    return queries;
  }

  /// Compile M2M disconnect operations into DELETE statements for junction table.
  ///
  /// For each item to disconnect, generates:
  /// ```sql
  /// DELETE FROM "_JunctionTable" WHERE "A" = $1 AND "B" = $2
  /// ```
  List<SqlQuery> _compileDisconnectOperations({
    required dynamic parentId,
    FieldInfo? parentPkField,
    required RelationInfo relation,
    required List<Map<String, dynamic>> disconnectItems,
    required SchemaRegistry effectiveSchema,
  }) {
    final queries = <SqlQuery>[];

    if (relation.joinTable == null ||
        relation.joinColumn == null ||
        relation.inverseJoinColumn == null) {
      return queries; // Invalid M2M relation configuration
    }

    final junctionTable = _quoteIdentifier(relation.joinTable!);
    final joinCol = _quoteIdentifier(relation.joinColumn!);
    final inverseCol = _quoteIdentifier(relation.inverseJoinColumn!);

    // Get target model's primary key field name (fallback to 'id' for compatibility)
    final targetModel = effectiveSchema.getModel(relation.targetModel);
    final targetPkField = targetModel?.primaryKeys.isNotEmpty == true
        ? targetModel!.primaryKeys.first
        : null;
    final targetPkFieldName = targetPkField?.name ?? 'id';
    final parentArgType = _inferPkArgType(parentId, parentPkField);

    for (final item in disconnectItems) {
      final targetId = item[targetPkFieldName];
      if (targetId == null) continue;

      final sql = 'DELETE FROM $junctionTable '
          'WHERE $joinCol = ${_placeholder(1)} AND $inverseCol = ${_placeholder(2)}';

      queries.add(SqlQuery(
        sql: sql,
        args: [parentId, targetId],
        argTypes: [parentArgType, _inferPkArgType(targetId, targetPkField)],
      ));
    }

    return queries;
  }

  /// Build SELECT fields from selection.
  List<String> _buildSelectFields(JsonSelection? selection) {
    if (selection == null ||
        selection.scalars == true && selection.fields == null) {
      return []; // SELECT *
    }

    final fields = <String>[];

    if (selection.fields != null) {
      for (final fieldName in selection.fields!.keys) {
        // Use field name as-is (don't convert to snake_case)
        fields.add(_quoteIdentifier(fieldName));
      }
    }

    return fields;
  }

  /// Build SELECT clause from a list of field names (v0.2.5+).
  ///
  /// This handles the new selectFields(['id', 'name']) syntax.
  String _buildSelectFieldsFromList(List<String> fields) {
    if (fields.isEmpty) return '*';

    final columns = <String>[];
    for (final field in fields) {
      // Check for dot notation (relation.field)
      if (field.contains('.')) {
        // For simple queries without include, dot notation is not supported
        // The field would just be quoted as-is which would likely fail
        // This is handled properly by _buildSelectFieldsWithRelations
        columns.add(_quoteIdentifier(field.replaceAll('.', '_')));
      } else {
        columns.add(_quoteIdentifier(field));
      }
    }

    return columns.join(', ');
  }

  /// Build SELECT clause from selectFields with relation support (v0.2.5+).
  ///
  /// Handles dot notation for related fields:
  /// - 'id' -> "t0"."id"
  /// - 'category.name' -> "t1"."name" AS "category_name"
  ///
  /// Also appends all relation columns from the include() directive.
  String _buildSelectFieldsWithRelations(
    List<String> fields,
    String baseAlias,
    CompiledRelations relations,
  ) {
    if (fields.isEmpty) return '*';

    final columns = <String>[];

    for (final field in fields) {
      if (field.contains('.')) {
        // Relation field: category.name -> "t1"."name" AS "category_name"
        final parts = field.split('.');
        if (parts.length == 2) {
          final relationName = parts[0];
          final relationField = parts[1];

          // Find the alias for this relation from columnAliases
          String? relationAlias;
          for (final entry in relations.columnAliases.entries) {
            final columnAlias = entry.value;
            // Check if this column belongs to the requested relation
            if (columnAlias.relationPath == relationName) {
              relationAlias = columnAlias.tableAlias;
              break;
            }
          }

          if (relationAlias != null) {
            final aliasName = '${relationName}__$relationField';
            columns.add(
                '"$relationAlias".${_quoteIdentifier(relationField)} AS ${_quoteIdentifier(aliasName)}');
          } else {
            // Relation not found in include, use placeholder
            columns.add(
                'NULL AS ${_quoteIdentifier('${relationName}__$relationField')}');
          }
        } else {
          // Nested relation (e.g., user.profile.bio) - not yet supported
          columns
              .add('NULL AS ${_quoteIdentifier(field.replaceAll('.', '__'))}');
        }
      } else {
        // Base model field: id -> "t0"."id"
        columns.add('"$baseAlias".${_quoteIdentifier(field)}');
      }
    }

    // Collect which relation columns are explicitly requested via dot notation
    final explicitRelationColumns = <String>{};
    for (final field in fields) {
      if (field.contains('.')) {
        final parts = field.split('.');
        if (parts.length == 2) {
          // e.g., 'user.name' -> 'user__name' (the alias format, matches RelationCompiler)
          explicitRelationColumns.add('${parts[0]}__${parts[1]}');
        }
      }
    }
    final hasExplicitRelationFields = explicitRelationColumns.isNotEmpty;

    // Append relation columns from include() directive
    // If selectFields has dot notation, only add explicitly requested columns
    // Otherwise, add all relation columns (original behavior)
    for (final entry in relations.columnAliases.entries) {
      final aliasKey = entry.key;
      final info = entry.value;

      // Only add columns that belong to relations (have a relationPath)
      if (info.relationPath != null) {
        if (hasExplicitRelationFields) {
          // Only add columns that were explicitly requested
          if (explicitRelationColumns.contains(aliasKey)) {
            columns.add(
              '"${info.tableAlias}".${_quoteIdentifier(info.columnName)} AS ${_quoteIdentifier(aliasKey)}',
            );
          }
        } else {
          // No dot notation in selectFields -> add all relation columns
          columns.add(
            '"${info.tableAlias}".${_quoteIdentifier(info.columnName)} AS ${_quoteIdentifier(aliasKey)}',
          );
        }
      }
    }

    return columns.join(', ');
  }

  /// Check if a WHERE clause contains relationPath filters (v0.2.9+).
  ///
  /// Recursively searches through the WHERE map for '_relationPath' keys
  /// which indicate FilterOperators.relationPath() usage.
  bool _containsRelationPath(Map<String, dynamic>? where) {
    if (where == null || where.isEmpty) return false;

    for (final entry in where.entries) {
      final key = entry.key;
      final value = entry.value;

      // Direct relationPath filter
      if (key == '_relationPath') return true;

      // Check nested maps (e.g., in AND/OR conditions or nested objects)
      if (value is Map<String, dynamic>) {
        if (_containsRelationPath(value)) return true;
      }

      // Check lists (e.g., AND: [...] or OR: [...])
      if (value is List) {
        for (final item in value) {
          if (item is Map<String, dynamic>) {
            if (_containsRelationPath(item)) return true;
          }
        }
      }
    }

    return false;
  }

  /// Build SELECT clause with table alias prefix (v0.2.6+).
  ///
  /// Simple version for when we need an alias but don't have relations.
  /// Used primarily with computed fields.
  ///
  /// Example:
  /// - 'id', 'name' -> "t0"."id", "t0"."name"
  String _buildSelectFieldsWithAlias(
    List<String> fields,
    String alias,
  ) {
    if (fields.isEmpty) return '"$alias".*';

    return fields
        .map((field) => '"$alias".${_quoteIdentifier(field)}')
        .join(', ');
  }

  /// Build computed fields clauses for correlated subqueries (v0.2.6+).
  ///
  /// Generates SQL like:
  /// ```sql
  /// (SELECT MIN("price") FROM "SeedPacket" WHERE "masterGrowerId" = "t0"."id") AS "minPrice"
  /// ```
  ///
  /// [computedFields] is a map from alias name to computed field definition.
  /// [baseAlias] is the alias of the parent table (e.g., "t0").
  ///
  /// Returns a tuple of (sql, args, argTypes) where args contains any parameterized values.
  (String, List<dynamic>, List<ArgType>) _buildComputedFieldsClauses(
    Map<String, dynamic> computedFields,
    String baseAlias,
  ) {
    final clauses = <String>[];
    final allArgs = <dynamic>[];
    final allTypes = <ArgType>[];

    for (final entry in computedFields.entries) {
      final aliasName = entry.key;
      final fieldDef = entry.value as Map<String, dynamic>;

      final result = _buildSingleComputedFieldClause(
        fieldDef,
        baseAlias,
        aliasName,
        allArgs.length + 1, // Starting param index (1-based)
        allArgs,
        allTypes,
      );
      if (result != null) {
        clauses.add(result);
      }
    }

    return (clauses.join(', '), allArgs, allTypes);
  }

  /// Build a single computed field subquery clause.
  ///
  /// Returns null if the field definition is invalid.
  /// Adds any parameterized values to [args] and [argTypes].
  String? _buildSingleComputedFieldClause(
    Map<String, dynamic> fieldDef,
    String baseAlias,
    String aliasName,
    int startParamIndex,
    List<dynamic> args,
    List<ArgType> argTypes,
  ) {
    final type = fieldDef['_type'];
    if (type != 'computedField') return null;

    final field = fieldDef['field'] as String?;
    final operation = fieldDef['operation'] as String?;
    final from = fieldDef['from'] as String?;
    final where = fieldDef['where'] as Map<String, dynamic>?;
    final orderBy = fieldDef['orderBy'] as Map<String, dynamic>?;

    if (field == null || operation == null || from == null) return null;

    // Build the SELECT expression based on operation
    final selectExpr = switch (operation) {
      'min' => 'MIN(${_quoteIdentifier(field)})',
      'max' => 'MAX(${_quoteIdentifier(field)})',
      'avg' => 'AVG(${_quoteIdentifier(field)})',
      'sum' => 'SUM(${_quoteIdentifier(field)})',
      'count' =>
        field == '*' ? 'COUNT(*)' : 'COUNT(${_quoteIdentifier(field)})',
      'first' => _quoteIdentifier(field),
      _ => null,
    };

    if (selectExpr == null) return null;

    // Build the subquery
    final sql = StringBuffer();
    sql.write('(SELECT $selectExpr FROM ${_quoteIdentifier(from)}');

    // Build WHERE clause with field references (parameterized)
    if (where != null && where.isNotEmpty) {
      final whereConditions = _buildComputedFieldWhere(
        where,
        baseAlias,
        startParamIndex,
        args,
        argTypes,
      );
      if (whereConditions.isNotEmpty) {
        sql.write(' WHERE $whereConditions');
      }
    }

    // Add ORDER BY for 'first' operation
    if (operation == 'first' && orderBy != null && orderBy.isNotEmpty) {
      final orderClauses = orderBy.entries
          .map((e) =>
              '${_quoteIdentifier(e.key)} ${_sortDirection(e.value, e.key)}')
          .join(', ');
      sql.write(' ORDER BY $orderClauses LIMIT 1');
    }

    sql.write(') AS ${_quoteIdentifier(aliasName)}');

    return sql.toString();
  }

  /// Build WHERE clause for computed field subquery, resolving field references.
  ///
  /// Handles FieldRef objects that reference parent table columns.
  /// Uses parameterized queries for safety - values are added to [args] and [argTypes].
  String _buildComputedFieldWhere(
    Map<String, dynamic> where,
    String baseAlias,
    int startParamIndex,
    List<dynamic> args,
    List<ArgType> argTypes,
  ) {
    final conditions = <String>[];

    for (final entry in where.entries) {
      final field = entry.key;
      final value = entry.value;

      if (value is Map<String, dynamic>) {
        // Check if this is a FieldRef
        if (value['_type'] == 'fieldRef') {
          final refField = value['field'] as String;
          conditions.add(
            '${_quoteIdentifier(field)} = "$baseAlias".${_quoteIdentifier(refField)}',
          );
        } else if (value.keys.any((key) => key != 'mode') &&
            value.keys.every((key) =>
                key == 'equals' ||
                key == 'mode' ||
                _nullChecks.contains(key))) {
          // Handle equals operator with parameterized values
          final eqValue = value['equals'];
          final insensitive = _insensitiveMode(value, field);
          if (!value.containsKey('equals')) {
            // Only null checks, added below.
          } else if (eqValue == null) {
            conditions.add('${_quoteIdentifier(field)} IS NULL');
          } else if (insensitive) {
            args.add(_insensitiveOperand(eqValue, field, 'equals'));
            argTypes.add(ArgType.string);
            final paramIndex = startParamIndex + args.length - 1;
            conditions.add('LOWER(${_quoteIdentifier(field)}) = '
                'LOWER(${_placeholder(paramIndex)})');
          } else {
            args.add(eqValue);
            argTypes.add(_inferArgType(eqValue));
            final paramIndex = startParamIndex + args.length - 1;
            conditions.add(
                '${_quoteIdentifier(field)} = ${_placeholder(paramIndex)}');
          }
          for (final operator in value.keys.where(_nullChecks.contains)) {
            conditions.add(_nullCheck(
                _quoteIdentifier(field), operator, value[operator], field));
          }
        } else {
          throw EmptyFilterException(
            'The filter "$field" of a computed field cannot be applied in full: '
            'only a value, `equals`, `isNull`, `isNotNull` and FieldRef are '
            'supported there.',
            field: field,
          );
        }
      } else {
        // Simple equality with parameterized values
        if (value == null) {
          conditions.add('${_quoteIdentifier(field)} IS NULL');
        } else {
          args.add(value);
          argTypes.add(_inferArgType(value));
          final paramIndex = startParamIndex + args.length - 1;
          conditions
              .add('${_quoteIdentifier(field)} = ${_placeholder(paramIndex)}');
        }
      }
    }

    return conditions.join(' AND ');
  }

  /// Operators of a relation filter: to-many first, then to-one.
  static const _relationOperators = {'some', 'every', 'none', 'is', 'isNot'};

  /// Known filter operators for scalar fields.
  ///
  /// These are valid keys in a Map filter value for non-relation fields.
  /// Any unknown key will result in an error to catch invalid queries early.
  static const _knownScalarOperators = {
    'equals',
    'not',
    'in',
    'notIn',
    'lt',
    'lte',
    'gt',
    'gte',
    'contains',
    'startsWith',
    'endsWith',
    'isNull',
    'isNotNull',
    'notInOrNull',
    'inOrNull',
    'equalsOrNull',
    // scalar-list (array column) operators
    'has',
    'hasEvery',
    'hasSome',
    'isEmpty',
  };

  /// Validate that a Map filter value contains only known operators.
  ///
  /// Throws [ArgumentError] if unknown operators are found, helping users
  /// identify invalid queries before they generate bad SQL.
  void _validateScalarFilterOperators(
    String field,
    Map<String, dynamic> value,
    String? modelName,
  ) {
    // `mode` is not an operator: it qualifies the operators beside it.
    final unknownOperators = value.keys
        .where((key) => key != 'mode' && !_knownScalarOperators.contains(key))
        .toList();

    if (unknownOperators.isNotEmpty) {
      final modelInfo = modelName != null ? ' on model "$modelName"' : '';
      final plural = unknownOperators.length > 1;
      throw ArgumentError(
        'Unknown filter operator${plural ? 's' : ''} "${unknownOperators.join('", "')}" for field "$field"$modelInfo. '
        'Valid scalar operators: ${_knownScalarOperators.join(', ')}. '
        'If "$field" is a relation, use FilterOperators.some(), every(), or none().',
      );
    }

    for (final operator in const ['contains', 'startsWith', 'endsWith']) {
      final operand = value[operator];
      if (operand is! Map) continue;
      final ignored =
          operand.keys.where((key) => key != 'value' && key != 'mode');
      if (ignored.isNotEmpty) {
        throw ArgumentError(
          'Unknown key "${ignored.join('", "')}" in the "$operator" filter for '
          'field "$field": only "value" and "mode" are supported there.',
        );
      }
    }

    if (value['mode'] != null) {
      final listOperators =
          value.keys.where(_scalarListOperators.contains).toList();
      if (listOperators.isNotEmpty) {
        final modelInfo = modelName != null ? ' on model "$modelName"' : '';
        throw ArgumentError(
          '"mode" cannot be combined with "${listOperators.join('", "')}" '
          'for field "$field"$modelInfo: it applies to the operators of a '
          'String filter, and scalar-list operators have no case-insensitive '
          'form.',
        );
      }
    }
  }

  /// Operators that test a column for NULL.
  static const _nullChecks = {'isNull', 'isNotNull'};

  /// Compile `isNull` / `isNotNull` on [expression]. False is the opposite of
  /// true: `isNull: false` means IS NOT NULL.
  String _nullCheck(
    String expression,
    String operator,
    Object? value,
    String field, {
    String? modelName,
  }) {
    final wanted = _boolOperand(value, field, operator, modelName: modelName);
    return wanted == (operator == 'isNull')
        ? '$expression IS NULL'
        : '$expression IS NOT NULL';
  }

  /// The operand of an operator that takes true or false. Any other value is
  /// refused instead of being read as one of them.
  bool _boolOperand(
    Object? value,
    String field,
    String operator, {
    String? modelName,
  }) {
    if (value is bool) return value;
    if (value == null) {
      throw EmptyFilterException.forFilter(field, model: modelName);
    }
    throw InvalidFieldValueException(
      'Filter "$operator" on "$field" takes true or false.',
      field: field,
      value: value,
      expectedType: 'bool',
    );
  }

  /// Operators of a scalar-list (array column) filter.
  static const _scalarListOperators = {'has', 'hasEvery', 'hasSome', 'isEmpty'};

  /// Whether `mode: 'insensitive'` changes the SQL on this provider.
  ///
  /// Prisma offers `mode` on PostgreSQL only among the SQL databases. On
  /// SQLite and MySQL the mode is accepted and the statement is the same as
  /// without it, so case sensitivity is whatever the column's collation gives.
  bool _supportsInsensitiveMode() {
    return provider == 'postgresql' || provider == 'supabase';
  }

  /// Read Prisma's `mode` key of a scalar filter (`{equals: 'Ada', mode:
  /// 'insensitive'}`): true when the operators beside it must ignore case in
  /// the SQL of this provider.
  ///
  /// Accepts `'default'` / `'insensitive'`, or an enum with one of those
  /// names; a missing or null mode is `'default'`. Anything else throws
  /// [InvalidFieldValueException] on every provider instead of being silently
  /// treated as case-sensitive.
  bool _insensitiveMode(Map<String, dynamic> filter, String field) {
    final mode = filter['mode'];
    if (mode == null) return false;
    final raw = mode is Enum ? mode.name : mode;
    if (raw == 'insensitive') return _supportsInsensitiveMode();
    if (raw == 'default') return false;
    throw InvalidFieldValueException(
      'Invalid filter mode for "$field": expected "default" or '
      '"insensitive".',
      field: field,
      value: mode,
      expectedType: 'default | insensitive',
    );
  }

  /// The operand of a case-insensitive comparison. Only text can be compared
  /// that way, so any other value throws [InvalidFieldValueException] instead
  /// of failing in the database. A null is passed through: it compares as it
  /// does without the mode.
  String? _insensitiveOperand(Object? value, String field, String operator) {
    if (value == null || value is String) return value as String?;
    throw InvalidFieldValueException(
      'Filter "$operator" on "$field" has mode "insensitive", which applies '
      'to String values only.',
      field: field,
      value: value,
      expectedType: 'String',
    );
  }

  /// Build WHERE clause from conditions.
  ///
  /// [modelName] is optional but required for relation filtering.
  /// [parentAlias] is the table alias for the parent in EXISTS subqueries.
  /// [baseAlias] is the table alias for the base table (e.g., 't0') to
  ///   disambiguate column names when JOINs are present.
  ///
  /// The clause is empty only when [where] is null or empty. An entry that
  /// adds no condition throws [EmptyFilterException]: dropping it would widen
  /// the query, up to every row.
  (String, List<dynamic>, List<ArgType>) _buildWhereClause(
    Map<String, dynamic>? where, {
    int startIndex = 1,
    String? modelName,
    String parentAlias = '',
    String? baseAlias,
  }) {
    if (where == null || where.isEmpty) {
      return ('', [], []);
    }

    final conditions = <String>[];
    final values = <dynamic>[];
    final types = <ArgType>[];
    var paramIndex = startIndex;

    Never refuseEmpty(String filter) =>
        throw EmptyFilterException.forFilter(filter, model: modelName);

    for (final entry in where.entries) {
      final field = entry.key;
      final value = entry.value;

      // Handle logical operators
      if (field == 'AND') {
        if (value is! List || value.isEmpty) refuseEmpty(field);
        final subConditions = <String>[];
        for (final condition in value) {
          final (clause, vals, typs) = _buildWhereClause(
            condition as Map<String, dynamic>,
            startIndex: paramIndex,
            modelName: modelName,
            parentAlias: parentAlias,
            baseAlias: baseAlias,
          );
          if (clause.isEmpty) refuseEmpty(field);
          subConditions.add('($clause)');
          values.addAll(vals);
          types.addAll(typs);
          paramIndex += vals.length;
        }
        conditions.add('(${subConditions.join(' AND ')})');
        continue;
      }

      if (field == 'OR') {
        if (value is! List || value.isEmpty) refuseEmpty(field);
        final subConditions = <String>[];
        for (final condition in value) {
          final (clause, vals, typs) = _buildWhereClause(
            condition as Map<String, dynamic>,
            startIndex: paramIndex,
            modelName: modelName,
            parentAlias: parentAlias,
            baseAlias: baseAlias,
          );
          if (clause.isEmpty) refuseEmpty(field);
          subConditions.add('($clause)');
          values.addAll(vals);
          types.addAll(typs);
          paramIndex += vals.length;
        }
        conditions.add('(${subConditions.join(' OR ')})');
        continue;
      }

      if (field == 'NOT') {
        final (clause, vals, typs) = _buildWhereClause(
          value as Map<String, dynamic>,
          startIndex: paramIndex,
          modelName: modelName,
          parentAlias: parentAlias,
          baseAlias: baseAlias,
        );
        if (clause.isEmpty) refuseEmpty(field);
        conditions.add('NOT ($clause)');
        values.addAll(vals);
        types.addAll(typs);
        paramIndex += vals.length;
        continue;
      }

      // Handle deep relation path filter (v0.2.9+)
      // Used with FilterOperators.relationPath() for OR conditions across relation trees
      if (field == '_relationPath' && value is String) {
        final relationWhere = where['_relationWhere'] as Map<String, dynamic>?;
        if (relationWhere == null || modelName == null) refuseEmpty(value);
        final (clause, vals, typs) = _buildRelationPathFilter(
          path: value,
          where: relationWhere,
          baseModel: modelName,
          baseAlias: baseAlias ?? 't0',
          startIndex: paramIndex,
        );
        // Empty when a step of the path is not a registered relation.
        if (clause.isEmpty) refuseEmpty(value);
        conditions.add(clause);
        values.addAll(vals);
        types.addAll(typs);
        paramIndex += vals.length;
        continue;
      }

      // Skip _relationWhere as it's handled with _relationPath
      if (field == '_relationWhere') {
        if (where['_relationPath'] is! String) refuseEmpty(field);
        continue;
      }

      // Check if field is a relation with a filter operator (some/every/none)
      if (modelName != null && value is Map<String, dynamic>) {
        final effectiveSchema = schema ?? schemaRegistry;
        final relation = effectiveSchema.getRelation(modelName, field);

        if (relation != null) {
          if (value.isEmpty) refuseEmpty(field);
          if (!value.keys.any(_relationOperators.contains)) {
            // Relation field used without some/every/none operator
            // This is a common mistake that generates invalid SQL
            throw ArgumentError(
              'Relation field "$field" on model "$modelName" requires a filter '
              'operator. Use FilterOperators.some(), every(), or none(). '
              'Example: {\'$field\': FilterOperators.some({\'fieldName\': value})}. '
              'For complex OR conditions across relations, use '
              'FilterOperators.relationPath() instead.',
            );
          }
          final unknownKeys = value.keys
              .where((key) => !_relationOperators.contains(key))
              .toList();
          if (unknownKeys.isNotEmpty) {
            throw ArgumentError(
              'Unknown key "${unknownKeys.join('", "')}" in the filter on '
              'relation "$field" of model "$modelName". Conditions on the '
              'related record go inside ${_relationOperators.join(', ')}.',
            );
          }

          // to-one relations use is/isNot; to-many use some/every/none.
          final isToOne = relation.type == RelationType.manyToOne ||
              relation.type == RelationType.oneToOne;
          // Use baseAlias if available, otherwise fall back to parentAlias
          // This ensures relation filters use the correct table alias (e.g., 't0')
          final effectiveParentAlias = baseAlias ?? parentAlias;

          // Every operator adds its own condition: skipping one would widen
          // the query.
          for (final MapEntry(key: relOperator, value: target)
              in value.entries) {
            final isToOneOperator =
                relOperator == 'is' || relOperator == 'isNot';
            if (isToOneOperator && !isToOne) {
              throw ArgumentError(
                'Operator "$relOperator" on relation "$field" of model '
                '"$modelName" is only valid for to-one relations. Use '
                'some(), every(), or none() for to-many relations.',
              );
            }
            // Only is / isNot give a null target a meaning. An empty map is
            // valid for every operator: it means any related record.
            if (target is! Map<String, dynamic> &&
                !(target == null && isToOneOperator)) {
              refuseEmpty('$field.$relOperator');
            }
            // Map is/isNot (honouring null-target semantics) onto the
            // some/none EXISTS builders: is:{cond}->EXISTS, is:null->NOT
            // EXISTS, isNot:{cond}->NOT EXISTS, isNot:null->EXISTS.
            final effectiveOp = switch (relOperator) {
              'is' => target == null ? 'none' : 'some',
              'isNot' => target == null ? 'some' : 'none',
              _ => relOperator,
            };
            final (clause, vals, typs) = _buildRelationFilterClause(
              parentModel: modelName,
              parentAlias: effectiveParentAlias,
              relationName: field,
              relation: relation,
              operator: effectiveOp,
              whereCondition: target is Map<String, dynamic> ? target : {},
              startIndex: paramIndex,
            );
            conditions.add(clause);
            values.addAll(vals);
            types.addAll(typs);
            paramIndex += vals.length;
          }
          continue;
        }
      }

      // Handle field conditions
      // Resolve @map-ed Dart field names to column names (pass-through for
      // keys that are already column names). Prefix with table alias if
      // baseAlias is provided (for disambiguating JOINs).
      final resolvedField = _resolveColumnName(modelName, field);
      final columnName = baseAlias != null
          ? '"$baseAlias".${_quoteIdentifier(resolvedField)}'
          : _quoteIdentifier(resolvedField);

      if (value is Map<String, dynamic>) {
        // JSON(B) column filters (#69): detected by a `path` key or a
        // JSON-specific operator. Handled before scalar validation.
        if (_isJsonFilter(value)) {
          final (jc, jv, jt) = _buildJsonCondition(
              columnName, value, paramIndex,
              field: field, modelName: modelName);
          if (jc.isEmpty) refuseEmpty(field);
          conditions.add(jc);
          values.addAll(jv);
          types.addAll(jt);
          paramIndex += jv.length;
          continue;
        }

        // `mode` alone qualifies operators that are not there.
        if (value.keys.every((key) => key == 'mode')) refuseEmpty(field);

        // Validate that all keys are known operators before processing
        // This catches invalid patterns early instead of generating bad SQL
        _validateScalarFilterOperators(field, value, modelName);

        // Prisma's `mode: 'insensitive'` sits beside the operators and applies
        // to all of them. in / notIn, the comparisons and the pattern
        // operators compile to what Prisma builds on PostgreSQL: LOWER() on
        // both sides, and ILIKE. equals / not deliberately differ from Prisma,
        // which builds (NOT) ILIKE for them: here both sides are lowered and
        // compared with = / !=, so the value matches literally (`%` and `_`
        // are ordinary characters) and only case is ignored.
        final insensitive = _insensitiveMode(value, field);
        String insensitivePlaceholder(Object? operand, String operator) {
          values.add(_insensitiveOperand(operand, field, operator));
          types.add(operand == null ? ArgType.unknown : ArgType.string);
          return _placeholder(paramIndex++);
        }

        String insensitiveIn(List<dynamic> list, String operator,
            {bool negated = false}) {
          final lowered = [
            for (final element in list)
              'LOWER(${insensitivePlaceholder(element, operator)})',
          ];
          return 'LOWER($columnName) ${negated ? 'NOT IN' : 'IN'} '
              '(${lowered.join(', ')})';
        }

        // Filter operators
        for (final op in value.entries) {
          switch (op.key) {
            case 'mode':
              // Read above; qualifies the other keys.
              break;
            case 'equals':
              if (insensitive && op.value != null) {
                conditions.add('LOWER($columnName) = '
                    'LOWER(${insensitivePlaceholder(op.value, op.key)})');
                break;
              }
              conditions.add('$columnName = ${_placeholder(paramIndex++)}');
              values.add(op.value);
              types.add(_inferArgType(op.value));
              break;
            case 'not':
              if (insensitive && op.value != null) {
                conditions.add('LOWER($columnName) != '
                    'LOWER(${insensitivePlaceholder(op.value, op.key)})');
                break;
              }
              conditions.add('$columnName != ${_placeholder(paramIndex++)}');
              values.add(op.value);
              types.add(_inferArgType(op.value));
              break;
            case 'in':
              final list = op.value as List;
              if (list.isEmpty) {
                // `IN ()` is a syntax error; an empty list matches no row.
                conditions.add('(1=0)');
                break;
              }
              if (insensitive) {
                conditions.add(insensitiveIn(list, op.key));
                break;
              }
              final placeholders =
                  List.generate(list.length, (_) => _placeholder(paramIndex++));
              conditions.add('$columnName IN (${placeholders.join(', ')})');
              values.addAll(list);
              types.addAll(list.map(_inferArgType));
              break;
            case 'notIn':
              final list = op.value as List;
              if (list.isEmpty) {
                // Nothing is excluded, so every row matches.
                conditions.add('(1=1)');
                break;
              }
              if (insensitive) {
                conditions.add(insensitiveIn(list, op.key, negated: true));
                break;
              }
              final placeholders =
                  List.generate(list.length, (_) => _placeholder(paramIndex++));
              conditions.add('$columnName NOT IN (${placeholders.join(', ')})');
              values.addAll(list);
              types.addAll(list.map(_inferArgType));
              break;
            case 'lt':
            case 'lte':
            case 'gt':
            case 'gte':
              const comparisons = {
                'lt': '<',
                'lte': '<=',
                'gt': '>',
                'gte': '>=',
              };
              final comparison = comparisons[op.key];
              if (insensitive && op.value != null) {
                conditions.add('LOWER($columnName) $comparison '
                    'LOWER(${insensitivePlaceholder(op.value, op.key)})');
                break;
              }
              conditions
                  .add('$columnName $comparison ${_placeholder(paramIndex++)}');
              values.add(op.value);
              types.add(_inferArgType(op.value));
              break;
            case 'contains':
              // Case-insensitive with the filter's `mode`, or with the
              // per-operator form `{value: ..., mode: 'insensitive'}`.
              final containsInsensitive =
                  op.value is Map && op.value['mode'] == 'insensitive';
              final containsValue =
                  op.value is Map ? op.value['value'] : op.value;
              if (containsValue == null) refuseEmpty(field);
              final containsOp = insensitive ||
                      containsInsensitive && _supportsInsensitiveMode()
                  ? 'ILIKE'
                  : 'LIKE';
              conditions
                  .add('$columnName $containsOp ${_placeholder(paramIndex++)}');
              values.add('%$containsValue%');
              types.add(ArgType.string);
              break;
            case 'startsWith':
              // Case-insensitive with the filter's `mode`, or with the
              // per-operator form `{value: ..., mode: 'insensitive'}`.
              final startsWithInsensitive =
                  op.value is Map && op.value['mode'] == 'insensitive';
              final startsWithValue =
                  op.value is Map ? op.value['value'] : op.value;
              if (startsWithValue == null) refuseEmpty(field);
              final startsWithOp = insensitive ||
                      startsWithInsensitive && _supportsInsensitiveMode()
                  ? 'ILIKE'
                  : 'LIKE';
              conditions.add(
                  '$columnName $startsWithOp ${_placeholder(paramIndex++)}');
              values.add('$startsWithValue%');
              types.add(ArgType.string);
              break;
            case 'endsWith':
              // Case-insensitive with the filter's `mode`, or with the
              // per-operator form `{value: ..., mode: 'insensitive'}`.
              final endsWithInsensitive =
                  op.value is Map && op.value['mode'] == 'insensitive';
              final endsWithValue =
                  op.value is Map ? op.value['value'] : op.value;
              if (endsWithValue == null) refuseEmpty(field);
              final endsWithOp = insensitive ||
                      endsWithInsensitive && _supportsInsensitiveMode()
                  ? 'ILIKE'
                  : 'LIKE';
              conditions
                  .add('$columnName $endsWithOp ${_placeholder(paramIndex++)}');
              values.add('%$endsWithValue');
              types.add(ArgType.string);
              break;

            // ==================== NULL-Coalescing Operators ====================

            case 'isNull':
            case 'isNotNull':
              conditions.add(_nullCheck(columnName, op.key, op.value, field,
                  modelName: modelName));
              break;

            case 'notInOrNull':
              // Generates: (field NOT IN (...) OR field IS NULL)
              // Useful for LEFT JOIN filtering where NULL means "no match"
              final notInOrNullList = op.value as List;
              if (notInOrNullList.isEmpty) {
                // Empty list means always true (nothing to exclude)
                conditions.add('(1=1)');
              } else if (insensitive) {
                final notIn =
                    insensitiveIn(notInOrNullList, op.key, negated: true);
                conditions.add('($notIn OR $columnName IS NULL)');
              } else {
                final placeholders = List.generate(
                  notInOrNullList.length,
                  (_) => _placeholder(paramIndex++),
                );
                conditions.add(
                  '($columnName NOT IN (${placeholders.join(', ')}) OR $columnName IS NULL)',
                );
                values.addAll(notInOrNullList);
                types.addAll(notInOrNullList.map(_inferArgType));
              }
              break;

            case 'inOrNull':
              // Generates: (field IN (...) OR field IS NULL)
              final inOrNullList = op.value as List;
              if (inOrNullList.isEmpty) {
                // Empty list means only NULL matches
                conditions.add('$columnName IS NULL');
              } else if (insensitive) {
                final inList = insensitiveIn(inOrNullList, op.key);
                conditions.add('($inList OR $columnName IS NULL)');
              } else {
                final placeholders = List.generate(
                  inOrNullList.length,
                  (_) => _placeholder(paramIndex++),
                );
                conditions.add(
                  '($columnName IN (${placeholders.join(', ')}) OR $columnName IS NULL)',
                );
                values.addAll(inOrNullList);
                types.addAll(inOrNullList.map(_inferArgType));
              }
              break;

            case 'equalsOrNull':
              // Generates: (field = value OR field IS NULL)
              if (insensitive && op.value != null) {
                conditions.add('(LOWER($columnName) = '
                    'LOWER(${insensitivePlaceholder(op.value, op.key)}) '
                    'OR $columnName IS NULL)');
                break;
              }
              conditions.add(
                '($columnName = ${_placeholder(paramIndex++)} OR $columnName IS NULL)',
              );
              values.add(op.value);
              types.add(_inferArgType(op.value));
              break;

            // ==================== Scalar-list (array) Operators ==============
            // PostgreSQL array columns (String[]/enum[]/Int[]). Element type
            // is inferred from the column, so ARRAY[...] needs no cast.

            case 'has':
              // value is an element of the array column
              conditions
                  .add('${_placeholder(paramIndex++)} = ANY($columnName)');
              values.add(op.value);
              types.add(_inferArgType(op.value));
              break;

            case 'hasSome':
              if (op.value == null) refuseEmpty(field);
              final some = op.value as List;
              if (some.isEmpty) {
                conditions.add('(1=0)'); // overlaps nothing
              } else {
                final ph = List.generate(
                    some.length, (_) => _placeholder(paramIndex++));
                conditions.add('$columnName && ARRAY[${ph.join(', ')}]');
                values.addAll(some);
                types.addAll(some.map(_inferArgType));
              }
              break;

            case 'hasEvery':
              if (op.value == null) refuseEmpty(field);
              final every = op.value as List;
              if (every.isEmpty) {
                conditions.add('(1=1)'); // contains all of nothing
              } else {
                final ph = List.generate(
                    every.length, (_) => _placeholder(paramIndex++));
                conditions.add('$columnName @> ARRAY[${ph.join(', ')}]');
                values.addAll(every);
                types.addAll(every.map(_inferArgType));
              }
              break;

            case 'isEmpty':
              final wantEmpty =
                  _boolOperand(op.value, field, op.key, modelName: modelName);
              conditions.add(wantEmpty
                  ? 'COALESCE(cardinality($columnName), 0) = 0'
                  : 'COALESCE(cardinality($columnName), 0) > 0');
              break;

            default:
              // This should not be reached if _knownScalarOperators is in sync
              // with this switch statement, but serves as a safeguard.
              throw StateError(
                'Unsupported filter operator "${op.key}" passed validation but is not implemented. '
                'Please add implementation for this operator or remove it from _knownScalarOperators.',
              );
          }
        }
      } else {
        // Direct equality
        conditions.add('$columnName = ${_placeholder(paramIndex++)}');
        values.add(value);
        types.add(_inferArgType(value));
      }
    }

    return (conditions.join(' AND '), values, types);
  }

  /// Build relation filter clause (EXISTS subquery).
  ///
  /// Generates EXISTS/NOT EXISTS subqueries for relation filter operators
  /// (some, every, none).
  (String, List<dynamic>, List<ArgType>) _buildRelationFilterClause({
    required String parentModel,
    required String parentAlias,
    required String relationName,
    required RelationInfo relation,
    required String operator,
    required Map<String, dynamic> whereCondition,
    required int startIndex,
  }) {
    final values = <dynamic>[];
    final types = <ArgType>[];
    var paramIndex = startIndex;

    // Get target model info
    final effectiveSchema = schema ?? schemaRegistry;
    final targetModelSchema = effectiveSchema.getModel(relation.targetModel);
    final targetTable = _quoteIdentifier(
      targetModelSchema?.tableName ?? relation.targetModel,
    );

    // Determine parent table reference
    final parentModelSchema = effectiveSchema.getModel(parentModel);
    final parentTable = _quoteIdentifier(
      parentModelSchema?.tableName ?? parentModel,
    );
    final parentRef = parentAlias.isNotEmpty ? parentAlias : parentTable;

    // A relation nested in itself needs an alias other than its parent's, or
    // the join condition would compare the inner row with itself.
    var targetAlias = 'sub_$relationName';
    if (targetAlias == parentAlias) targetAlias = '${targetAlias}_';

    // Build subquery WHERE clause for the target model
    final (subWhere, subVals, subTypes) = _buildWhereClause(
      whereCondition,
      startIndex: paramIndex,
      modelName: relation.targetModel,
      parentAlias: targetAlias,
    );
    values.addAll(subVals);
    types.addAll(subTypes);
    paramIndex += subVals.length;

    // Build the EXISTS clause based on relation type
    String existsClause;

    switch (relation.type) {
      case RelationType.oneToMany:
        // Parent has many targets. FK is on target table.
        // EXISTS (SELECT 1 FROM Target AS sub_X WHERE sub_X.fk = Parent.id AND ...)
        existsClause = _buildOneToManyExistsClause(
          operator: operator,
          targetTable: targetTable,
          targetAlias: targetAlias,
          targetFk: relation.foreignKey,
          parentRef: parentRef,
          parentPk: relation.references.first,
          subWhere: subWhere,
        );

      case RelationType.manyToOne:
        // Parent belongs to target. FK is on parent table.
        // EXISTS (SELECT 1 FROM Target AS sub_X WHERE sub_X.id = Parent.fk AND ...)
        existsClause = _buildManyToOneExistsClause(
          operator: operator,
          targetTable: targetTable,
          targetAlias: targetAlias,
          targetPk: relation.references.first,
          parentRef: parentRef,
          parentFk: relation.foreignKey,
          subWhere: subWhere,
        );

      case RelationType.oneToOne:
        // Similar to manyToOne depending on which side owns the FK
        if (relation.isOwner) {
          // This side owns FK -> same as manyToOne
          existsClause = _buildManyToOneExistsClause(
            operator: operator,
            targetTable: targetTable,
            targetAlias: targetAlias,
            targetPk: relation.references.first,
            parentRef: parentRef,
            parentFk: relation.foreignKey,
            subWhere: subWhere,
          );
        } else {
          // Other side owns FK -> same as oneToMany
          existsClause = _buildOneToManyExistsClause(
            operator: operator,
            targetTable: targetTable,
            targetAlias: targetAlias,
            targetFk: relation.foreignKey,
            parentRef: parentRef,
            parentPk: relation.references.first,
            subWhere: subWhere,
          );
        }

      case RelationType.manyToMany:
        // Uses a join table.
        // EXISTS (SELECT 1 FROM JoinTable JOIN Target AS sub_X ON ... WHERE ...)
        existsClause = _buildManyToManyExistsClause(
          operator: operator,
          targetTable: targetTable,
          targetAlias: targetAlias,
          joinTable: _quoteIdentifier(relation.joinTable ?? ''),
          joinColumn: _quoteIdentifier(relation.joinColumn ?? 'A'),
          inverseJoinColumn:
              _quoteIdentifier(relation.inverseJoinColumn ?? 'B'),
          parentRef: parentRef,
          // Resolve PK columns via the registry so @map-ed PKs work.
          parentPk: parentModelSchema?.primaryKeys.isNotEmpty == true
              ? parentModelSchema!.primaryKeys.first.columnName
              : relation.references.first,
          targetPk: targetModelSchema?.primaryKeys.isNotEmpty == true
              ? targetModelSchema!.primaryKeys.first.columnName
              : 'id',
          subWhere: subWhere,
        );
    }

    return (existsClause, values, types);
  }

  /// Build EXISTS clause for one-to-many relations.
  ///
  /// The [targetAlias] parameter is used to alias the target table in the
  /// FROM clause. This is essential for nested relation filters, where inner
  /// EXISTS subqueries need to reference the outer table by alias.
  String _buildOneToManyExistsClause({
    required String operator,
    required String targetTable,
    required String targetAlias,
    required String targetFk,
    required String parentRef,
    required String parentPk,
    required String subWhere,
  }) {
    final fkCol = _quoteIdentifier(targetFk);
    final pkCol = _quoteIdentifier(parentPk);

    // Use alias for column references so nested filters can reference this table
    final joinCondition = '$targetAlias.$fkCol = $parentRef.$pkCol';
    final fullCondition =
        subWhere.isNotEmpty ? '$joinCondition AND $subWhere' : joinCondition;

    // Add AS $targetAlias to define the alias in FROM clause
    return switch (operator) {
      'some' =>
        'EXISTS (SELECT 1 FROM $targetTable AS $targetAlias WHERE $fullCondition)',
      'every' => subWhere.isNotEmpty
          ? 'NOT EXISTS (SELECT 1 FROM $targetTable AS $targetAlias WHERE $joinCondition AND NOT ($subWhere))'
          : 'TRUE', // every with no condition is always true
      'none' =>
        'NOT EXISTS (SELECT 1 FROM $targetTable AS $targetAlias WHERE $fullCondition)',
      _ => throw ArgumentError('Unknown relation operator: $operator'),
    };
  }

  /// Build EXISTS clause for many-to-one relations.
  ///
  /// The [targetAlias] parameter is used to alias the target table in the
  /// FROM clause. This is essential for nested relation filters.
  String _buildManyToOneExistsClause({
    required String operator,
    required String targetTable,
    required String targetAlias,
    required String targetPk,
    required String parentRef,
    required String parentFk,
    required String subWhere,
  }) {
    final pkCol = _quoteIdentifier(targetPk);
    final fkCol = _quoteIdentifier(parentFk);

    // Use alias for column references so nested filters can reference this table
    final joinCondition = '$targetAlias.$pkCol = $parentRef.$fkCol';
    final fullCondition =
        subWhere.isNotEmpty ? '$joinCondition AND $subWhere' : joinCondition;

    // Add AS $targetAlias to define the alias in FROM clause
    return switch (operator) {
      'some' =>
        'EXISTS (SELECT 1 FROM $targetTable AS $targetAlias WHERE $fullCondition)',
      'every' => subWhere.isNotEmpty
          ? 'NOT EXISTS (SELECT 1 FROM $targetTable AS $targetAlias WHERE $joinCondition AND NOT ($subWhere))'
          : 'TRUE',
      'none' =>
        'NOT EXISTS (SELECT 1 FROM $targetTable AS $targetAlias WHERE $fullCondition)',
      _ => throw ArgumentError('Unknown relation operator: $operator'),
    };
  }

  /// Build EXISTS clause for many-to-many relations (via junction table).
  ///
  /// The [targetAlias] parameter is used to alias the target table in the
  /// INNER JOIN clause. This is essential for nested relation filters.
  String _buildManyToManyExistsClause({
    required String operator,
    required String targetTable,
    required String targetAlias,
    required String joinTable,
    required String joinColumn,
    required String inverseJoinColumn,
    required String parentRef,
    required String parentPk,
    required String targetPk,
    required String subWhere,
  }) {
    final pkCol = _quoteIdentifier(parentPk);
    final targetPkCol = _quoteIdentifier(targetPk);

    // Subquery joins through junction table to target table (with alias)
    // The alias allows nested relation filters to reference this table
    final joinClause = '''
SELECT 1 FROM $joinTable
INNER JOIN $targetTable AS $targetAlias ON $targetAlias.$targetPkCol = $joinTable.$inverseJoinColumn
WHERE $joinTable.$joinColumn = $parentRef.$pkCol''';

    final fullCondition =
        subWhere.isNotEmpty ? '$joinClause AND $subWhere' : joinClause;

    return switch (operator) {
      'some' => 'EXISTS ($fullCondition)',
      'every' => subWhere.isNotEmpty
          ? 'NOT EXISTS ($joinClause AND NOT ($subWhere))'
          : 'TRUE',
      'none' => 'NOT EXISTS ($fullCondition)',
      _ => throw ArgumentError('Unknown relation operator: $operator'),
    };
  }

  /// Build EXISTS clause for deep relation path filtering (v0.2.9+).
  ///
  /// Handles paths like 'greenhouse.orchid.seedPacket'
  /// by building an EXISTS subquery that chains JOINs through the relations.
  ///
  /// Example: For path 'greenhouse.orchid.seedPacket'
  /// on model 'GreenhouseShift' with where {'masterGrowerId': 'abc'}
  ///
  /// Generates:
  /// ```sql
  /// EXISTS (
  ///   SELECT 1 FROM "Greenhouse" rp1
  ///   LEFT JOIN "Orchid" rp2 ON rp2."id" = rp1."orchidId"
  ///   LEFT JOIN "SeedPacket" rp3 ON rp3."id" = rp2."seedPacketId"
  ///   WHERE rp3."masterGrowerId" = $1 AND rp1."id" = t0."greenhouseId"
  /// )
  /// ```
  (String, List<dynamic>, List<ArgType>) _buildRelationPathFilter({
    required String path,
    required Map<String, dynamic> where,
    required String baseModel,
    required String baseAlias,
    required int startIndex,
  }) {
    final parts = path.split('.');
    if (parts.isEmpty) return ('', [], []);

    final effectiveSchema = schema ?? schemaRegistry;
    final values = <dynamic>[];
    final types = <ArgType>[];
    final paramIndex = startIndex;

    // Build the subquery with chained JOINs
    final joinClauses = <String>[];
    String currentModel = baseModel;
    String previousAlias = baseAlias;
    var aliasCounter = 1;

    // First relation determines the FROM clause
    // Subsequent relations are JOINs
    String? fromTable;
    String? fromAlias;
    String? linkToBaseCondition;

    for (var i = 0; i < parts.length; i++) {
      final relationName = parts[i];
      final relation = effectiveSchema.getRelation(currentModel, relationName);

      if (relation == null) {
        // Unknown relation - return empty (will be ignored)
        return ('', [], []);
      }

      final targetModelSchema = effectiveSchema.getModel(relation.targetModel);
      if (targetModelSchema == null) {
        return ('', [], []);
      }

      final targetTable = _quoteIdentifier(targetModelSchema.tableName);
      final alias = 'rp$aliasCounter';
      aliasCounter++;

      if (i == 0) {
        // First relation: this is the FROM clause
        fromTable = targetTable;
        fromAlias = alias;

        // Build the link back to the base table
        // Depends on relation type
        switch (relation.type) {
          case RelationType.oneToMany:
            // FK is on target side (target.fk = base.pk)
            linkToBaseCondition =
                '"$alias".${_quoteIdentifier(relation.foreignKey)} = "$baseAlias".${_quoteIdentifier(relation.references.first)}';
          case RelationType.manyToOne:
          case RelationType.oneToOne:
            // FK is on base side (target.pk = base.fk)
            linkToBaseCondition =
                '"$alias".${_quoteIdentifier(relation.references.first)} = "$baseAlias".${_quoteIdentifier(relation.foreignKey)}';
          case RelationType.manyToMany:
            // M2M: FROM junction table, JOIN to target
            if (relation.joinTable == null ||
                relation.joinColumn == null ||
                relation.inverseJoinColumn == null) {
              return ('', [], []);
            }
            final junctionTable = _quoteIdentifier(relation.joinTable!);
            final junctionAlias = 'rp_jt$aliasCounter';
            aliasCounter++;
            // FROM junction, link junction to base
            fromTable = junctionTable;
            fromAlias = junctionAlias;
            linkToBaseCondition =
                '"$junctionAlias".${_quoteIdentifier(relation.joinColumn!)} = "$baseAlias"."id"';
            // JOIN target table from junction
            joinClauses.add(
                'LEFT JOIN $targetTable "$alias" ON "$alias"."id" = "$junctionAlias".${_quoteIdentifier(relation.inverseJoinColumn!)}');
        }
      } else {
        // Subsequent relations: these are JOINs
        String joinCondition;
        switch (relation.type) {
          case RelationType.oneToMany:
            // FK is on target side
            joinCondition =
                '"$alias".${_quoteIdentifier(relation.foreignKey)} = "$previousAlias".${_quoteIdentifier(relation.references.first)}';
          case RelationType.manyToOne:
          case RelationType.oneToOne:
            // FK is on parent side (previous table)
            joinCondition =
                '"$alias".${_quoteIdentifier(relation.references.first)} = "$previousAlias".${_quoteIdentifier(relation.foreignKey)}';
          case RelationType.manyToMany:
            // M2M in subsequent position: junction table JOIN then target JOIN
            if (relation.joinTable == null ||
                relation.joinColumn == null ||
                relation.inverseJoinColumn == null) {
              return ('', [], []);
            }
            final junctionTable = _quoteIdentifier(relation.joinTable!);
            final junctionAlias = 'rp_jt$aliasCounter';
            aliasCounter++;
            joinClauses.add(
                'LEFT JOIN $junctionTable "$junctionAlias" ON "$junctionAlias".${_quoteIdentifier(relation.joinColumn!)} = "$previousAlias"."id"');
            joinCondition =
                '"$alias"."id" = "$junctionAlias".${_quoteIdentifier(relation.inverseJoinColumn!)}';
        }

        joinClauses.add('LEFT JOIN $targetTable "$alias" ON $joinCondition');
      }

      previousAlias = alias;
      currentModel = relation.targetModel;
    }

    if (fromTable == null || fromAlias == null || linkToBaseCondition == null) {
      return ('', [], []);
    }

    // Build WHERE clause for the deepest relation
    final (whereClause, whereVals, whereTypes) = _buildWhereClause(
      where,
      startIndex: paramIndex,
      modelName: currentModel,
      baseAlias: previousAlias,
    );
    values.addAll(whereVals);
    types.addAll(whereTypes);

    // Combine all parts into EXISTS subquery
    final joinClausesStr =
        joinClauses.isNotEmpty ? ' ${joinClauses.join(' ')}' : '';

    String fullWhere;
    if (whereClause.isNotEmpty) {
      fullWhere = '$whereClause AND $linkToBaseCondition';
    } else {
      fullWhere = linkToBaseCondition;
    }

    final existsClause =
        'EXISTS (SELECT 1 FROM $fromTable "$fromAlias"$joinClausesStr WHERE $fullWhere)';

    return (existsClause, values, types);
  }

  /// Build ORDER BY clause.
  ///
  /// Supports both simple and extended syntax:
  /// - Simple: `{'field': 'desc'}` or `{'field': 'asc'}`
  /// - Extended: `{'field': {'sort': 'desc', 'nulls': 'last'}}`
  /// - A generated `*OrderByInput`, or a list of any of these
  ///
  /// The `nulls` option is only supported on PostgreSQL/Supabase.
  /// On other databases, it is silently ignored.
  ///
  /// [baseAlias] - If provided, column names are prefixed with this alias
  ///   to disambiguate when JOINs are present.
  /// [resultColumns] - Names of the result that can be sorted by beside the
  ///   fields of the model.
  String _buildOrderByClause(dynamic orderBy,
      {String? baseAlias,
      String? modelName,
      Set<String> resultColumns = const {}}) {
    final clauses = <String>[];

    for (final entry in _orderByEntries(orderBy)) {
      if (baseAlias == null && !resultColumns.contains(entry.key)) {
        _refuseUnknownSortField(entry.key, modelName);
      }
      // Resolve @map-ed Dart field names to column names (pass-through for
      // keys that are already column names). Prefix with table alias if
      // baseAlias is provided.
      final resolvedField = _resolveColumnName(modelName, entry.key);
      final field = baseAlias != null
          ? '"$baseAlias".${_quoteIdentifier(resolvedField)}'
          : _quoteIdentifier(resolvedField);

      String direction;
      String? nullsPosition;

      // Direction and NULLS position are keywords, not values: they cannot be
      // bound as parameters, so only the known spellings may reach the SQL.
      if (entry.value is Map) {
        // Extended syntax: {sort: 'desc', nulls: 'last'}
        final options = entry.value as Map;
        direction = _entryDirection(entry.value, entry.key);
        nullsPosition = _nullsPosition(options['nulls'], entry.key);
      } else {
        // Simple syntax: 'desc' or 'asc'
        direction = _entryDirection(entry.value, entry.key);
      }

      var clause = '$field $direction';

      // Add NULLS positioning if specified and supported
      if (nullsPosition != null && _supportsNullsOrdering()) {
        clause += ' NULLS $nullsPosition';
      }

      clauses.add(clause);
    }

    return clauses.join(', ');
  }

  /// The (field, direction) entries of an `orderBy`, in order. Null, an empty
  /// list and an input with nothing set have none.
  ///
  /// Anything that cannot be read throws [InvalidFieldValueException]: skipping
  /// it would return the rows in an arbitrary order.
  List<MapEntry<String, dynamic>> _orderByEntries(dynamic orderBy) {
    if (orderBy == null) return const [];
    if (orderBy is List) {
      return [for (final item in orderBy) ..._orderByItem(item).entries];
    }
    return _orderByItem(orderBy).entries.toList();
  }

  Map<String, dynamic> _orderByItem(dynamic item) {
    if (item is Map<String, dynamic>) return item;
    if (item is Object && item is! Map && item is! Iterable) {
      // Generated order inputs share no type with the runtime, only `toJson`.
      dynamic json;
      try {
        json = (item as dynamic).toJson();
      } on NoSuchMethodError {
        json = null;
      }
      if (json is Map<String, dynamic>) {
        return {
          for (final entry in json.entries)
            if (entry.value != null) entry.key: entry.value,
        };
      }
    }
    throw InvalidFieldValueException(
      'Cannot sort by a value of type ${item.runtimeType}: `orderBy` takes a '
      'map such as {\'name\': \'desc\'}, a generated OrderByInput, or a list '
      'of these.',
      value: item,
      expectedType: 'Map<String, dynamic> | OrderByInput | List of these',
    );
  }

  /// Refuse a sort field that is not in the model, on SQLite only: it reads an
  /// unknown double-quoted name as text, so the rows would come back unsorted.
  /// The other databases report the unknown column themselves.
  void _refuseUnknownSortField(String field, String? modelName) {
    if (provider != 'sqlite' || modelName == null) return;
    final fields =
        (schema ?? schemaRegistry).getModel(modelName)?.scalarFields ??
            const [];
    if (fields.isEmpty || fields.any((f) => f.name == field)) return;
    // SQLite column names ignore case, and every table can have a row id.
    final column = field.toLowerCase();
    if (const {'rowid', 'oid', '_rowid_'}.contains(column) ||
        fields.any((f) => f.columnName.toLowerCase() == column)) {
      return;
    }
    throw InvalidFieldValueException(
      'Cannot sort $modelName by "$field": the model has no such field.',
      value: field,
      expectedType: 'a field of $modelName',
    );
  }

  /// Map a sort direction to its SQL keyword.
  ///
  /// Accepts `'asc'` / `'desc'` (any case) or an enum whose `name` is one of
  /// those (the generated `SortOrder`). Anything else throws
  /// [InvalidFieldValueException] instead of being written into the statement
  /// or silently treated as ascending.
  String _sortDirection(Object? value, String field) {
    final raw = value is Enum ? value.name : value;
    if (raw is String) {
      switch (raw.toLowerCase()) {
        case 'asc':
          return 'ASC';
        case 'desc':
          return 'DESC';
      }
    }
    throw InvalidFieldValueException(
      'Invalid sort direction for "$field": expected "asc" or "desc".',
      field: field,
      value: value,
      expectedType: 'asc | desc',
    );
  }

  /// Direction keyword for one `orderBy` entry, in either the simple form
  /// (`'desc'`) or the extended form (`{sort: 'desc', nulls: 'last'}`). The
  /// extended form defaults to ascending when `sort` is left out.
  String _entryDirection(Object? value, String field) {
    if (value is Map) {
      final unknown =
          value.keys.where((key) => key != 'sort' && key != 'nulls');
      if (unknown.isNotEmpty) {
        throw InvalidFieldValueException(
          'Unknown key "${unknown.join('", "')}" in the sort of "$field": only '
          '"sort" and "nulls" are supported there.',
          value: value,
          expectedType: '{sort, nulls}',
        );
      }
      final sort = value['sort'];
      return sort == null ? 'ASC' : _sortDirection(sort, field);
    }
    return _sortDirection(value, field);
  }

  /// Map a NULLS position to its SQL keyword (`FIRST` / `LAST`), or null when
  /// none was requested. Anything else throws [InvalidFieldValueException].
  String? _nullsPosition(Object? value, String field) {
    if (value == null) return null;
    final raw = value is Enum ? value.name : value;
    if (raw is String) {
      switch (raw.toLowerCase()) {
        case 'first':
          return 'FIRST';
        case 'last':
          return 'LAST';
      }
    }
    throw InvalidFieldValueException(
      'Invalid nulls position for "$field": expected "first" or "last".',
      field: field,
      value: value,
      expectedType: 'first | last',
    );
  }

  /// Check if the database provider supports NULLS FIRST/LAST ordering.
  bool _supportsNullsOrdering() {
    return provider == 'postgresql' || provider == 'supabase';
  }

  static const _jsonOnlyKeys = {
    'path',
    'string_contains',
    'string_starts_with',
    'string_ends_with',
    'array_contains',
  };

  /// A filter map targets a JSON(B) column when it carries a `path` or any
  /// JSON-specific operator.
  bool _isJsonFilter(Map<String, dynamic> value) =>
      value.keys.any(_jsonOnlyKeys.contains);

  /// Build a PostgreSQL JSON(B) condition from a Prisma-style JSON filter.
  ///
  /// `path` (a list of keys) navigates into the column via `#>`/`#>>`; the
  /// remaining operators compare the addressed value. Without a `path` the
  /// operators apply to the column itself.
  (String, List<dynamic>, List<ArgType>) _buildJsonCondition(
    String columnName,
    Map<String, dynamic> filter,
    int startIndex, {
    required String field,
    String? modelName,
  }) {
    if (provider != 'postgresql' && provider != 'supabase') {
      throw UnsupportedError(
        'JSON filters are only supported on PostgreSQL/Supabase.',
      );
    }

    var paramIndex = startIndex;
    final values = <dynamic>[];
    final types = <ArgType>[];
    final parts = <String>[];

    // Address the target: `col #> $1::text[]` (jsonb) or `col #>> $1::text[]` (text).
    final path = filter['path'];
    if (path is! List && filter.containsKey('path')) {
      throw ArgumentError(
        'The JSON filter `path` must be a list of keys, got: $path.',
      );
    }
    final hasPath = path is List && path.isNotEmpty;
    String? pathPlaceholder;
    String getPathPlaceholder() {
      if (pathPlaceholder != null) return pathPlaceholder!;
      pathPlaceholder = '${_placeholder(paramIndex++)}::text[]';
      values.add(path.map((e) => e.toString()).toList());
      types.add(ArgType.unknown);
      return pathPlaceholder!;
    }

    String jsonbExpr() =>
        !hasPath ? columnName : '$columnName #> ${getPathPlaceholder()}';
    String textExpr() => !hasPath
        ? '$columnName #>> \'{}\''
        : '$columnName #>> ${getPathPlaceholder()}';

    for (final entry in filter.entries) {
      if (entry.value == null && entry.key.startsWith('string_')) {
        throw EmptyFilterException.forFilter(field, model: modelName);
      }
      switch (entry.key) {
        case 'path':
          break; // addressing only
        case 'isNull':
        case 'isNotNull':
          // SQL NULL: the column is NULL or the path is absent. A stored JSON
          // `null` is a value; `equals: null` matches it.
          parts.add(_nullCheck(
              '(${jsonbExpr()})', entry.key, entry.value, field,
              modelName: modelName));
          break;
        case 'equals':
          parts.add('${jsonbExpr()} = ${_placeholder(paramIndex++)}::jsonb');
          values.add(jsonEncode(entry.value));
          types.add(ArgType.string);
          break;
        case 'string_contains':
          parts.add('${textExpr()} LIKE ${_placeholder(paramIndex++)}');
          values.add('%${entry.value}%');
          types.add(ArgType.string);
          break;
        case 'string_starts_with':
          parts.add('${textExpr()} LIKE ${_placeholder(paramIndex++)}');
          values.add('${entry.value}%');
          types.add(ArgType.string);
          break;
        case 'string_ends_with':
          parts.add('${textExpr()} LIKE ${_placeholder(paramIndex++)}');
          values.add('%${entry.value}');
          types.add(ArgType.string);
          break;
        case 'array_contains':
          parts.add('${jsonbExpr()} @> ${_placeholder(paramIndex++)}::jsonb');
          values.add(jsonEncode(entry.value));
          types.add(ArgType.string);
          break;
        case 'lt':
        case 'lte':
        case 'gt':
        case 'gte':
          const ops = {'lt': '<', 'lte': '<=', 'gt': '>', 'gte': '>='};
          parts.add(
              '(${textExpr()})::numeric ${ops[entry.key]} ${_placeholder(paramIndex++)}');
          values.add(entry.value);
          types.add(_inferArgType(entry.value));
          break;
        default:
          throw ArgumentError(
            'Unknown JSON filter operator "${entry.key}".',
          );
      }
    }

    // A `path` alone addresses a value without comparing it.
    if (parts.isEmpty) return ('', const [], const []);
    final clause = parts.length == 1 ? parts.first : '(${parts.join(' AND ')})';
    return (clause, values, types);
  }

  /// Build a keyset predicate for cursor pagination from the `cursor` value and
  /// the `orderBy` sequence. Inclusive of the cursor row (Prisma pairs this with
  /// `skip: 1` to exclude it). Fields are ordered by `orderBy`; any cursor field
  /// absent from `orderBy` is appended ascending so it still bounds the scan.
  ///
  /// For orderBy `[a ASC, b DESC]` and cursor `{a, b}` this yields the canonical
  /// expansion `(a > ?) OR (a = ? AND b <= ?)`.
  (String, List<dynamic>, List<ArgType>) _buildCursorClause(
    Map<String, dynamic> cursor,
    dynamic orderBy, {
    String? modelName,
    String? baseAlias,
    int startIndex = 1,
  }) {
    // Order the cursor fields by the orderBy sequence; append leftovers asc.
    final ordered = <(String, bool)>[];
    for (final MapEntry(key: field, :value) in _orderByEntries(orderBy)) {
      if (cursor.containsKey(field)) {
        ordered.add((field, _entryDirection(value, field) == 'DESC'));
      }
    }
    for (final field in cursor.keys) {
      if (!ordered.any((o) => o.$1 == field)) ordered.add((field, false));
    }
    if (ordered.isEmpty) return ('', const [], const []);

    String col(String field) {
      final resolved = _resolveColumnName(modelName, field);
      return baseAlias != null
          ? '"$baseAlias".${_quoteIdentifier(resolved)}'
          : _quoteIdentifier(resolved);
    }

    var paramIndex = startIndex;
    final values = <dynamic>[];
    final types = <ArgType>[];
    final disjuncts = <String>[];

    for (var i = 0; i < ordered.length; i++) {
      final terms = <String>[];
      // Equalities for all fields before position i.
      for (var j = 0; j < i; j++) {
        terms.add('${col(ordered[j].$1)} = ${_placeholder(paramIndex++)}');
        values.add(cursor[ordered[j].$1]);
        types.add(_inferArgType(cursor[ordered[j].$1]));
      }
      // Comparison at position i: strict except the final field is inclusive.
      final desc = ordered[i].$2;
      final isLast = i == ordered.length - 1;
      final op = desc ? (isLast ? '<=' : '<') : (isLast ? '>=' : '>');
      terms.add('${col(ordered[i].$1)} $op ${_placeholder(paramIndex++)}');
      values.add(cursor[ordered[i].$1]);
      types.add(_inferArgType(cursor[ordered[i].$1]));

      disjuncts
          .add(terms.length == 1 ? terms.first : '(${terms.join(' AND ')})');
    }

    final clause =
        disjuncts.length == 1 ? disjuncts.first : '(${disjuncts.join(' OR ')})';
    return (clause, values, types);
  }

  /// Get placeholder syntax for the database provider.
  String _placeholder(int index) {
    switch (provider) {
      case 'postgresql':
      case 'supabase':
        return '\$$index';
      case 'sqlite':
      case 'mysql':
        return '?';
      default:
        return '?';
    }
  }

  /// Quote identifier (table/column name).
  String _quoteIdentifier(String name) {
    switch (provider) {
      case 'postgresql':
      case 'supabase':
        return '"${name.replaceAll('"', '""')}"';
      case 'mysql':
        return '`${name.replaceAll('`', '``')}`';
      case 'sqlite':
        return '"${name.replaceAll('"', '""')}"';
      default:
        return '"${name.replaceAll('"', '""')}"';
    }
  }

  /// Infer argument type from value.
  ArgType _inferArgType(dynamic value) {
    if (value == null) return ArgType.unknown;
    if (value is int) return ArgType.int64;
    if (value is double) return ArgType.double;
    if (value is bool) return ArgType.boolean;
    if (value is String) {
      // Try to detect special types
      if (_isIso8601DateTime(value)) return ArgType.dateTime;
      return ArgType.string;
    }
    if (value is DateTime) return ArgType.dateTime;
    if (value is List<int>) return ArgType.bytes;
    return ArgType.unknown;
  }

  /// Check if string is ISO 8601 DateTime.
  ///
  /// Uses a strict pattern check before attempting to parse, since
  /// Dart's DateTime.parse is too lenient and accepts plain numbers.
  bool _isIso8601DateTime(String value) {
    // ISO 8601 patterns: YYYY-MM-DD, YYYY-MM-DDTHH:MM:SS, etc.
    // Must contain dashes or "T" to be a date/datetime, not just a number.
    // Valid examples: "2025-01-15", "2025-01-15T10:30:00", "2025-01-15T10:30:00.000Z"
    // Invalid examples: "1234567890" (phone), "987654321" (number)

    // Quick check: must contain a dash to be a date
    if (!value.contains('-')) return false;

    // Must start with 4 digits (year) followed by a dash
    if (!_yearPattern.hasMatch(value)) return false;

    try {
      final parsed = DateTime.parse(value);
      // Sanity check: year should be reasonable (1000-9999)
      if (parsed.year < 1000 || parsed.year > 9999) return false;
      return true;
    } catch (_) {
      return false;
    }
  }
}

/// Marker class for raw SQL expressions in data values.
/// Used internally to insert database functions like gen_random_uuid(), NOW().
class _RawSql {
  final String sql;
  const _RawSql(this.sql);
}
