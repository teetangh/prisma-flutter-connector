/// 1.0.1: `@default(cuid())` is filled with a real cuid.
///
/// Before this release the compiler wrote `gen_random_uuid()` for both
/// `uuid()` and `cuid()`, so rows created from Dart had UUID-shaped keys in
/// columns that Prisma Client fills with cuids.
library;

import 'package:prisma_flutter_connector/src/runtime/adapters/types.dart';
import 'package:prisma_flutter_connector/src/runtime/ids/cuid.dart';
import 'package:prisma_flutter_connector/src/runtime/query/json_protocol.dart';
import 'package:prisma_flutter_connector/src/runtime/query/sql_compiler.dart';
import 'package:prisma_flutter_connector/src/runtime/schema/schema_registry.dart';
import 'package:test/test.dart';

final _uuid =
    RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');

void main() {
  group('Cuid.generate', () {
    test('has the cuid layout: c + 24 base-36 characters', () {
      final id = Cuid.generate();

      expect(id, hasLength(25));
      expect(id, startsWith('c'));
      expect(id, matches(RegExp(r'^c[0-9a-z]{24}$')));
      expect(Cuid.isCuid(id), isTrue);
      expect(_uuid.hasMatch(id), isFalse);
    });

    test('encodes the timestamp in base 36 right after the prefix', () {
      // 2018-08-28T01:59:12.101Z, the timestamp of the cuid documentation's
      // sample id `cjld2cjxh0000qzrmn831i7rn`.
      const millis = 1535421552101;
      final id = Cuid.generate(timestampMs: millis);

      expect(millis.toRadixString(36), 'jld2cjxh');
      expect(id.substring(1, 9), 'jld2cjxh');
      expect(id, hasLength(25));
    });

    test('uses the current time by default', () {
      final before = DateTime.now().millisecondsSinceEpoch;
      final id = Cuid.generate();
      final after = DateTime.now().millisecondsSinceEpoch;

      final stamp = int.parse(id.substring(1, 9), radix: 36);
      expect(stamp, inInclusiveRange(before, after));
    });

    test('the counter block increments by one per id', () {
      const millis = 1535421552101;
      final first = Cuid.generate(timestampMs: millis);
      final second = Cuid.generate(timestampMs: millis);

      final a = int.parse(first.substring(9, 13), radix: 36);
      final b = int.parse(second.substring(9, 13), radix: 36);
      expect((b - a) % 1679616, 1);
    });

    test('the fingerprint block is stable within a process', () {
      final first = Cuid.generate();
      final second = Cuid.generate();

      expect(first.substring(13, 17), second.substring(13, 17));
    });

    test('ids are unique, including within one millisecond', () {
      const millis = 1535421552101;
      final ids = {
        for (var i = 0; i < 20000; i++) Cuid.generate(timestampMs: millis),
      };

      expect(ids, hasLength(20000));
    });

    test('ids created later sort after earlier ones', () {
      final earlier = Cuid.generate(timestampMs: 1535421552101);
      final later = Cuid.generate(timestampMs: 1535421552102);

      expect(earlier.compareTo(later), lessThan(0));
    });
  });

  group('Cuid.isCuid', () {
    test('accepts the documented sample and rejects other shapes', () {
      expect(Cuid.isCuid('cjld2cjxh0000qzrmn831i7rn'), isTrue);
      expect(Cuid.isCuid('550e8400-e29b-41d4-a716-446655440000'), isFalse);
      expect(Cuid.isCuid('jld2cjxh0000qzrmn831i7rnx'), isFalse);
      expect(Cuid.isCuid('cjld2cjxh0000QZRMn831i7rn'), isFalse);
      expect(Cuid.isCuid('cjld2cjxh'), isFalse);
      expect(Cuid.isCuid(''), isFalse);
    });
  });

  group('SqlCompiler fills @default(cuid())', () {
    SchemaRegistry registry() => SchemaRegistry()
      ..registerModel(const ModelSchema(
        name: 'User',
        tableName: 'users',
        fields: {
          'id': FieldInfo(
            name: 'id',
            columnName: 'id',
            type: 'String',
            isId: true,
            defaultValue: 'cuid()',
          ),
          'email':
              FieldInfo(name: 'email', columnName: 'email', type: 'String'),
        },
      ))
      ..registerModel(const ModelSchema(
        name: 'Token',
        tableName: 'tokens',
        fields: {
          'id': FieldInfo(
            name: 'id',
            columnName: 'id',
            type: 'String',
            isId: true,
            defaultValue: 'uuid()',
          ),
          'label':
              FieldInfo(name: 'label', columnName: 'label', type: 'String'),
        },
      ));

    SqlQuery compile(
      String provider,
      String model,
      QueryAction action,
      Map<String, dynamic> data, {
      Map<String, dynamic>? where,
    }) {
      final builder = JsonQueryBuilder().model(model).action(action).data(data);
      if (where != null) builder.where(where);
      return SqlCompiler(provider: provider, schema: registry())
          .compile(builder.build());
    }

    test('create binds a cuid as a parameter', () {
      final result =
          compile('postgresql', 'User', QueryAction.create, {'email': 'a@b.c'});

      expect(result.sql,
          'INSERT INTO "users" ("email", "id") VALUES (\$1, \$2) RETURNING *');
      expect(result.sql, isNot(contains('gen_random_uuid')));
      expect(result.args.first, 'a@b.c');
      expect(Cuid.isCuid(result.args[1] as String), isTrue);
      expect(result.argTypes[1], ArgType.string);
    });

    test('a caller-supplied id is left alone', () {
      final result = compile('postgresql', 'User', QueryAction.create,
          {'id': 'my-own-id', 'email': 'a@b.c'});

      expect(result.args, ['my-own-id', 'a@b.c']);
    });

    test('createMany gives every row its own cuid', () {
      final result = compile('postgresql', 'User', QueryAction.createMany, {
        'data': [
          {'email': 'a@b.c'},
          {'email': 'd@e.f'},
        ],
      });

      expect(result.sql, isNot(contains('gen_random_uuid')));
      expect(result.args, hasLength(4));
      final ids = [result.args[1] as String, result.args[3] as String];
      expect(ids.every(Cuid.isCuid), isTrue);
      expect(ids.toSet(), hasLength(2));
    });

    test('upsert fills the create arm with a cuid', () {
      final result = compile(
        'postgresql',
        'User',
        QueryAction.upsert,
        {
          'create': {'email': 'a@b.c'},
          'update': {'email': 'a@b.c'},
        },
        where: {'email': 'a@b.c'},
      );

      expect(result.sql, isNot(contains('gen_random_uuid')));
      expect(result.args.whereType<String>().where(Cuid.isCuid), hasLength(1));
    });

    test('cuid() is also filled on providers without a server-side generator',
        () {
      final result =
          compile('sqlite', 'User', QueryAction.create, {'email': 'a@b.c'});

      expect(result.sql, 'INSERT INTO "users" ("email", "id") VALUES (?, ?)');
      expect(Cuid.isCuid(result.args[1] as String), isTrue);
    });

    test('a nested create gives each child row a cuid', () {
      final schema = SchemaRegistry()
        ..registerModel(ModelSchema(
          name: 'Team',
          tableName: 'teams',
          fields: const {
            'id': FieldInfo(
                name: 'id', columnName: 'id', type: 'String', isId: true),
          },
          relations: {
            'members': RelationInfo.oneToMany(
              name: 'members',
              targetModel: 'Member',
              foreignKey: 'teamId',
            ),
          },
        ))
        ..registerModel(const ModelSchema(
          name: 'Member',
          tableName: 'members',
          fields: {
            'id': FieldInfo(
              name: 'id',
              columnName: 'id',
              type: 'String',
              isId: true,
              defaultValue: 'cuid()',
            ),
            'teamId':
                FieldInfo(name: 'teamId', columnName: 'teamId', type: 'String'),
            'name': FieldInfo(name: 'name', columnName: 'name', type: 'String'),
          },
        ));

      final result = SqlCompiler(provider: 'postgresql', schema: schema)
          .compileWithRelations(
              JsonQueryBuilder().model('Team').action(QueryAction.create).data({
        'id': 'team-1',
        'members': {
          'create': [
            {'name': 'Ada'},
            {'name': 'Grace'},
          ],
        },
      }).build());

      expect(result.relationMutations, hasLength(2));
      final ids = <String>{};
      for (final mutation in result.relationMutations) {
        expect(mutation.sql, startsWith('INSERT INTO "members"'));
        expect(mutation.sql, isNot(contains('gen_random_uuid')));
        expect(mutation.args, contains('team-1'));
        ids.addAll(mutation.args.whereType<String>().where(Cuid.isCuid));
      }
      expect(ids, hasLength(2));
    });

    test('@default(uuid()) still uses gen_random_uuid() on PostgreSQL', () {
      final result =
          compile('postgresql', 'Token', QueryAction.create, {'label': 'x'});

      expect(
        result.sql,
        'INSERT INTO "tokens" ("label", "id") '
        'VALUES (\$1, gen_random_uuid()) RETURNING *',
      );
      expect(result.args, ['x']);
    });
  });
}
