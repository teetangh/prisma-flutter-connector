@Timeout(Duration(minutes: 10))
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

/// Every form of `orderBy` sorts the rows or is refused, end to end.
///
/// Builds a throwaway package, generates a client into it with this checkout's
/// generator, and runs its calls against a real database. In-memory SQLite
/// always runs (it needs the system `libsqlite3`); PostgreSQL runs when
/// `DATABASE_URL` is set. The tables are created in a schema of their own,
/// which is dropped afterwards.
///
/// Run: dart test test/integration/order_by/generated_client_test.dart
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
    package = Directory.systemTemp.createTempSync('order_by_');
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

      const unsorted = ['p1', 'p2', 'p4', 'p3'];
      const refused = 'InvalidFieldValueException';
      final expected = <String, Object>{
        'findMany': ['p2', 'p3', 'p4', 'p1'],
        'findMany take 1': ['p2'],
        'findMany mapped column first': ['p4', 'p1', 'p3', 'p2'],
        'findMany nulls last beside a typed input': ['p3', 'p1', 'p2', 'p4'],
        'findMany cursor': ['p3', 'p2', 'p1'],
        'findMany include to-one': ['p2', 'p3'],
        'findMany include to-many, take 1': ['n2'],
        'findManyProjected': ['p2', 'p3', 'p4', 'p1'],
        'findFirstProjected': ['p2'],
        'findFirst': ['p2'],
        'findFirst, one input': ['p2'],
        'findFirstOrThrow': ['p2'],
        'groupBy': ['oak', 'moss', 'fern'],
        'groupBy an aggregate': ['fern', 'oak', 'moss'],
        'null': unsorted,
        'empty list': unsorted,
        'input with nothing set': unsorted,
        'groupBy empty list': ['fern', 'moss', 'oak'],
        'refuses a String': refused,
        'refuses a list with a String': refused,
        'refuses a list with null': refused,
        'refuses an unknown field':
            provider == 'sqlite' ? refused : 'InternalException',
        'refuses the input of another model':
            provider == 'sqlite' ? refused : 'InternalException',
      };

      for (final MapEntry(key: name, value: rows) in expected.entries) {
        test(name, () => expect(outcomes[name], rows));
      }

      test('every outcome is checked', () {
        expect(outcomes.keys, unorderedEquals(expected.keys));
      });
    });
  }
}

String _pubspec(String connectorPath) => '''
name: order_by_fixture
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
  region String
  plants Plant[]
}

model Plant {
  id        String  @id
  name      String
  stock     Int     @map("stock_count")
  height    Int?
  nurseryId String
  nursery   Nursery @relation(fields: [nurseryId], references: [id])
}
''';

const _program = r'''
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:order_by_fixture/generated/index.dart';
import 'package:postgres/postgres.dart' as pg;
import 'package:prisma_flutter_connector/runtime_server.dart';
import 'package:sqlite3/open.dart' as sqlite_open;
import 'package:sqlite3/sqlite3.dart' as sqlite;

const ddl = [
  'CREATE TABLE "Nursery" ("id" TEXT PRIMARY KEY, "region" TEXT NOT NULL)',
  'CREATE TABLE "Plant" ("id" TEXT PRIMARY KEY, "name" TEXT NOT NULL, '
      '"stock_count" INTEGER NOT NULL, "height" INTEGER, '
      '"nurseryId" TEXT NOT NULL)',
  "INSERT INTO \"Nursery\" VALUES ('n1', 'coast'), ('n2', 'hills')",
  "INSERT INTO \"Plant\" VALUES ('p1', 'fern', 1, 5, 'n1'), "
      "('p2', 'oak', 1, NULL, 'n1'), ('p4', 'fern', 2, NULL, 'n2'), "
      "('p3', 'moss', 1, 7, 'n2')",
];

Future<void> main(List<String> args) async {
  late final SqlDriverAdapter adapter;
  late final Future<void> Function(String) execute;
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
    const schema = 'order_by_test';
    execute = (sql) async => connection.execute(sql);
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
  final outcomes = <String, Object?>{};

  // The value of [key] in each row, or the type of the error.
  Future<void> attempt(String name, Future<Object?> Function() call,
      {String key = 'id'}) async {
    try {
      final result = await call();
      final rows = result is List ? result : [result];
      outcomes[name] = [
        for (final row in rows)
          row is Map ? row[key] : (row as dynamic).toJson()[key]
      ];
    } catch (e) {
      outcomes[name] = '${e.runtimeType}';
    }
  }

  final plant = prisma.plant;
  const byName = [
    PlantOrderByInput(name: SortOrder.desc),
    PlantOrderByInput(id: SortOrder.desc),
  ];

  await attempt('findMany', () => plant.findMany(orderBy: byName));
  await attempt(
      'findMany take 1', () => plant.findMany(orderBy: byName, take: 1));
  await attempt(
      'findMany mapped column first',
      () => plant.findMany(orderBy: const [
            PlantOrderByInput(stock: SortOrder.desc),
            PlantOrderByInput(name: SortOrder.asc),
          ]));
  await attempt(
      'findMany nulls last beside a typed input',
      () => plant.findMany(orderBy: const [
            {
              'height': {'sort': 'desc', 'nulls': 'last'}
            },
            PlantOrderByInput(id: SortOrder.asc),
          ]));
  await attempt(
      'findMany cursor',
      () => plant.findMany(
          orderBy: const [PlantOrderByInput(id: SortOrder.desc)],
          cursor: const PlantWhereUniqueInput(id: 'p3')));
  await attempt(
      'findMany include to-one',
      () => plant.findMany(
          orderBy: byName,
          take: 2,
          include: const PlantInclude(nursery: NurseryInclude())));
  await attempt(
      'findMany include to-many, take 1',
      () => prisma.nursery.findMany(
          orderBy: const [NurseryOrderByInput(region: SortOrder.desc)],
          take: 1,
          include: const NurseryInclude(plants: PlantInclude())));
  await attempt(
      'findManyProjected',
      () => plant.findManyProjected(
          orderBy: byName, select: const [PlantScalarField.id]));
  await attempt(
      'findFirstProjected', () => plant.findFirstProjected(orderBy: byName));
  // Dynamic, so that the program also compiles against an older client.
  final dynamic anyPlant = plant;
  await attempt('findFirst',
      () async => await anyPlant.findFirst(orderBy: byName) as Object?);
  await attempt('findFirst, one input',
      () => plant.findFirst(orderBy: byName.first));
  await attempt('findFirstOrThrow',
      () async => await anyPlant.findFirstOrThrow(orderBy: byName) as Object?);
  await attempt(
      'groupBy',
      () => plant.groupBy(
          by: ['name'],
          orderBy: const [PlantOrderByInput(name: SortOrder.desc)]),
      key: 'name');
  await attempt(
      'groupBy an aggregate',
      () => plant.groupBy(by: ['name'], count: true, orderBy: const [
            {'_count': 'desc'},
            PlantOrderByInput(name: SortOrder.desc),
          ]),
      key: 'name');

  await attempt('null', () => plant.findMany(orderBy: null));
  await attempt('empty list', () => plant.findMany(orderBy: const []));
  await attempt('input with nothing set',
      () => plant.findMany(orderBy: const [PlantOrderByInput()]));
  await attempt('groupBy empty list',
      () => plant.groupBy(by: ['name'], orderBy: const []),
      key: 'name');
  final groups = outcomes['groupBy empty list'];
  if (groups is List) groups.sort();

  await attempt('refuses a String', () => plant.findMany(orderBy: 'name'));
  await attempt('refuses a list with a String',
      () => plant.findMany(orderBy: const ['name']));
  await attempt('refuses a list with null',
      () => plant.findMany(orderBy: const [null]));
  await attempt('refuses an unknown field',
      () => plant.findMany(orderBy: const {'nmae': 'desc'}));
  await attempt(
      'refuses the input of another model',
      () => plant.findMany(
          orderBy: const NurseryOrderByInput(region: SortOrder.desc)));

  await close();
  print(jsonEncode(outcomes));
}
''';
