/// The PostgreSQL dialect: how each node of the SQL tree is written, and
/// that values only ever leave as bound parameters.
library;

import 'package:pfc_runtime/pfc_runtime.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

const users = TableRef('users', alias: 't0');
const text = SqlType(ScalarKind.string);
const integer = SqlType(ScalarKind.int);

ColumnRef col(String name, [String? qualifier = 't0']) =>
    ColumnRef(name, qualifier: qualifier);

String where(SqlExpr expression) {
  final sql = render(Select(
    columns: const [SelectItem(One())],
    from: const TableRef('t'),
    where: expression,
  )).sql;
  return sql.substring('SELECT 1 FROM "t" WHERE '.length);
}

void main() {
  group('select', () {
    test('explicit columns, alias, filter, order, limit and offset', () {
      final rendered = render(Select(
        columns: [SelectItem(col('id')), SelectItem(col('email'))],
        from: users,
        where: Comparison(
            col('email'), ComparisonOp.eq, const Param('a@b.c', text)),
        orderBy: [
          OrderTerm(col('email'), SortDirection.desc,
              nulls: NullsPosition.last),
          OrderTerm(col('id'), SortDirection.asc),
        ],
        limit: 10,
        offset: 20,
      ));

      expect(
        rendered.sql,
        'SELECT "t0"."id", "t0"."email" FROM "users" AS "t0" '
        'WHERE "t0"."email" = \$1 '
        'ORDER BY "t0"."email" DESC NULLS LAST, "t0"."id" ASC '
        'LIMIT \$2 OFFSET \$3',
      );
      expect(rendered.values, ['a@b.c', 10, 20]);
      expect(rendered.parameters.map((p) => p.type), const [
        WireType(WireBase.text),
        WireType(WireBase.int8),
        WireType(WireBase.int8),
      ]);
    });

    test('no filter means no WHERE clause', () {
      expect(
        render(Select(columns: [SelectItem(col('id'))], from: users)).sql,
        'SELECT "t0"."id" FROM "users" AS "t0"',
      );
    });

    test('a schema-qualified table and joins', () {
      final rendered = render(Select(
        columns: [SelectItem(col('A', 'j0')), SelectItem(col('id'))],
        from: const TableRef('_UserFollows', schema: 'public', alias: 'j0'),
        joins: [
          Join(
            JoinType.inner,
            users,
            Comparison(col('id'), ComparisonOp.eq, col('B', 'j0')),
          ),
          Join(
            JoinType.left,
            const TableRef('profiles', alias: 'p'),
            Comparison(col('userId', 'p'), ComparisonOp.eq, col('id')),
          ),
        ],
      ));
      expect(
        rendered.sql,
        'SELECT "j0"."A", "t0"."id" FROM "public"."_UserFollows" AS "j0" '
        'INNER JOIN "users" AS "t0" ON "t0"."id" = "j0"."B" '
        'LEFT JOIN "profiles" AS "p" ON "p"."userId" = "t0"."id"',
      );
    });

    test('COUNT(*) and a column alias', () {
      expect(
        render(const Select(
          columns: [SelectItem(CountAll(), alias: 'n')],
          from: TableRef('users'),
        )).sql,
        'SELECT COUNT(*) AS "n" FROM "users"',
      );
    });
  });

  group('identifiers', () {
    test('are always quoted, with embedded quotes doubled', () {
      final rendered = render(Select(
        columns: [SelectItem(col('we"ird', 'a"b'))],
        from: const TableRef('ta"ble', schema: 'sc"hema', alias: 'a"b'),
      ));
      expect(
        rendered.sql,
        'SELECT "a""b"."we""ird" FROM "sc""hema"."ta""ble" AS "a""b"',
      );
    });

    test('a name that looks like SQL stays one identifier', () {
      final rendered = render(Select(
        columns: [SelectItem(col('id"; DROP TABLE users; --', null))],
        from: const TableRef('users'),
      ));
      expect(
        rendered.sql,
        'SELECT "id""; DROP TABLE users; --" FROM "users"',
      );
    });
  });

  group('values', () {
    test('never appear in the SQL text', () {
      const hostile = "'; DROP TABLE users; --";
      final rendered = render(Select(
        columns: [SelectItem(col('id'))],
        from: users,
        where: Comparison(
            col('name'), ComparisonOp.eq, const Param(hostile, text)),
      ));
      expect(rendered.sql, isNot(contains('DROP')));
      expect(rendered.values, [hostile]);
    });

    test('placeholders are numbered in order of appearance', () {
      final rendered = render(Select(
        columns: [SelectItem(col('id'))],
        from: users,
        where: And([
          Comparison(col('a'), ComparisonOp.eq, const Param(1, integer)),
          Or([
            Comparison(col('b'), ComparisonOp.lt, const Param(2, integer)),
            Comparison(col('c'), ComparisonOp.gte, const Param(3, integer)),
          ]),
        ]),
      ));
      expect(
          rendered.sql,
          endsWith(
              'WHERE ("t0"."a" = \$1 AND ("t0"."b" < \$2 OR "t0"."c" >= \$3))'));
      expect(rendered.values, [1, 2, 3]);
    });
  });

  group('expressions', () {
    test('comparison operators', () {
      const p = Param(1, integer);
      String op(ComparisonOp op) => where(Comparison(col('n', null), op, p));
      expect(op(ComparisonOp.eq), '"n" = \$1');
      expect(op(ComparisonOp.ne), '"n" <> \$1');
      expect(op(ComparisonOp.lt), '"n" < \$1');
      expect(op(ComparisonOp.lte), '"n" <= \$1');
      expect(op(ComparisonOp.gt), '"n" > \$1');
      expect(op(ComparisonOp.gte), '"n" >= \$1');
    });

    test('IS NULL and IS NOT NULL', () {
      expect(where(IsNull(col('n', null))), '"n" IS NULL');
      expect(where(IsNull(col('n', null), negated: true)), '"n" IS NOT NULL');
    });

    test('AND, OR and NOT are parenthesised', () {
      final a = IsNull(col('a', null));
      final b = IsNull(col('b', null));
      expect(where(And([a, b])), '("a" IS NULL AND "b" IS NULL)');
      expect(where(Or([a, b])), '("a" IS NULL OR "b" IS NULL)');
      expect(where(Not(a)), 'NOT ("a" IS NULL)');
      expect(
          where(Not(Or([
            a,
            And([b, a])
          ]))),
          'NOT (("a" IS NULL OR ("b" IS NULL AND "a" IS NULL)))');
    });

    test('empty AND is true, empty OR is false', () {
      expect(where(const And([])), 'TRUE');
      expect(where(const Or([])), 'FALSE');
      expect(where(SqlExpr.all), 'TRUE');
      expect(where(SqlExpr.none), 'FALSE');
    });

    test('IN and NOT IN', () {
      final values = [const Param(1, integer), const Param(2, integer)];
      expect(where(InList(col('n', null), values)), '"n" IN (\$1, \$2)');
      expect(where(InList(col('n', null), values, negated: true)),
          '"n" NOT IN (\$1, \$2)');
    });

    test('an empty IN list is false, an empty NOT IN list is true', () {
      // `IN ()` is a syntax error in PostgreSQL.
      final rendered = render(Select(
        columns: const [SelectItem(One())],
        from: const TableRef('t'),
        where: InList(col('n', null), const []),
      ));
      expect(rendered.sql, 'SELECT 1 FROM "t" WHERE FALSE');
      expect(rendered.parameters, isEmpty);
      expect(where(InList(col('n', null), const [], negated: true)), 'TRUE');
    });

    test('row values for multi-column IN', () {
      expect(
        where(InList(
          Tuple([col('a', null), col('b', null)]),
          const [
            Tuple([Param(1, integer), Param('x', text)]),
            Tuple([Param(2, integer), Param('y', text)]),
          ],
        )),
        '("a", "b") IN ((\$1, \$2), (\$3, \$4))',
      );
    });

    test('EXISTS and NOT EXISTS', () {
      final sub = Select(
        columns: const [SelectItem(One())],
        from: const TableRef('posts', alias: 't1'),
        where: Comparison(col('authorId', 't1'), ComparisonOp.eq, col('id')),
      );
      expect(
        where(Exists(sub)),
        'EXISTS (SELECT 1 FROM "posts" AS "t1" WHERE "t1"."authorId" = "t0"."id")',
      );
      expect(where(Exists(sub, negated: true)), startsWith('NOT EXISTS ('));
    });
  });

  group('text matching', () {
    RenderedSql like(String text, LikeMode mode, {bool insensitive = false}) =>
        render(Select(
          columns: const [SelectItem(One())],
          from: const TableRef('t'),
          where:
              Like(col('name', null), text, mode, caseInsensitive: insensitive),
        ));

    test('contains, startsWith, endsWith and exact', () {
      expect(like('ab', LikeMode.contains).values, ['%ab%']);
      expect(like('ab', LikeMode.startsWith).values, ['ab%']);
      expect(like('ab', LikeMode.endsWith).values, ['%ab']);
      expect(like('ab', LikeMode.exact).values, ['ab']);
      expect(like('ab', LikeMode.contains).sql,
          endsWith(r'''WHERE "name" LIKE $1 ESCAPE '\' '''.trimRight()));
    });

    test('case-insensitive matching uses ILIKE', () {
      expect(like('ab', LikeMode.contains, insensitive: true).sql,
          contains('"name" ILIKE \$1'));
    });

    test('wildcards in the text are escaped, so they match literally', () {
      // 1.x passed these through, so "50%" matched "500 items".
      expect(like('50%', LikeMode.contains).values, [r'%50\%%']);
      expect(like('a_b', LikeMode.startsWith).values, [r'a\_b%']);
      expect(like(r'c:\dir', LikeMode.endsWith).values, [r'%c:\\dir']);
      expect(like(r'100%_\', LikeMode.exact).values, [r'100\%\_\\']);
    });

    test('the text is a parameter, not SQL', () {
      final rendered = like("' OR 1=1 --", LikeMode.contains);
      expect(rendered.sql, isNot(contains('OR 1=1')));
      expect(rendered.values, ["%' OR 1=1 --%"]);
    });
  });

  group('insert', () {
    test('columns, values and RETURNING', () {
      final rendered = render(Insert(
        table: const TableRef('users'),
        columns: const ['id', 'email'],
        rows: const [
          [Param('u1', text), Param('a@b.c', text)],
        ],
        returning: [
          SelectItem(col('id', null)),
          SelectItem(col('email', null))
        ],
      ));
      expect(
        rendered.sql,
        'INSERT INTO "users" ("id", "email") VALUES (\$1, \$2) '
        'RETURNING "id", "email"',
      );
      expect(rendered.values, ['u1', 'a@b.c']);
    });

    test('several rows', () {
      final rendered = render(const Insert(
        table: TableRef('t'),
        columns: ['a'],
        rows: [
          [Param(1, integer)],
          [Param(2, integer)],
        ],
      ));
      expect(rendered.sql, 'INSERT INTO "t" ("a") VALUES (\$1), (\$2)');
    });

    test('no columns inserts a row of defaults', () {
      expect(
        render(const Insert(table: TableRef('t'), columns: [], rows: [[]])).sql,
        'INSERT INTO "t" DEFAULT VALUES',
      );
    });

    test('ON CONFLICT DO UPDATE and DO NOTHING', () {
      const insert = Insert(
        table: TableRef('users'),
        columns: ['email', 'name'],
        rows: [
          [Param('a@b.c', text), Param('A', text)],
        ],
        onConflict: OnConflict(
          target: ['email'],
          action: DoUpdate([Assignment('name', Param('B', text))]),
        ),
      );
      final rendered = render(insert);
      expect(
        rendered.sql,
        'INSERT INTO "users" ("email", "name") VALUES (\$1, \$2) '
        'ON CONFLICT ("email") DO UPDATE SET "name" = \$3',
      );
      expect(rendered.values, ['a@b.c', 'A', 'B']);

      expect(
        render(const Insert(
          table: TableRef('t'),
          columns: ['a', 'b'],
          rows: [
            [Param(1, integer), Param(2, integer)],
          ],
          onConflict: OnConflict(target: ['a', 'b'], action: DoNothing()),
        )).sql,
        endsWith('ON CONFLICT ("a", "b") DO NOTHING'),
      );
    });
  });

  group('update and delete', () {
    test('update with a predicate and RETURNING', () {
      final rendered = render(Update(
        table: users,
        set: const [
          Assignment('name', Param('B', text)),
          Assignment('bio', Param(null, text)),
        ],
        where: Comparison(col('id'), ComparisonOp.eq, const Param('u1', text)),
        returning: [SelectItem(col('id'))],
      ));
      expect(
        rendered.sql,
        'UPDATE "users" AS "t0" SET "name" = \$1, "bio" = \$2 '
        'WHERE "t0"."id" = \$3 RETURNING "t0"."id"',
      );
      expect(rendered.values, ['B', null, 'u1']);
    });

    test('delete with a predicate', () {
      final rendered = render(Delete(
        table: users,
        where: Comparison(col('id'), ComparisonOp.eq, const Param('u1', text)),
      ));
      expect(rendered.sql, 'DELETE FROM "users" AS "t0" WHERE "t0"."id" = \$1');
    });

    test('a statement for every row has to say so, and shows it', () {
      // `where` is a required, non-nullable argument of Update and Delete:
      // leaving it out does not compile. A deliberate bulk statement passes
      // SqlExpr.all, and the SQL carries WHERE TRUE.
      expect(
        render(const Delete(table: TableRef('t'), where: SqlExpr.all)).sql,
        'DELETE FROM "t" WHERE TRUE',
      );
      expect(
        render(const Update(
          table: TableRef('t'),
          set: [Assignment('a', Param(1, integer))],
          where: SqlExpr.all,
        )).sql,
        'UPDATE "t" SET "a" = \$1 WHERE TRUE',
      );
    });
  });

  group('parameter types', () {
    WireType wire(SqlType type) => PostgresDialect.wireFor(type).wire;
    String? cast(SqlType type) => PostgresDialect.wireFor(type).cast;

    test('scalars follow the schema type and native type', () {
      expect(wire(const SqlType(ScalarKind.string)),
          const WireType(WireBase.text));
      expect(wire(const SqlType(ScalarKind.string, nativeType: 'VarChar')),
          const WireType(WireBase.text));
      expect(wire(const SqlType(ScalarKind.string, nativeType: 'Uuid')),
          const WireType(WireBase.uuid));
      expect(wire(const SqlType(ScalarKind.boolean)),
          const WireType(WireBase.boolean));
      expect(
          wire(const SqlType(ScalarKind.int)), const WireType(WireBase.int4));
      expect(wire(const SqlType(ScalarKind.int, nativeType: 'SmallInt')),
          const WireType(WireBase.int2));
      expect(wire(const SqlType(ScalarKind.bigInt)),
          const WireType(WireBase.int8));
      expect(wire(const SqlType(ScalarKind.float)),
          const WireType(WireBase.float8));
      expect(wire(const SqlType(ScalarKind.decimal)),
          const WireType(WireBase.numeric));
      expect(
          wire(const SqlType(ScalarKind.json)), const WireType(WireBase.jsonb));
      expect(wire(const SqlType(ScalarKind.json, nativeType: 'Json')),
          const WireType(WireBase.json));
      expect(wire(const SqlType(ScalarKind.bytes)),
          const WireType(WireBase.bytea));
    });

    test('DateTime: timestamp by default, timestamptz and date by native type',
        () {
      expect(wire(const SqlType(ScalarKind.dateTime)),
          const WireType(WireBase.timestamp));
      expect(wire(const SqlType(ScalarKind.dateTime, nativeType: 'Timestamp')),
          const WireType(WireBase.timestamp));
      expect(
          wire(const SqlType(ScalarKind.dateTime, nativeType: 'Timestamptz')),
          const WireType(WireBase.timestamptz));
      expect(wire(const SqlType(ScalarKind.dateTime, nativeType: 'Date')),
          const WireType(WireBase.date));
    });

    test('lists are arrays of the element type', () {
      expect(wire(const SqlType(ScalarKind.string, isList: true)),
          const WireType(WireBase.text, isArray: true));
      expect(wire(const SqlType(ScalarKind.int, isList: true)),
          const WireType(WireBase.int4, isArray: true));
    });

    test('types the driver cannot name are sent as text with a cast', () {
      expect(
          cast(const SqlType(ScalarKind.string, nativeType: 'Inet')), 'inet');
      expect(cast(const SqlType(ScalarKind.string, nativeType: 'Citext')),
          'citext');
      expect(cast(const SqlType(ScalarKind.decimal, nativeType: 'Money')),
          'money');
      expect(
          cast(const SqlType(ScalarKind.decimal, isList: true)), 'numeric[]');
      expect(wire(const SqlType(ScalarKind.decimal, isList: true)),
          const WireType(WireBase.text, isArray: true));
      expect(cast(const SqlType(ScalarKind.string)), isNull);
    });
  });

  group('enums', () {
    const status = EnumMeta(
      name: 'AppointmentStatus',
      dbName: 'RequestStatus',
      values: [
        EnumValueMeta(name: 'PENDING'),
        EnumValueMeta(name: 'IN_PROGRESS', dbName: 'in-progress'),
      ],
    );
    const type = SqlType(ScalarKind.enumeration, enumMeta: status);
    const listType =
        SqlType(ScalarKind.enumeration, enumMeta: status, isList: true);

    test('a parameter is the database label, cast to the database type', () {
      final rendered = render(Select(
        columns: const [SelectItem(One())],
        from: const TableRef('t'),
        where: Comparison(col('status', null), ComparisonOp.eq,
            const Param('IN_PROGRESS', type)),
      ));
      expect(rendered.sql,
          'SELECT 1 FROM "t" WHERE "status" = CAST(\$1 AS "RequestStatus")');
      expect(rendered.values, ['in-progress']);
      expect(rendered.parameters.single.type, const WireType(WireBase.text));
    });

    test('a list parameter is cast to an array of the database type', () {
      final rendered = render(const Insert(
        table: TableRef('t'),
        columns: ['roles'],
        rows: [
          [
            Param(['PENDING', 'IN_PROGRESS'], listType),
          ],
        ],
      ));
      expect(rendered.sql,
          'INSERT INTO "t" ("roles") VALUES (CAST(\$1 AS "RequestStatus"[]))');
      expect(rendered.values, [
        ['PENDING', 'in-progress'],
      ]);
      expect(rendered.parameters.single.type,
          const WireType(WireBase.text, isArray: true));
    });

    test('an enum in a database schema is qualified', () {
      const scoped = SqlType(
        ScalarKind.enumeration,
        enumMeta: EnumMeta(
          name: 'Mood',
          schema: 'audit',
          values: [EnumValueMeta(name: 'HAPPY')],
        ),
      );
      expect(
        where(Comparison(
            col('m', null), ComparisonOp.eq, const Param('HAPPY', scoped))),
        '"m" = CAST(\$1 AS "audit"."Mood")',
      );
    });

    test('enum columns are read as text', () {
      final read = dialect.readExpression(col('status'), type);
      final readList = dialect.readExpression(col('roles'), listType);
      final rendered = render(Select(
        columns: [SelectItem(read), SelectItem(readList)],
        from: users,
      ));
      expect(
        rendered.sql,
        'SELECT CAST("t0"."status" AS text), CAST("t0"."roles" AS text[]) '
        'FROM "users" AS "t0"',
      );
    });

    test('other columns are read as they are', () {
      final column = col('email');
      expect(dialect.readExpression(column, text), same(column));
      expect(
        dialect.readExpression(
            column, const SqlType(ScalarKind.decimal, nativeType: 'Decimal')),
        same(column),
      );
    });

    test('money is read as numeric', () {
      final read = dialect.readExpression(col('amount'),
          const SqlType(ScalarKind.decimal, nativeType: 'Money'));
      expect(
        render(Select(columns: [SelectItem(read)], from: users)).sql,
        'SELECT CAST("t0"."amount" AS numeric) FROM "users" AS "t0"',
      );
    });
  });
}
