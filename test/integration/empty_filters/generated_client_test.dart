@Timeout(Duration(minutes: 10))
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

/// A filter that compiles to no condition is refused, end to end, and so is a
/// hand-written query with a limit or an operand that cannot be applied.
///
/// Builds a throwaway package, generates a client into it with this checkout's
/// generator, and runs its calls against a real database. In-memory SQLite
/// always runs (it needs the system `libsqlite3`); PostgreSQL runs when
/// `DATABASE_URL` is set. The tables are created in a schema of their own,
/// which is dropped afterwards.
///
/// Run: dart test test/integration/empty_filters/generated_client_test.dart
void main() {
  late Directory package;

  Future<String> run(List<String> args, {Map<String, String>? env}) async {
    final result = await Process.run(
      Platform.resolvedExecutable,
      args,
      workingDirectory: package.path,
      environment: env,
    );
    if (result.exitCode != 0) {
      fail('dart ${args.join(' ')} exited with ${result.exitCode}\n'
          '${result.stdout}\n${result.stderr}');
    }
    return result.stdout as String;
  }

  setUpAll(() async {
    package = Directory.systemTemp.createTempSync('empty_filters_');
    void write(String path, String content) => File('${package.path}/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(content);

    write('pubspec.yaml', _pubspec(Directory.current.path));
    write('schema.prisma', _schema);
    write('bin/main.dart', _program);

    await run(['pub', 'get']);
    await run([
      'run',
      'prisma_flutter_connector:generate',
      '--server',
      '--schema',
      'schema.prisma',
      '--output',
      'lib/generated',
    ]);
    await run([
      'run',
      'build_runner',
      'build',
      '--delete-conflicting-outputs',
    ]);
  });

  tearDownAll(() => package.deleteSync(recursive: true));

  final databaseUrl = Platform.environment['DATABASE_URL'];
  final providers = [
    'sqlite',
    if (databaseUrl != null && databaseUrl.startsWith('postgres')) 'postgresql',
  ];

  for (final provider in providers) {
    group(provider, () {
      late Map<String, dynamic> outcomes;

      setUpAll(() async {
        final output = await run(['run', 'bin/main.dart', provider]);
        outcomes =
            jsonDecode(output.trim().split('\n').last) as Map<String, dynamic>;
      });

      // [what the call did, plants left, plants whose stock changed]
      const refused = ['EmptyFilterException', 3, 0];

      for (final name in const [
        'deleteMany equals null',
        'deleteMany equals null beside a set filter',
        'deleteMany mode without a value',
        'deleteMany inside AND',
        'deleteMany inside OR',
        'deleteMany inside NOT',
        'deleteMany empty OR',
        'deleteMany inside a relation filter',
        'deleteMany relation filter without an operator',
        'updateMany equals null',
        'updateMany inside a relation filter',
        'findMany equals null',
        'findMany inside a relation filter',
        'findFirst equals null',
        'count equals null',
        'aggregate equals null',
        'groupBy equals null',
      ]) {
        test('$name is refused and changes nothing', () {
          expect(outcomes[name], refused);
        });
      }

      test('a where with no filters set still means every row', () {
        expect(outcomes['deleteMany no filters'], [3, 0, 0]);
        expect(outcomes['updateMany no filters'], [3, 3, 3]);
        expect(outcomes['findMany no filters'], [3, 3, 0]);
      });

      test('filters with a value keep working', () {
        expect(outcomes['deleteMany by value'], [2, 1, 0]);
        expect(outcomes['deleteMany isNull'], [1, 2, 0]);
        expect(outcomes['updateMany by value'], [2, 3, 2]);
        expect(outcomes['findMany AND/OR/NOT'], [1, 3, 0]);
        expect(outcomes['findMany any related row'], [2, 3, 0]);
      });

      group('hand-written:', () {
        for (final argument in const ['take', 'skip', 'cursor']) {
          test('$argument on a bulk write or a count is refused', () {
            for (final action in const ['deleteMany', 'updateMany', 'count']) {
              expect(outcomes['$action with $argument'],
                  ['UnsupportedError', 3, 0]);
            }
          });
        }

        // p2 has no species; p1 and p3 have one.
        test('a null check that is false means the opposite', () {
          expect(outcomes['delete isNull false'], [2, 1, 0]);
          expect(outcomes['delete isNotNull false'], [1, 2, 0]);
          expect(outcomes['delete NOT isNull false'], [1, 2, 0]);
          expect(outcomes['computed isNull false'], [
            [1, 1, 0],
            3,
            0
          ]);
        });

        test('a null operand is refused', () {
          for (final operator in const ['isNull', 'contains', 'startsWith']) {
            expect(outcomes['delete $operator null'], refused);
          }
        });
      });
    });
  }
}

String _pubspec(String connectorPath) => '''
name: empty_filters_fixture
publish_to: none
environment:
  sdk: '>=3.5.0 <4.0.0'
dependencies:
  freezed_annotation: ^2.4.4
  json_annotation: ^4.9.0
  postgres: ^3.5.9
  prisma_flutter_connector:
    path: ${jsonEncode(connectorPath)}
  sqlite3: ^2.4.0
dev_dependencies:
  build_runner: ^2.4.6
  freezed: ^2.5.7
  json_serializable: ^6.8.0
''';

const _schema = '''
datasource db {
  provider = "postgresql"
}

model Nursery {
  id     String  @id
  name   String
  plants Plant[]
}

model Plant {
  id        String   @id
  species   String?
  stock     Int
  nurseryId String
  nursery   Nursery  @relation(fields: [nurseryId], references: [id])
}
''';

const _program = r'''
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:empty_filters_fixture/generated/index.dart';
import 'package:postgres/postgres.dart' as pg;
import 'package:prisma_flutter_connector/runtime_server.dart';
import 'package:sqlite3/open.dart' as sqlite_open;
import 'package:sqlite3/sqlite3.dart' as sqlite;

const ddl = [
  'CREATE TABLE "Nursery" ("id" TEXT PRIMARY KEY, "name" TEXT NOT NULL)',
  'CREATE TABLE "Plant" ("id" TEXT PRIMARY KEY, "species" TEXT, '
      '"stock" INTEGER NOT NULL, "nurseryId" TEXT NOT NULL)',
  "INSERT INTO \"Nursery\" VALUES ('n1', 'Fern'), ('n2', 'Moss'), ('n3', 'Bare')",
];
const reset = [
  'DELETE FROM "Plant"',
  "INSERT INTO \"Plant\" VALUES ('p1', 'oak', 1, 'n1'), "
      "('p2', NULL, 1, 'n1'), ('p3', 'elm', 1, 'n2')",
];

Future<void> main(List<String> args) async {
  late final SqlDriverAdapter adapter;
  late final Future<void> Function(String) execute;
  late final Future<int> Function(String) scalar;
  late final Future<void> Function() close;

  if (args.single == 'postgresql') {
    final uri = Uri.parse(Platform.environment['DATABASE_URL']!);
    final user = uri.userInfo.split(':').map(Uri.decodeComponent).toList();
    final connection = await pg.Connection.open(
      pg.Endpoint(
        host: uri.host,
        port: uri.hasPort ? uri.port : 5432,
        database: uri.pathSegments.first,
        username: user.first,
        password: user.length > 1 ? user[1] : null,
      ),
      settings: const pg.ConnectionSettings(sslMode: pg.SslMode.disable),
    );
    const schema = 'empty_filters_test';
    execute = (sql) async => connection.execute(sql);
    scalar = (sql) async => (await connection.execute(sql)).first.first as int;
    await execute('DROP SCHEMA IF EXISTS $schema CASCADE');
    await execute('CREATE SCHEMA $schema');
    await execute('SET search_path TO $schema');
    adapter = PostgresAdapter(connection);
    close = () async {
      await execute('DROP SCHEMA $schema CASCADE');
      await connection.close();
    };
  } else {
    if (Platform.isLinux) {
      sqlite_open.open.overrideFor(sqlite_open.OperatingSystem.linux,
          () => DynamicLibrary.open('libsqlite3.so.0'));
    }
    final db = sqlite.sqlite3.openInMemory();
    execute = (sql) async => db.execute(sql);
    scalar = (sql) async => db.select(sql).first.values.first as int;
    adapter = SQLiteAdapter(SQLiteCallbackDatabase(
      onQuery: (sql, a) async =>
          [for (final row in db.select(sql, a ?? const [])) {...row}],
      onExecute: (sql, a) async {
        db.execute(sql, a ?? const []);
        return db.updatedRows;
      },
    ));
    close = () async => db.dispose();
  }

  for (final sql in ddl) {
    await execute(sql);
  }

  registerAllModels(schemaRegistry);
  final prisma = PrismaClient(adapter: adapter);
  final outcomes = <String, List<Object?>>{};

  Future<void> attempt(String name, Future<Object?> Function() call) async {
    for (final sql in reset) {
      await execute(sql);
    }
    Object? outcome;
    try {
      final result = await call();
      outcome = result is List ? result.length : result;
    } catch (e) {
      outcome = '${e.runtimeType}';
    }
    if (outcome is! int && outcome is! String) outcome = '$outcome';
    outcomes[name] = [
      outcome,
      await scalar('SELECT COUNT(*) FROM "Plant"'),
      await scalar('SELECT COUNT(*) FROM "Plant" WHERE "stock" <> 1'),
    ];
  }

  // The value a caller forgot to check.
  final String? missing = args.length > 5 ? args[5] : null;
  final noValue = PlantWhereInput(nurseryId: StringFilter(equals: missing));
  final n1 = PlantWhereInput(nurseryId: StringFilter(equals: 'n1'));
  final relation = PlantWhereInput(
      nursery: NurseryRelationFilter(
          is_: NurseryWhereInput(name: StringFilter(equals: missing))));
  const sold = UpdatePlantInput(stock: 0);
  final plant = prisma.plant;

  await attempt('deleteMany equals null', () => plant.deleteMany(where: noValue));
  await attempt(
      'deleteMany equals null beside a set filter',
      () => plant.deleteMany(
          where: noValue.copyWith(species: StringFilter(equals: 'oak'))));
  await attempt(
      'deleteMany mode without a value',
      () => plant.deleteMany(
          where: PlantWhereInput(
              species: StringFilter(equals: missing, mode: 'insensitive'))));
  await attempt('deleteMany inside AND',
      () => plant.deleteMany(where: PlantWhereInput(AND: [n1, noValue])));
  await attempt('deleteMany inside OR',
      () => plant.deleteMany(where: PlantWhereInput(OR: [n1, noValue])));
  await attempt('deleteMany inside NOT',
      () => plant.deleteMany(where: PlantWhereInput(NOT: noValue)));
  await attempt('deleteMany empty OR',
      () => plant.deleteMany(where: const PlantWhereInput(OR: [])));
  await attempt('deleteMany inside a relation filter',
      () => plant.deleteMany(where: relation));
  await attempt(
      'deleteMany relation filter without an operator',
      () => plant.deleteMany(
          where: const PlantWhereInput(nursery: NurseryRelationFilter())));
  await attempt('updateMany equals null',
      () => plant.updateMany(where: noValue, data: sold));
  await attempt('updateMany inside a relation filter',
      () => plant.updateMany(where: relation, data: sold));
  await attempt('findMany equals null', () => plant.findMany(where: noValue));
  await attempt('findMany inside a relation filter',
      () => plant.findMany(where: relation));
  await attempt('findFirst equals null', () => plant.findFirst(where: noValue));
  await attempt('count equals null', () => plant.count(where: noValue));
  await attempt('aggregate equals null',
      () => plant.aggregate(where: noValue, count: true));
  await attempt('groupBy equals null',
      () => plant.groupBy(by: ['nurseryId'], where: noValue, count: true));

  await attempt('deleteMany no filters',
      () => plant.deleteMany(where: const PlantWhereInput()));
  await attempt('updateMany no filters',
      () => plant.updateMany(where: const PlantWhereInput(), data: sold));
  await attempt('findMany no filters',
      () => plant.findMany(where: const PlantWhereInput()));

  await attempt('deleteMany by value', () => plant.deleteMany(where: n1));
  await attempt(
      'deleteMany isNull',
      () => plant.deleteMany(
          where: const PlantWhereInput(species: StringFilter(isNull: true))));
  await attempt('updateMany by value',
      () => plant.updateMany(where: n1, data: sold));
  await attempt(
      'findMany AND/OR/NOT',
      () => plant.findMany(
              where: PlantWhereInput(
            AND: [n1],
            OR: [
              const PlantWhereInput(species: StringFilter(equals: 'oak')),
              const PlantWhereInput(species: StringFilter(equals: 'elm')),
            ],
            NOT: const PlantWhereInput(id: StringFilter(equals: 'p3')),
          )));
  await attempt(
      'findMany any related row',
      () => prisma.nursery.findMany(
          where: const NurseryWhereInput(
              plants: PlantListRelationFilter(some: PlantWhereInput()))));

  final executor = QueryExecutor(adapter: adapter);
  JsonQueryBuilder raw(QueryAction action) => JsonQueryBuilder()
      .model('Plant')
      .action(action)
      .where({'stock': 1});
  final limits = <String, JsonQueryBuilder Function(JsonQueryBuilder)>{
    'take': (q) => q.take(1),
    'skip': (q) => q.skip(1),
    'cursor': (q) => q.cursor({'id': 'p2'}),
  };
  for (final MapEntry(key: name, value: limit) in limits.entries) {
    await attempt(
        'deleteMany with $name',
        () => executor
            .executeMutation(limit(raw(QueryAction.deleteMany)).build()));
    await attempt(
        'updateMany with $name',
        () => executor.executeMutation(
            limit(raw(QueryAction.updateMany).data({'stock': 0})).build()));
    await attempt('count with $name',
        () => executor.executeCount(limit(raw(QueryAction.count)).build()));
  }

  final filters = <String, Map<String, dynamic>>{
    'isNull false': {'species': {'isNull': false}},
    'isNotNull false': {'species': {'isNotNull': false}},
    'NOT isNull false': {
      'NOT': {'species': {'isNull': false}}
    },
    'isNull null': {'species': {'isNull': null}},
    'contains null': {'species': {'contains': null}},
    'startsWith null': {'species': {'startsWith': null}},
  };
  for (final MapEntry(key: name, value: where) in filters.entries) {
    await attempt(
        'delete $name',
        () => executor.executeMutation(JsonQueryBuilder()
            .model('Plant')
            .action(QueryAction.deleteMany)
            .where(where)
            .build()));
  }
  List<Object?>? named;
  await attempt('computed isNull false', () async {
    final rows = await executor.executeQueryAsMaps(JsonQueryBuilder()
        .model('Nursery')
        .action(QueryAction.findMany)
        .orderBy({'id': 'asc'}).computed({
      'named': ComputedField.count(from: 'Plant', where: {
        'nurseryId': const FieldRef('id'),
        'species': {'isNull': false},
      })
    }).build());
    named = [for (final row in rows) row['named']];
    return rows.length;
  });
  outcomes['computed isNull false']![0] = named;

  await close();
  print(jsonEncode(outcomes));
}
''';
