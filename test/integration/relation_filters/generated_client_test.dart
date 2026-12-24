@Timeout(Duration(minutes: 10))
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

/// Every operator set on a relation filter is applied, end to end.
///
/// Builds a throwaway package, generates a client into it with this checkout's
/// generator, and runs typed calls against a real database. In-memory SQLite
/// always runs (it needs the system `libsqlite3`); PostgreSQL runs when
/// `DATABASE_URL` is set. The tables are created in a schema of their own,
/// which is dropped afterwards.
///
/// Run: dart test test/integration/relation_filters/generated_client_test.dart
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
    package = Directory.systemTemp.createTempSync('relation_filters_');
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

      // North: orchid, fern. South: orchid, moss. East: fern. Bare: none.
      final expected = <String, Object>{
        'findMany some + none': ['North'],
        'findMany every + none': ['Bare', 'East'],
        'findMany some + every': ['North'],
        'findMany some + every + none': ['North'],
        'findMany NOT (some + none)': ['Bare', 'East', 'South'],
        'findMany OR (some + none), name': ['Bare', 'North'],
        'findMany m2m some + none': ['p1'],
        'findMany is + isNot': ['p3', 'p4'],
        'findMany is over some + none': ['p1', 'p2'],
        'findMany none over the same relation': ['p2', 'p3', 'p4', 'p5'],
        'findFirst some + none': 'North',
        'count some + none': 1,
        'aggregate some + none': 1,
        'groupBy some + none': ['North'],
        'deleteMany some + none': ['Bare', 'East', 'South'],
        'deleteMany is + isNot': ['p1', 'p2', 'p5'],
        'updateMany some + none': ['North'],
        if (provider == 'postgresql') ...{
          'JsonFilter stringContains': ['p1'],
          'JsonFilter stringStartsWith': ['p1'],
          'JsonFilter stringEndsWith': ['p1'],
          'JsonFilter arrayContains': ['p1'],
          'JsonFilter isNull': ['p2', 'p3', 'p4', 'p5'],
          'JsonFilter isNull false': ['p1'],
        },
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
name: relation_filters_fixture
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
  region String
  plants Plant[]
}

model Plant {
  id         String  @id
  species    String
  attributes Json?
  nurseryId  String
  nursery    Nursery @relation(fields: [nurseryId], references: [id])
  motherId   String?
  mother     Plant?  @relation("Cuttings", fields: [motherId], references: [id])
  cuttings   Plant[] @relation("Cuttings")
  tags       Tag[]
}

model Tag {
  id     String  @id
  name   String
  plants Plant[]
}
''';

const _program = r'''
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:relation_filters_fixture/generated/index.dart';
import 'package:postgres/postgres.dart' as pg;
import 'package:prisma_flutter_connector/runtime_server.dart';
import 'package:sqlite3/open.dart' as sqlite_open;
import 'package:sqlite3/sqlite3.dart' as sqlite;

const ddl = [
  'CREATE TABLE "Nursery" ("id" TEXT PRIMARY KEY, "name" TEXT NOT NULL, '
      '"region" TEXT NOT NULL)',
  'CREATE TABLE "Plant" ("id" TEXT PRIMARY KEY, "species" TEXT NOT NULL, '
      '"attributes" JSONB, "nurseryId" TEXT NOT NULL, "motherId" TEXT)',
  'CREATE TABLE "Tag" ("id" TEXT PRIMARY KEY, "name" TEXT NOT NULL)',
  'CREATE TABLE "_PlantToTag" ("A" TEXT NOT NULL, "B" TEXT NOT NULL)',
  "INSERT INTO \"Tag\" VALUES ('t1', 'rare'), ('t2', 'reserved')",
  "INSERT INTO \"_PlantToTag\" VALUES ('p1', 't1'), ('p3', 't1'), "
      "('p3', 't2')",
];
// p1 is the mother of p2, and p2 the mother of p5.
const reset = [
  'DELETE FROM "Nursery"',
  'DELETE FROM "Plant"',
  "INSERT INTO \"Nursery\" VALUES ('n1', 'North', 'hills'), "
      "('n2', 'South', 'hills'), ('n3', 'East', 'hills'), "
      "('n4', 'Bare', 'hills')",
  "INSERT INTO \"Plant\" VALUES "
      "('p1', 'orchid', '{\"care\": {\"light\": \"shade\"}, "
      "\"uses\": [\"gift\", \"show\"]}', 'n1', NULL), "
      "('p2', 'fern', NULL, 'n1', 'p1'), "
      "('p3', 'orchid', '{\"care\": {\"light\": \"sun\"}}', 'n2', NULL), "
      "('p4', 'moss', NULL, 'n2', NULL), "
      "('p5', 'fern', NULL, 'n3', 'p2')",
];

Future<void> main(List<String> args) async {
  late final SqlDriverAdapter adapter;
  late final Future<void> Function(String) execute;
  late final Future<List<String>> Function(String) texts;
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
    const schema = 'relation_filters_test';
    execute = (sql) async => connection.execute(sql);
    texts = (sql) async =>
        [for (final row in await connection.execute(sql)) row.first as String];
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
    texts = (sql) async =>
        [for (final row in db.select(sql)) row.values.first as String];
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
  final nursery = prisma.nursery;
  final plant = prisma.plant;
  final outcomes = <String, Object?>{};

  Future<void> attempt(String name, Future<Object?> Function() call) async {
    for (final sql in reset) {
      await execute(sql);
    }
    try {
      final result = await call();
      outcomes[name] = result is List<String> ? (result..sort()) : result;
    } catch (e) {
      outcomes[name] = '$e';
    }
  }

  PlantWhereInput species(String name) =>
      PlantWhereInput(species: StringFilter(equals: name));
  const orchidOrFern =
      PlantWhereInput(species: StringFilter(in_: ['orchid', 'fern']));

  NurseryWhereInput having(PlantListRelationFilter plants) =>
      NurseryWhereInput(plants: plants);
  final someNone = having(PlantListRelationFilter(
      some: species('orchid'), none: species('moss')));
  const isIsNot = PlantWhereInput(
      nursery: NurseryRelationFilter(
          is_: NurseryWhereInput(name: StringFilter(not: 'East')),
          isNot: NurseryWhereInput(name: StringFilter(equals: 'North'))));

  Future<List<String>> nurseries(NurseryWhereInput where) async =>
      [for (final n in await nursery.findMany(where: where)) n.name];
  Future<List<String>> plants(PlantWhereInput where) async =>
      [for (final p in await plant.findMany(where: where)) p.id];

  await attempt('findMany some + none', () => nurseries(someNone));
  await attempt(
      'findMany every + none',
      () => nurseries(having(PlantListRelationFilter(
          every: orchidOrFern, none: species('orchid')))));
  await attempt(
      'findMany some + every',
      () => nurseries(having(PlantListRelationFilter(
          some: species('orchid'), every: orchidOrFern))));
  await attempt(
      'findMany some + every + none',
      () => nurseries(having(PlantListRelationFilter(
          some: species('fern'),
          every: orchidOrFern,
          none: const PlantWhereInput(id: StringFilter(equals: 'p5'))))));
  await attempt('findMany NOT (some + none)',
      () => nurseries(NurseryWhereInput(NOT: someNone)));
  await attempt(
      'findMany OR (some + none), name',
      () => nurseries(NurseryWhereInput(OR: [
            someNone,
            const NurseryWhereInput(name: StringFilter(equals: 'Bare')),
          ])));
  await attempt(
      'findMany m2m some + none',
      () => plants(const PlantWhereInput(
          tags: TagListRelationFilter(
              some: TagWhereInput(name: StringFilter(equals: 'rare')),
              none: TagWhereInput(name: StringFilter(equals: 'reserved'))))));
  await attempt('findMany is + isNot', () => plants(isIsNot));
  await attempt(
      'findMany is over some + none',
      () => plants(
          PlantWhereInput(nursery: NurseryRelationFilter(is_: someNone))));
  await attempt(
      'findMany none over the same relation',
      () => plants(const PlantWhereInput(
          cuttings: PlantListRelationFilter(
              none: PlantWhereInput(
                  cuttings:
                      PlantListRelationFilter(some: PlantWhereInput()))))));
  await attempt('findFirst some + none',
      () async => (await nursery.findFirst(where: someNone))?.name);
  await attempt('count some + none', () => nursery.count(where: someNone));
  await attempt(
      'aggregate some + none',
      () async =>
          (await nursery.aggregate(where: someNone, count: true))['_count']);
  await attempt(
      'groupBy some + none',
      () async => [
            for (final row in await nursery.groupBy(
                by: ['name'], where: someNone, count: true))
              row['name'] as String
          ]);
  await attempt('deleteMany some + none', () async {
    await nursery.deleteMany(where: someNone);
    return texts('SELECT "name" FROM "Nursery"');
  });
  await attempt('deleteMany is + isNot', () async {
    await plant.deleteMany(where: isIsNot);
    return texts('SELECT "id" FROM "Plant"');
  });
  await attempt('updateMany some + none', () async {
    await nursery.updateMany(
        where: someNone, data: const UpdateNurseryInput(region: 'coast'));
    return texts('SELECT "name" FROM "Nursery" WHERE "region" <> \'hills\'');
  });

  if (args.single == 'postgresql') {
    const light = ['care', 'light'];
    const filters = {
      'stringContains': JsonFilter(path: light, stringContains: 'had'),
      'stringStartsWith': JsonFilter(path: light, stringStartsWith: 'sh'),
      'stringEndsWith': JsonFilter(path: light, stringEndsWith: 'de'),
      'arrayContains': JsonFilter(path: ['uses'], arrayContains: ['gift']),
      'isNull': JsonFilter(path: ['uses'], isNull: true),
      'isNull false': JsonFilter(path: ['uses'], isNull: false),
    };
    for (final entry in filters.entries) {
      await attempt('JsonFilter ${entry.key}',
          () => plants(PlantWhereInput(attributes: entry.value)));
    }
  }

  await close();
  print(jsonEncode(outcomes));
}
''';
