/// Delegate generator using code_builder for type-safe AST generation.
///
/// Replaces StringBuffer-based delegate_generator.dart with code_builder
/// for structured class/method generation and dart_style auto-formatting.
// ignore_for_file: prefer_const_constructors
library;

import 'package:code_builder/code_builder.dart';
import 'package:dart_style/dart_style.dart';
import 'package:prisma_flutter_connector/src/generator/prisma_parser.dart';
import 'package:prisma_flutter_connector/src/generator/string_utils.dart';

/// Generates delegate classes using code_builder AST.
class CbDelegateGenerator {
  final PrismaSchema schema;
  final bool serverMode;
  late final _formatter =
      DartFormatter(languageVersion: DartFormatter.latestLanguageVersion);

  CbDelegateGenerator(this.schema, {this.serverMode = false});

  /// Generate delegate class for a single model.
  String generateDelegate(PrismaModel model) {
    final modelName = model.name;
    final runtimeImport = serverMode ? 'runtime_server.dart' : 'runtime.dart';

    final library = Library((b) => b
      ..directives.addAll([
        Directive.import('package:prisma_flutter_connector/$runtimeImport'),
        Directive.import('../models/${toSnakeCase(modelName)}.dart'),
      ])
      ..body.addAll([
        _buildDelegateClass(model,
            hasUniqueFields: model.fields
                    .any((f) => (f.isId || f.isUnique) && !f.isRelation) ||
                model.compositeUniques.isNotEmpty,
            relationFields: model.fields
                .where((f) => f.isRelation)
                .map((f) => f.name)
                .toList()),
        Code('''
// ignore: unused_element
extension _${modelName}ExecutorMutationAsMap on BaseExecutor {
  Future<Map<String, dynamic>?> executeMutationAsMap(JsonQuery query) =>
      executeQueryAsSingleMap(query);
}
'''),
      ]));

    final emitter = DartEmitter(useNullSafetySyntax: true);
    return _formatter.format('${library.accept(emitter)}');
  }

  Class _buildDelegateClass(PrismaModel model,
      {required bool hasUniqueFields, required List<String> relationFields}) {
    final modelName = model.name;
    final tableName = model.tableName;
    final relLiteral = relationFields.isEmpty
        ? 'const <String>{}'
        : '{${relationFields.map((n) => "'$n'").join(', ')}}';
    return Class((b) => b
      ..name = '${modelName}Delegate'
      ..docs.addAll([
        '/// Delegate for $modelName operations',
        '/// Provides type-safe CRUD operations using database adapters',
      ])
      ..fields.add(Field((f) => f
        ..name = '_executor'
        ..type = refer('BaseExecutor')
        ..modifier = FieldModifier.final$))
      ..constructors.add(Constructor((c) => c
        ..requiredParameters.add(Parameter((p) => p
          ..name = '_executor'
          ..toThis = true))))
      ..methods.addAll([
        // Models without any unique scalar field (e.g. composite @@id only)
        // have no WhereUniqueInput, so unique-keyed methods are omitted
        if (hasUniqueFields) _findUnique(modelName, tableName),
        if (hasUniqueFields) _findUniqueOrThrow(modelName),
        _findFirst(modelName, tableName),
        _findFirstOrThrow(modelName),
        _findMany(modelName, tableName, hasUniqueFields),
        _findManyProjected(modelName, tableName, hasUniqueFields),
        _findFirstProjected(modelName, tableName),
        _create(modelName, tableName, relLiteral),
        _createMany(modelName, tableName),
        _createManyAndReturn(modelName, tableName),
        if (hasUniqueFields) _update(model, relLiteral),
        if (hasUniqueFields) _upsert(modelName, tableName),
        _updateMany(modelName, tableName),
        if (hasUniqueFields) _delete(modelName, tableName),
        _deleteMany(modelName, tableName),
        _count(modelName, tableName),
        _groupBy(modelName, tableName),
        _aggregate(modelName, tableName),
        _normalizeForJson(),
        if (hasUniqueFields) _whereUniqueToJson(modelName),
        _whereToJson(modelName),
        _orderByToJson(modelName),
      ]));
  }

  Method _findUnique(String m, String t) => Method((b) => b
    ..name = 'findUnique'
    ..docs.add('/// Find a single $m by unique field(s)')
    ..modifier = MethodModifier.async
    ..returns = refer('Future<$m?>')
    ..optionalParameters.addAll([
      Parameter((p) => p
        ..name = 'where'
        ..named = true
        ..required = true
        ..type = refer('${m}WhereUniqueInput')),
      Parameter((p) => p
        ..name = 'include'
        ..named = true
        ..type = refer('${m}Include?')),
    ])
    ..body = Code('''
      final queryBuilder = JsonQueryBuilder()
          .model('$t')
          .action(QueryAction.findUnique)
          .where(_whereUniqueToJson(where, 'findUnique'));

      if (include != null) queryBuilder.include(include.toJson());

      final result = await _executor.executeQueryAsSingleMap(queryBuilder.build());
      return result != null ? $m.fromJson(_normalizeForJson(result)) : null;
    '''));

  Method _findUniqueOrThrow(String m) => Method((b) => b
    ..name = 'findUniqueOrThrow'
    ..docs.add('/// Find a single $m or throw if not found')
    ..modifier = MethodModifier.async
    ..returns = refer('Future<$m>')
    ..optionalParameters.addAll([
      Parameter((p) => p
        ..name = 'where'
        ..named = true
        ..required = true
        ..type = refer('${m}WhereUniqueInput')),
      Parameter((p) => p
        ..name = 'include'
        ..named = true
        ..type = refer('${m}Include?')),
    ])
    ..body = Code('''
      final result = await findUnique(where: where, include: include);
      if (result == null) {
        throw Exception('$m not found');
      }
      return result;
    '''));

  Method _findFirst(String m, String t) => Method((b) => b
    ..name = 'findFirst'
    ..docs.add('/// Find the first $m matching criteria')
    ..modifier = MethodModifier.async
    ..returns = refer('Future<$m?>')
    ..optionalParameters.addAll([
      Parameter((p) => p
        ..name = 'where'
        ..named = true
        ..type = refer('${m}WhereInput?')),
      Parameter((p) => p
        ..name = 'orderBy'
        ..named = true
        ..type = refer('${m}OrderByInput?')),
      Parameter((p) => p
        ..name = 'include'
        ..named = true
        ..type = refer('${m}Include?')),
    ])
    ..body = Code('''
      final queryBuilder = JsonQueryBuilder()
          .model('$t')
          .action(QueryAction.findFirst);

      if (where != null) queryBuilder.where(_whereToJson(where));
      if (orderBy != null) queryBuilder.orderBy(_orderByToJson(orderBy));
      if (include != null) queryBuilder.include(include.toJson());

      final result = await _executor.executeQueryAsSingleMap(queryBuilder.build());
      return result != null ? $m.fromJson(_normalizeForJson(result)) : null;
    '''));

  Method _findFirstOrThrow(String m) => Method((b) => b
    ..name = 'findFirstOrThrow'
    ..docs.add('/// Find the first $m matching criteria, or throw if none')
    ..modifier = MethodModifier.async
    ..returns = refer('Future<$m>')
    ..optionalParameters.addAll([
      Parameter((p) => p
        ..name = 'where'
        ..named = true
        ..type = refer('${m}WhereInput?')),
      Parameter((p) => p
        ..name = 'orderBy'
        ..named = true
        ..type = refer('${m}OrderByInput?')),
      Parameter((p) => p
        ..name = 'include'
        ..named = true
        ..type = refer('${m}Include?')),
    ])
    ..body = Code('''
      final result =
          await findFirst(where: where, orderBy: orderBy, include: include);
      if (result == null) {
        throw Exception('$m not found');
      }
      return result;
    '''));

  Method _findMany(String m, String t, bool hasUniqueFields) => Method((b) => b
    ..name = 'findMany'
    ..docs.add('/// Find multiple ${m}s with optional filters')
    ..modifier = MethodModifier.async
    ..returns = refer('Future<List<$m>>')
    ..optionalParameters.addAll([
      Parameter((p) => p
        ..name = 'where'
        ..named = true
        ..type = refer('${m}WhereInput?')),
      Parameter((p) => p
        ..name = 'orderBy'
        ..named = true
        ..type = refer('dynamic')),
      Parameter((p) => p
        ..name = 'take'
        ..named = true
        ..type = refer('int?')),
      Parameter((p) => p
        ..name = 'skip'
        ..named = true
        ..type = refer('int?')),
      Parameter((p) => p
        ..name = 'include'
        ..named = true
        ..type = refer('${m}Include?')),
      Parameter((p) => p
        ..name = 'includeRequired'
        ..named = true
        ..type = refer('Map<String, dynamic>?')),
      Parameter((p) => p
        ..name = 'selectFields'
        ..named = true
        ..type = refer('List<String>?')),
      Parameter((p) => p
        ..name = 'distinct'
        ..named = true
        ..type = refer('bool?')),
      Parameter((p) => p
        ..name = 'distinctFields'
        ..named = true
        ..type = refer('List<String>?')),
      if (hasUniqueFields)
        Parameter((p) => p
          ..name = 'cursor'
          ..named = true
          ..type = refer('${m}WhereUniqueInput?')),
    ])
    ..body = Code('''
      final queryBuilder = JsonQueryBuilder()
          .model('$t')
          .action(QueryAction.findMany);

      if (where != null) queryBuilder.where(_whereToJson(where));
      if (orderBy is Map<String, dynamic>) queryBuilder.orderBy(orderBy);
      if (orderBy is List) queryBuilder.orderBy(orderBy);
      if (orderBy is ${m}OrderByInput) queryBuilder.orderBy(_orderByToJson(orderBy));
      if (take != null) queryBuilder.take(take);
      if (skip != null) queryBuilder.skip(skip);
      ${hasUniqueFields ? 'if (cursor != null) queryBuilder.cursor(_whereUniqueToJson(cursor));' : ''}
      if (include != null) queryBuilder.include(include.toJson());
      if (includeRequired != null) queryBuilder.includeRequired(includeRequired);
      if (selectFields != null) queryBuilder.selectFields(selectFields);
      if (distinct == true) queryBuilder.distinct(distinctFields);

      final results = await _executor.executeQueryAsMaps(queryBuilder.build());
      return results.map((json) => $m.fromJson(_normalizeForJson(json))).toList();
    '''));

  /// Fully-typed projection finder: typed where/include/select/distinct with
  /// Map rows out (projected/computed rows never hydrate typed models).
  Method _findManyProjected(String m, String t, bool hasUniqueFields) =>
      Method((b) => b
        ..name = 'findManyProjected'
        ..docs.addAll([
          '/// Find multiple ${m}s as projected rows (maps).',
          '///',
          '/// Typed inputs; `Map` rows out — use for scalar projection',
          '/// (`select:`/`distinctOn:`), computed correlated subqueries, and',
          '/// include-with-select. Rows may be partial, so they are not',
          '/// hydrated into typed models.',
        ])
        ..modifier = MethodModifier.async
        ..returns = refer('Future<List<Map<String, dynamic>>>')
        ..optionalParameters.addAll([
          Parameter((p) => p
            ..name = 'where'
            ..named = true
            ..type = refer('${m}WhereInput?')),
          Parameter((p) => p
            ..name = 'orderBy'
            ..named = true
            ..type = refer('dynamic')),
          Parameter((p) => p
            ..name = 'take'
            ..named = true
            ..type = refer('int?')),
          Parameter((p) => p
            ..name = 'skip'
            ..named = true
            ..type = refer('int?')),
          if (hasUniqueFields)
            Parameter((p) => p
              ..name = 'cursor'
              ..named = true
              ..type = refer('${m}WhereUniqueInput?')),
          Parameter((p) => p
            ..name = 'include'
            ..named = true
            ..type = refer('${m}Include?')),
          Parameter((p) => p
            ..name = 'select'
            ..named = true
            ..type = refer('List<${m}ScalarField>?')),
          Parameter((p) => p
            ..name = 'computed'
            ..named = true
            ..type = refer('Map<String, ComputedField>?')),
          Parameter((p) => p
            ..name = 'distinct'
            ..named = true
            ..type = refer('bool?')),
          Parameter((p) => p
            ..name = 'distinctOn'
            ..named = true
            ..type = refer('List<${m}ScalarField>?')),
        ])
        ..body = Code('''
      final queryBuilder = JsonQueryBuilder()
          .model('$t')
          .action(QueryAction.findMany);

      if (where != null) queryBuilder.where(_whereToJson(where));
      if (orderBy is Map<String, dynamic>) queryBuilder.orderBy(orderBy);
      if (orderBy is List) queryBuilder.orderBy(orderBy);
      if (orderBy is ${m}OrderByInput) queryBuilder.orderBy(_orderByToJson(orderBy));
      if (take != null) queryBuilder.take(take);
      if (skip != null) queryBuilder.skip(skip);
      ${hasUniqueFields ? 'if (cursor != null) queryBuilder.cursor(_whereUniqueToJson(cursor));' : ''}
      if (include != null) queryBuilder.include(include.toJson());
      if (select != null && select.isNotEmpty) {
        queryBuilder.selectFields([for (final f in select) f.fieldName]);
      }
      if (computed != null) queryBuilder.computed(computed);
      if (distinct == true || (distinctOn != null && distinctOn.isNotEmpty)) {
        queryBuilder.distinct(
          distinctOn == null || distinctOn.isEmpty
              ? null
              : [for (final f in distinctOn) f.fieldName],
        );
      }

      return await _executor.executeQueryAsMaps(queryBuilder.build());
    '''));

  /// findFirst variant of [_findManyProjected].
  Method _findFirstProjected(String m, String t) => Method((b) => b
    ..name = 'findFirstProjected'
    ..docs.addAll([
      '/// Find the first $m as a projected row (map). See findManyProjected.',
    ])
    ..modifier = MethodModifier.async
    ..returns = refer('Future<Map<String, dynamic>?>')
    ..optionalParameters.addAll([
      Parameter((p) => p
        ..name = 'where'
        ..named = true
        ..type = refer('${m}WhereInput?')),
      Parameter((p) => p
        ..name = 'orderBy'
        ..named = true
        ..type = refer('dynamic')),
      Parameter((p) => p
        ..name = 'include'
        ..named = true
        ..type = refer('${m}Include?')),
      Parameter((p) => p
        ..name = 'select'
        ..named = true
        ..type = refer('List<${m}ScalarField>?')),
      Parameter((p) => p
        ..name = 'computed'
        ..named = true
        ..type = refer('Map<String, ComputedField>?')),
    ])
    ..body = Code('''
      final queryBuilder = JsonQueryBuilder()
          .model('$t')
          .action(QueryAction.findFirst);

      if (where != null) queryBuilder.where(_whereToJson(where));
      if (orderBy is Map<String, dynamic>) queryBuilder.orderBy(orderBy);
      if (orderBy is List) queryBuilder.orderBy(orderBy);
      if (orderBy is ${m}OrderByInput) queryBuilder.orderBy(_orderByToJson(orderBy));
      if (include != null) queryBuilder.include(include.toJson());
      if (select != null && select.isNotEmpty) {
        queryBuilder.selectFields([for (final f in select) f.fieldName]);
      }
      if (computed != null) queryBuilder.computed(computed);

      return await _executor.executeQueryAsSingleMap(queryBuilder.build());
    '''));

  Method _create(String m, String t, String relLiteral) => Method((b) => b
    ..name = 'create'
    ..docs.add('/// Create a new $m')
    ..modifier = MethodModifier.async
    ..returns = refer('Future<$m>')
    ..optionalParameters.add(Parameter((p) => p
      ..name = 'data'
      ..named = true
      ..required = true
      ..type = refer('Create${m}Input')))
    ..body = Code('''
      final data0 = data.toJson();
      final query = JsonQueryBuilder()
          .model('$t')
          .action(QueryAction.create)
          .data(data0)
          .build();

      const relationFields = $relLiteral;
      if (data0.keys.any(relationFields.contains)) {
        final row = await _executor.executeMutationWithRelationsReturning(query);
        if (row == null) {
          throw Exception('Failed to create $m');
        }
        return $m.fromJson(_normalizeForJson(row));
      }

      final result = await _executor.executeQueryAsSingleMap(query);
      if (result == null) {
        throw Exception('Failed to create $m');
      }
      return $m.fromJson(_normalizeForJson(result));
    '''));

  Method _createMany(String m, String t) => Method((b) => b
    ..name = 'createMany'
    ..docs.add('/// Create multiple ${m}s')
    ..modifier = MethodModifier.async
    ..returns = refer('Future<int>')
    ..optionalParameters.addAll([
      Parameter((p) => p
        ..name = 'data'
        ..named = true
        ..required = true
        ..type = refer('List<Create${m}Input>')),
      Parameter((p) => p
        ..name = 'skipDuplicates'
        ..named = true
        ..type = refer('bool?')),
    ])
    ..body = Code('''
      final queryBuilder = JsonQueryBuilder()
          .model('$t')
          .action(QueryAction.createMany)
          .data({'data': data.map((d) => d.toJson()).toList()});
      if (skipDuplicates == true) queryBuilder.skipDuplicates();

      return await _executor.executeMutation(queryBuilder.build());
    '''));

  Method _createManyAndReturn(String m, String t) => Method((b) => b
    ..name = 'createManyAndReturn'
    ..docs.add('/// Create multiple ${m}s and return the created rows')
    ..modifier = MethodModifier.async
    ..returns = refer('Future<List<$m>>')
    ..optionalParameters.addAll([
      Parameter((p) => p
        ..name = 'data'
        ..named = true
        ..required = true
        ..type = refer('List<Create${m}Input>')),
      Parameter((p) => p
        ..name = 'skipDuplicates'
        ..named = true
        ..type = refer('bool?')),
    ])
    ..body = Code('''
      final queryBuilder = JsonQueryBuilder()
          .model('$t')
          .action(QueryAction.createManyAndReturn)
          .data({'data': data.map((d) => d.toJson()).toList()});
      if (skipDuplicates == true) queryBuilder.skipDuplicates();

      final results = await _executor.executeQueryAsMaps(queryBuilder.build());
      return results.map((json) => $m.fromJson(_normalizeForJson(json))).toList();
    '''));

  String _extractFieldFromUpdatedRow(PrismaField f, {required bool required}) {
    final raw = f.dbName != null
        ? "(updatedRow['${f.dbName}'] ?? updatedRow['${f.name}'])"
        : "updatedRow['${f.name}']";
    return switch (f.type) {
      'String' => required ? '$raw as String' : '$raw as String?',
      'Int' => required ? '($raw as num).toInt()' : '($raw as num?)?.toInt()',
      'BigInt' => required
          ? 'BigInt.parse($raw.toString())'
          : '($raw != null ? BigInt.parse($raw.toString()) : null)',
      'Float' || 'Decimal' => required
          ? '($raw is num ? ($raw as num).toDouble() : double.parse($raw.toString()))'
          : '($raw != null ? ($raw is num ? ($raw as num).toDouble() : double.parse($raw.toString())) : null)',
      'Boolean' => required ? '$raw as bool' : '$raw as bool?',
      'DateTime' => required
          ? '($raw is DateTime ? $raw as DateTime : DateTime.parse($raw as String))'
          : '($raw != null ? ($raw is DateTime ? $raw as DateTime : DateTime.parse($raw as String)) : null)',
      _ => schema.enums.any((e) => e.name == f.type)
          ? (required
              ? '${f.type}.values.firstWhere((e) => e.toJson() == $raw)'
              : '($raw != null ? ${f.type}.values.firstWhere((e) => e.toJson() == $raw) : null)')
          : raw,
    };
  }

  String _pkWhereUniqueFromUpdated(PrismaModel model) {
    final m = model.name;
    final idField =
        model.fields.where((f) => f.isId && !f.isRelation).firstOrNull;
    if (idField != null) {
      final extracted = _extractFieldFromUpdatedRow(idField, required: false);
      return '${m}WhereUniqueInput(${idField.name}: $extracted)';
    }
    final compositeKey = model.compositeId.isNotEmpty
        ? model.compositeId
        : (model.compositeUniques.isNotEmpty
            ? model.compositeUniques.first
            : null);
    if (compositeKey != null && compositeKey.length > 1) {
      final paramName = compositeKey.join('_');
      final compoundClass =
          '$m${compositeKey.map((k) => k[0].toUpperCase() + k.substring(1)).join()}CompoundUnique';
      final args = compositeKey.map((fieldName) {
        final f = model.fields.firstWhere((mf) => mf.name == fieldName);
        final extracted = _extractFieldFromUpdatedRow(f, required: true);
        return '$fieldName: $extracted';
      }).join(', ');
      return '${m}WhereUniqueInput($paramName: $compoundClass($args))';
    }
    final uniqueField =
        model.fields.where((f) => f.isUnique && !f.isRelation).firstOrNull;
    if (uniqueField != null) {
      final extracted =
          _extractFieldFromUpdatedRow(uniqueField, required: false);
      return '${m}WhereUniqueInput(${uniqueField.name}: $extracted)';
    }
    return 'where';
  }

  Method _update(PrismaModel model, String relLiteral) {
    final m = model.name;
    final t = model.tableName;
    final pkWhereUnique = _pkWhereUniqueFromUpdated(model);
    final supportsUpdateReturning = schema.datasourceProvider == 'postgresql' ||
        schema.datasourceProvider == 'supabase';
    final mutationBlock = supportsUpdateReturning
        ? '''
      const relationFields = $relLiteral;
      final Map<String, dynamic>? updatedRow;
      if (data0.keys.any(relationFields.contains)) {
        updatedRow =
            await _executor.executeMutationWithRelationsReturning(query);
      } else {
        updatedRow = await _executor.executeMutationAsMap(query);
      }
      if (updatedRow == null) {
        throw Exception('$m not found');
      }
      if (include != null) {
        return await findUniqueOrThrow(
          where: $pkWhereUnique,
          include: include,
        );
      }
      return $m.fromJson(_normalizeForJson(updatedRow));'''
        : '''
      final existing = await findUniqueOrThrow(where: where);
      final updatedRow = <String, dynamic>{...existing.toJson(), ...data0};
      const relationFields = $relLiteral;
      if (data0.keys.any(relationFields.contains)) {
        await _executor.executeMutationWithRelations(query);
      } else {
        final affected = await _executor.executeMutation(query);
        if (affected == 0) {
          throw Exception('$m not found');
        }
      }
      return await findUniqueOrThrow(
        where: $pkWhereUnique,
        include: include,
      );''';

    return Method((b) => b
      ..name = 'update'
      ..docs.add('/// Update a $m')
      ..modifier = MethodModifier.async
      ..returns = refer('Future<$m>')
      ..optionalParameters.addAll([
        Parameter((p) => p
          ..name = 'where'
          ..named = true
          ..required = true
          ..type = refer('${m}WhereUniqueInput')),
        Parameter((p) => p
          ..name = 'data'
          ..named = true
          ..required = true
          ..type = refer('Update${m}Input')),
        Parameter((p) => p
          ..name = 'setNull'
          ..named = true
          ..type = refer('List<${m}ScalarField>?')),
        Parameter((p) => p
          ..name = 'include'
          ..named = true
          ..type = refer('${m}Include?')),
      ])
      ..body = Code('''
      final data0 = data.toJson();
      // Explicit null-clears: typed inputs drop null fields, so fields to be
      // set to NULL are listed here and injected as explicit nulls.
      if (setNull != null) {
        for (final f in setNull) {
          data0[f.fieldName] = null;
        }
      }
      final query = JsonQueryBuilder()
          .model('$t')
          .action(QueryAction.update)
          .where(_whereUniqueToJson(where, 'update'))
          .data(data0)
          .build();

$mutationBlock
    '''));
  }

  Method _upsert(String m, String t) => Method((b) => b
    ..name = 'upsert'
    ..docs.add('/// Create a $m, or update it if the unique key already exists')
    ..modifier = MethodModifier.async
    ..returns = refer('Future<$m>')
    ..optionalParameters.addAll([
      Parameter((p) => p
        ..name = 'where'
        ..named = true
        ..required = true
        ..type = refer('${m}WhereUniqueInput')),
      Parameter((p) => p
        ..name = 'create'
        ..named = true
        ..required = true
        ..type = refer('Create${m}Input')),
      Parameter((p) => p
        ..name = 'update'
        ..named = true
        ..required = true
        ..type = refer('Update${m}Input')),
    ])
    ..body = Code('''
      final query = JsonQueryBuilder()
          .model('$t')
          .action(QueryAction.upsert)
          .where(_whereUniqueToJson(where, 'upsert'))
          .data({'create': create.toJson(), 'update': update.toJson()})
          .build();

      final result = await _executor.executeQueryAsSingleMap(query);
      if (result == null) {
        throw Exception('Failed to upsert $m');
      }
      return $m.fromJson(_normalizeForJson(result));
    '''));

  Method _updateMany(String m, String t) => Method((b) => b
    ..name = 'updateMany'
    ..docs.add('/// Update multiple ${m}s')
    ..modifier = MethodModifier.async
    ..returns = refer('Future<int>')
    ..optionalParameters.addAll([
      Parameter((p) => p
        ..name = 'where'
        ..named = true
        ..required = true
        ..type = refer('${m}WhereInput')),
      Parameter((p) => p
        ..name = 'data'
        ..named = true
        ..required = true
        ..type = refer('Update${m}Input')),
      Parameter((p) => p
        ..name = 'setNull'
        ..named = true
        ..type = refer('List<${m}ScalarField>?')),
    ])
    ..body = Code('''
      final data0 = data.toJson();
      if (setNull != null) {
        for (final f in setNull) {
          data0[f.fieldName] = null;
        }
      }
      final query = JsonQueryBuilder()
          .model('$t')
          .action(QueryAction.updateMany)
          .where(_whereToJson(where))
          .data(data0)
          .build();

      return await _executor.executeMutation(query);
    '''));

  Method _delete(String m, String t) => Method((b) => b
    ..name = 'delete'
    ..docs.add('/// Delete a $m')
    ..modifier = MethodModifier.async
    ..returns = refer('Future<$m>')
    ..optionalParameters.add(Parameter((p) => p
      ..name = 'where'
      ..named = true
      ..required = true
      ..type = refer('${m}WhereUniqueInput')))
    ..body = Code('''
      // Validate the key before anything is read or written.
      final key = _whereUniqueToJson(where, 'delete');
      final existing = await findUniqueOrThrow(where: where);
      final query = JsonQueryBuilder()
          .model('$t')
          .action(QueryAction.delete)
          .where(key)
          .build();

      final affected = await _executor.executeMutation(query);
      if (affected == 0) {
        throw Exception('$m not found');
      }
      return existing;
    '''));

  Method _deleteMany(String m, String t) => Method((b) => b
    ..name = 'deleteMany'
    ..docs.add('/// Delete multiple ${m}s')
    ..modifier = MethodModifier.async
    ..returns = refer('Future<int>')
    ..optionalParameters.add(Parameter((p) => p
      ..name = 'where'
      ..named = true
      ..required = true
      ..type = refer('${m}WhereInput')))
    ..body = Code('''
      final query = JsonQueryBuilder()
          .model('$t')
          .action(QueryAction.deleteMany)
          .where(_whereToJson(where))
          .build();

      return await _executor.executeMutation(query);
    '''));

  Method _count(String m, String t) => Method((b) => b
    ..name = 'count'
    ..docs.add('/// Count ${m}s matching criteria')
    ..modifier = MethodModifier.async
    ..returns = refer('Future<int>')
    ..optionalParameters.add(Parameter((p) => p
      ..name = 'where'
      ..named = true
      ..type = refer('${m}WhereInput?')))
    ..body = Code('''
      final queryBuilder = JsonQueryBuilder()
          .model('$t')
          .action(QueryAction.count);

      if (where != null) queryBuilder.where(_whereToJson(where));

      return await _executor.executeCount(queryBuilder.build());
    '''));

  Method _groupBy(String m, String t) => Method((b) => b
    ..name = 'groupBy'
    ..docs.add('/// Group ${m}s by fields with aggregations')
    ..modifier = MethodModifier.async
    ..returns = refer('Future<List<Map<String, dynamic>>>')
    ..optionalParameters.addAll([
      Parameter((p) => p
        ..name = 'by'
        ..named = true
        ..required = true
        ..type = refer('List<String>')),
      Parameter((p) => p
        ..name = 'where'
        ..named = true
        ..type = refer('${m}WhereInput?')),
      Parameter((p) => p
        ..name = 'count'
        ..named = true
        ..type = refer('bool?')),
      Parameter((p) => p
        ..name = 'sum'
        ..named = true
        ..type = refer('Map<String, bool>?')),
      Parameter((p) => p
        ..name = 'avg'
        ..named = true
        ..type = refer('Map<String, bool>?')),
      Parameter((p) => p
        ..name = 'min'
        ..named = true
        ..type = refer('Map<String, bool>?')),
      Parameter((p) => p
        ..name = 'max'
        ..named = true
        ..type = refer('Map<String, bool>?')),
      Parameter((p) => p
        ..name = 'orderBy'
        ..named = true
        ..type = refer('dynamic')),
    ])
    ..body = Code('''
      final queryBuilder = JsonQueryBuilder()
          .model('$t')
          .action(QueryAction.groupBy)
          .groupByFields(by);

      if (where != null) queryBuilder.where(_whereToJson(where));

      final agg = <String, dynamic>{};
      if (count == true) agg['_count'] = true;
      if (sum != null) agg['_sum'] = sum;
      if (avg != null) agg['_avg'] = avg;
      if (min != null) agg['_min'] = min;
      if (max != null) agg['_max'] = max;
      if (agg.isNotEmpty) queryBuilder.aggregation(agg);

      if (orderBy != null) queryBuilder.orderBy(orderBy);

      return await _executor.executeQueryAsMaps(queryBuilder.build());
    '''));

  Method _aggregate(String m, String t) => Method((b) => b
    ..name = 'aggregate'
    ..docs.add('/// Aggregate over ${m}s (count/sum/avg/min/max)')
    ..modifier = MethodModifier.async
    ..returns = refer('Future<Map<String, dynamic>>')
    ..optionalParameters.addAll([
      Parameter((p) => p
        ..name = 'where'
        ..named = true
        ..type = refer('${m}WhereInput?')),
      Parameter((p) => p
        ..name = 'count'
        ..named = true
        ..type = refer('bool?')),
      Parameter((p) => p
        ..name = 'sum'
        ..named = true
        ..type = refer('Map<String, bool>?')),
      Parameter((p) => p
        ..name = 'avg'
        ..named = true
        ..type = refer('Map<String, bool>?')),
      Parameter((p) => p
        ..name = 'min'
        ..named = true
        ..type = refer('Map<String, bool>?')),
      Parameter((p) => p
        ..name = 'max'
        ..named = true
        ..type = refer('Map<String, bool>?')),
      Parameter((p) => p
        ..name = 'countFiltered'
        ..named = true
        ..type = refer('List<Map<String, dynamic>>?')),
    ])
    ..body = Code('''
      final queryBuilder = JsonQueryBuilder()
          .model('$t')
          .action(QueryAction.aggregate);

      if (where != null) queryBuilder.where(_whereToJson(where));

      final agg = <String, dynamic>{};
      if (count == true) agg['_count'] = true;
      if (sum != null) agg['_sum'] = sum;
      if (avg != null) agg['_avg'] = avg;
      if (min != null) agg['_min'] = min;
      if (max != null) agg['_max'] = max;
      if (countFiltered != null) agg['_countFiltered'] = countFiltered;
      queryBuilder.aggregation(agg);

      final result =
          await _executor.executeQueryAsSingleMap(queryBuilder.build());
      return result ?? <String, dynamic>{};
    '''));

  Method _normalizeForJson() => Method((b) => b
    ..name = '_normalizeForJson'
    ..docs.add(
        '/// Normalize map values for Freezed fromJson (DateTime -> String, etc.)')
    ..returns = refer('Map<String, dynamic>')
    ..requiredParameters.add(Parameter((p) => p
      ..name = 'map'
      ..type = refer('Map<String, dynamic>')))
    ..body = Code('''
      return map.map((key, value) {
        if (value is DateTime) return MapEntry(key, value.toIso8601String());
        if (value is Map<String, dynamic>) return MapEntry(key, _normalizeForJson(value));
        if (value is List) {
          return MapEntry(key, value.map((e) {
            if (e is Map<String, dynamic>) return _normalizeForJson(e);
            if (e is DateTime) return e.toIso8601String();
            return e;
          }).toList());
        }
        return MapEntry(key, value);
      });
    '''));

  /// `_whereUniqueToJson(where, [operation])`.
  ///
  /// With an [operation] name (findUnique / update / upsert / delete) the
  /// helper refuses a key with no value set: every field of a generated
  /// `WhereUniqueInput` is optional, so an "empty" one is representable, and
  /// passing it on would produce a statement without a `WHERE` clause. A
  /// `cursor` is converted without an operation name and keeps its old
  /// behaviour (an empty cursor is ignored).
  Method _whereUniqueToJson(String m) => Method((b) => b
    ..name = '_whereUniqueToJson'
    ..docs.addAll([
      '/// Convert WhereUniqueInput to JSON for JsonQueryBuilder.',
      '///',
      '/// When [operation] is given, throws [InvalidWhereUniqueException] if',
      '/// no unique key is set, so a unique-keyed call can never run without',
      '/// a predicate.',
    ])
    ..returns = refer('Map<String, dynamic>')
    ..requiredParameters.add(Parameter((p) => p
      ..name = 'where'
      ..type = refer('${m}WhereUniqueInput')))
    ..optionalParameters.add(Parameter((p) => p
      ..name = 'operation'
      ..type = refer('String?')))
    ..body = Code("""
      final json = where.toJson()..removeWhere((key, value) => value == null);
      if (operation != null && json.isEmpty) {
        throw InvalidWhereUniqueException.emptyKey(
          operation: operation,
          model: '$m',
        );
      }
      return json;
    """));

  Method _whereToJson(String m) => Method((b) => b
    ..name = '_whereToJson'
    ..docs.add('/// Convert WhereInput to JSON for JsonQueryBuilder')
    ..returns = refer('Map<String, dynamic>')
    ..requiredParameters.add(Parameter((p) => p
      ..name = 'where'
      ..type = refer('${m}WhereInput')))
    ..body = Code('''
      final json = where.toJson();
      final result = <String, dynamic>{};

      for (final entry in json.entries) {
        if (entry.value == null) continue;

        if (entry.key == 'AND' || entry.key == 'OR') {
          final list = entry.value as List?;
          if (list != null && list.isNotEmpty) {
            result[entry.key] = list.map((item) {
              if (item is Map) return item;
              return (item as ${m}WhereInput).toJson();
            }).toList();
          }
        } else if (entry.key == 'NOT') {
          final not = entry.value;
          if (not is Map) {
            result[entry.key] = not;
          } else if (not is ${m}WhereInput) {
            result[entry.key] = not.toJson();
          }
        } else {
          if (entry.value is Map) {
            final filterMap = entry.value as Map;
            final cleanedFilter = <String, dynamic>{};
            for (final filterEntry in filterMap.entries) {
              if (filterEntry.value != null) {
                cleanedFilter[filterEntry.key.toString()] = filterEntry.value;
              }
            }
            if (cleanedFilter.isNotEmpty) {
              result[entry.key] = cleanedFilter;
            }
          } else {
            try {
              final serialized = (entry.value as dynamic).toJson();
              if (serialized is Map) {
                final cleaned = <String, dynamic>{};
                for (final e in serialized.entries) {
                  if (e.value != null) cleaned[e.key.toString()] = e.value;
                }
                if (cleaned.isNotEmpty) result[entry.key] = cleaned;
              } else {
                result[entry.key] = entry.value;
              }
            } catch (_) {
              result[entry.key] = entry.value;
            }
          }
        }
      }

      return result;
    '''));

  Method _orderByToJson(String m) => Method((b) => b
    ..name = '_orderByToJson'
    ..docs.add('/// Convert OrderByInput to JSON for JsonQueryBuilder')
    ..returns = refer('Map<String, dynamic>')
    ..requiredParameters.add(Parameter((p) => p
      ..name = 'orderBy'
      ..type = refer('${m}OrderByInput')))
    ..body = Code('''
      final json = orderBy.toJson();
      final result = <String, dynamic>{};

      for (final entry in json.entries) {
        if (entry.value != null) {
          result[entry.key] = entry.value.toString().split('.').last;
        }
      }

      return result;
    '''));

  /// Generate all delegate files.
  Map<String, String> generateAll() {
    final files = <String, String>{};

    for (final model in schema.models) {
      final fileName = '${toSnakeCase(model.name)}_delegate.dart';
      files[fileName] = generateDelegate(model);
    }

    return files;
  }
}
