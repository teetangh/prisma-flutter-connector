/// The PostgreSQL dialect.
library;

import 'package:pfc_runtime/src/codec/codec.dart';
import 'package:pfc_runtime/src/metadata/metadata.dart';
import 'package:pfc_runtime/src/sql/ast.dart';
import 'package:pfc_runtime/src/sql/dialect.dart';

/// Renders SQL trees as PostgreSQL.
final class PostgresDialect implements SqlDialect {
  const PostgresDialect();

  @override
  String get name => 'postgresql';

  @override
  RenderedSql render(
    SqlStatement statement, {
    ValueCodec codec = const ValueCodec(),
  }) {
    final renderer = _Renderer(codec);
    renderer.statement(statement);
    return RenderedSql(renderer.sql.toString(), renderer.parameters);
  }

  @override
  SqlExpr readExpression(ColumnRef column, SqlType type) {
    // The driver has no decoder for enum types (their OIDs are assigned per
    // database), for `money`, or for arrays of `numeric`: read those as
    // text, or as `numeric` for money, and let the codec parse them.
    if (type.kind == ScalarKind.enumeration) {
      return Cast(column, type, asText: true);
    }
    if (type.kind == ScalarKind.decimal) {
      if (type.isList) return Cast(column, type, asText: true);
      if (type.nativeType == 'Money') {
        return Cast(column, const SqlType(ScalarKind.decimal));
      }
    }
    return column;
  }

  /// How a parameter of [type] is sent, and the type it has to be cast to
  /// in the statement when the wire type alone does not say enough.
  static ({WireType wire, String? cast}) wireFor(SqlType type) {
    final list = type.isList;
    WireType wire(WireBase base) => WireType(base, isArray: list);
    String suffix(String name) => list ? '$name[]' : name;

    switch (type.kind) {
      case ScalarKind.string:
        return switch (type.nativeType) {
          'Uuid' => (wire: wire(WireBase.uuid), cast: null),
          'Inet' => (wire: wire(WireBase.text), cast: suffix('inet')),
          'Xml' => (wire: wire(WireBase.text), cast: suffix('xml')),
          'Citext' => (wire: wire(WireBase.text), cast: suffix('citext')),
          'Bit' => (wire: wire(WireBase.text), cast: suffix('bit')),
          'VarBit' => (wire: wire(WireBase.text), cast: suffix('varbit')),
          _ => (wire: wire(WireBase.text), cast: null),
        };
      case ScalarKind.boolean:
        return (wire: wire(WireBase.boolean), cast: null);
      case ScalarKind.int:
        return type.nativeType == 'SmallInt'
            ? (wire: wire(WireBase.int2), cast: null)
            : (wire: wire(WireBase.int4), cast: null);
      case ScalarKind.bigInt:
        return (wire: wire(WireBase.int8), cast: null);
      case ScalarKind.float:
        return (wire: wire(WireBase.float8), cast: null);
      case ScalarKind.decimal:
        if (type.nativeType == 'Money') {
          return (wire: wire(WireBase.text), cast: suffix('money'));
        }
        // The driver has no array type for numeric: send text, cast back.
        return list
            ? (wire: wire(WireBase.text), cast: 'numeric[]')
            : (wire: wire(WireBase.numeric), cast: null);
      case ScalarKind.dateTime:
        return switch (type.nativeType) {
          'Timestamptz' => (wire: wire(WireBase.timestamptz), cast: null),
          'Date' => (wire: wire(WireBase.date), cast: null),
          // Prisma's default for DateTime on PostgreSQL is timestamp(3).
          _ => (wire: wire(WireBase.timestamp), cast: null),
        };
      case ScalarKind.json:
        // json[] / jsonb[]: the driver's array type is jsonb[] only.
        if (type.nativeType == 'Json') {
          return list
              ? (wire: wire(WireBase.jsonb), cast: 'json[]')
              : (wire: wire(WireBase.json), cast: null);
        }
        return (wire: wire(WireBase.jsonb), cast: null);
      case ScalarKind.bytes:
        return (wire: wire(WireBase.bytea), cast: null);
      case ScalarKind.enumeration:
        // Sent as text and cast to the enum type by name.
        return (wire: wire(WireBase.text), cast: null);
    }
  }
}

final class _Renderer {
  _Renderer(this.codec);

  final ValueCodec codec;
  final StringBuffer sql = StringBuffer();
  final List<BoundParameter> parameters = [];

  /// The one place an identifier is quoted.
  static String quote(String identifier) =>
      '"${identifier.replaceAll('"', '""')}"';

  void statement(SqlStatement statement) {
    switch (statement) {
      case Select():
        _select(statement);
      case Insert():
        _insert(statement);
      case Update():
        _update(statement);
      case Delete():
        _delete(statement);
    }
  }

  void _table(TableRef table, {bool withAlias = true}) {
    final schema = table.schema;
    if (schema != null) sql.write('${quote(schema)}.');
    sql.write(quote(table.name));
    final alias = table.alias;
    if (withAlias && alias != null) sql.write(' AS ${quote(alias)}');
  }

  void _items(List<SelectItem> items) {
    for (var i = 0; i < items.length; i++) {
      if (i > 0) sql.write(', ');
      expression(items[i].expression);
      final alias = items[i].alias;
      if (alias != null) sql.write(' AS ${quote(alias)}');
    }
  }

  void _select(Select select) {
    sql.write('SELECT ');
    _items(select.columns);
    sql.write(' FROM ');
    _table(select.from);
    for (final join in select.joins) {
      sql.write(switch (join.type) {
        JoinType.inner => ' INNER JOIN ',
        JoinType.left => ' LEFT JOIN ',
      });
      _table(join.table);
      sql.write(' ON ');
      expression(join.on);
    }
    final where = select.where;
    if (where != null) {
      sql.write(' WHERE ');
      expression(where);
    }
    if (select.orderBy.isNotEmpty) {
      sql.write(' ORDER BY ');
      for (var i = 0; i < select.orderBy.length; i++) {
        if (i > 0) sql.write(', ');
        final term = select.orderBy[i];
        expression(term.expression);
        sql.write(switch (term.direction) {
          SortDirection.asc => ' ASC',
          SortDirection.desc => ' DESC',
        });
        sql.write(switch (term.nulls) {
          null => '',
          NullsPosition.first => ' NULLS FIRST',
          NullsPosition.last => ' NULLS LAST',
        });
      }
    }
    final limit = select.limit;
    if (limit != null) {
      sql.write(' LIMIT ');
      _bind(limit, const WireType(WireBase.int8), null);
    }
    final offset = select.offset;
    if (offset != null) {
      sql.write(' OFFSET ');
      _bind(offset, const WireType(WireBase.int8), null);
    }
  }

  void _insert(Insert insert) {
    sql.write('INSERT INTO ');
    _table(insert.table);
    if (insert.columns.isEmpty) {
      sql.write(' DEFAULT VALUES');
    } else {
      sql.write(' (${insert.columns.map(quote).join(', ')}) VALUES ');
      for (var r = 0; r < insert.rows.length; r++) {
        if (r > 0) sql.write(', ');
        sql.write('(');
        final row = insert.rows[r];
        for (var c = 0; c < row.length; c++) {
          if (c > 0) sql.write(', ');
          expression(row[c]);
        }
        sql.write(')');
      }
    }
    final conflict = insert.onConflict;
    if (conflict != null) {
      sql.write(' ON CONFLICT (${conflict.target.map(quote).join(', ')})');
      switch (conflict.action) {
        case DoNothing():
          sql.write(' DO NOTHING');
        case DoUpdate(:final assignments):
          sql.write(' DO UPDATE SET ');
          _assignments(assignments);
      }
    }
    _returning(insert.returning);
  }

  void _update(Update update) {
    sql.write('UPDATE ');
    _table(update.table);
    sql.write(' SET ');
    _assignments(update.set);
    sql.write(' WHERE ');
    expression(update.where);
    _returning(update.returning);
  }

  void _delete(Delete delete) {
    sql.write('DELETE FROM ');
    _table(delete.table);
    sql.write(' WHERE ');
    expression(delete.where);
    _returning(delete.returning);
  }

  void _assignments(List<Assignment> assignments) {
    for (var i = 0; i < assignments.length; i++) {
      if (i > 0) sql.write(', ');
      sql.write('${quote(assignments[i].column)} = ');
      expression(assignments[i].value);
    }
  }

  void _returning(List<SelectItem> returning) {
    if (returning.isEmpty) return;
    sql.write(' RETURNING ');
    _items(returning);
  }

  void _bind(Object? value, WireType type, String? cast) {
    parameters.add(BoundParameter(value, type));
    final placeholder = '\$${parameters.length}';
    sql.write(cast == null ? placeholder : 'CAST($placeholder AS $cast)');
  }

  String _enumTypeName(SqlType type) {
    final meta = type.enumMeta!;
    final schema = meta.schema;
    final name = schema == null
        ? quote(meta.dbName)
        : '${quote(schema)}.${quote(meta.dbName)}';
    return type.isList ? '$name[]' : name;
  }

  String _typeName(SqlType type) {
    if (type.kind == ScalarKind.enumeration) return _enumTypeName(type);
    final base = switch (type.kind) {
      ScalarKind.string => 'text',
      ScalarKind.boolean => 'boolean',
      ScalarKind.int => 'integer',
      ScalarKind.bigInt => 'bigint',
      ScalarKind.float => 'double precision',
      ScalarKind.decimal => 'numeric',
      ScalarKind.dateTime => 'timestamp',
      ScalarKind.json => 'jsonb',
      ScalarKind.bytes => 'bytea',
      ScalarKind.enumeration => 'text',
    };
    return type.isList ? '$base[]' : base;
  }

  void _param(Param param) {
    final type = param.type;
    final encoded = codec.encode(param.value, type);
    final mapping = PostgresDialect.wireFor(type);
    final cast = type.kind == ScalarKind.enumeration
        ? _enumTypeName(type)
        : mapping.cast;
    _bind(encoded, mapping.wire, cast);
  }

  void _list(List<SqlExpr> expressions, String separator) {
    for (var i = 0; i < expressions.length; i++) {
      if (i > 0) sql.write(separator);
      expression(expressions[i]);
    }
  }

  void expression(SqlExpr expression) {
    switch (expression) {
      case ColumnRef(:final column, :final qualifier):
        if (qualifier != null) sql.write('${quote(qualifier)}.');
        sql.write(quote(column));
      case Param():
        _param(expression);
      case BoolLiteral(:final value):
        sql.write(value ? 'TRUE' : 'FALSE');
      case One():
        sql.write('1');
      case Comparison(:final left, :final op, :final right):
        this.expression(left);
        sql.write(switch (op) {
          ComparisonOp.eq => ' = ',
          ComparisonOp.ne => ' <> ',
          ComparisonOp.lt => ' < ',
          ComparisonOp.lte => ' <= ',
          ComparisonOp.gt => ' > ',
          ComparisonOp.gte => ' >= ',
        });
        this.expression(right);
      case IsNull(:final operand, :final negated):
        this.expression(operand);
        sql.write(negated ? ' IS NOT NULL' : ' IS NULL');
      case And(:final operands):
        if (operands.isEmpty) {
          sql.write('TRUE');
        } else {
          sql.write('(');
          _list(operands, ' AND ');
          sql.write(')');
        }
      case Or(:final operands):
        if (operands.isEmpty) {
          sql.write('FALSE');
        } else {
          sql.write('(');
          _list(operands, ' OR ');
          sql.write(')');
        }
      case Not(:final operand):
        sql.write('NOT (');
        this.expression(operand);
        sql.write(')');
      case InList(:final operand, :final values, :final negated):
        if (values.isEmpty) {
          // `IN ()` is not valid SQL. Nothing is in an empty list.
          sql.write(negated ? 'TRUE' : 'FALSE');
        } else {
          this.expression(operand);
          sql.write(negated ? ' NOT IN (' : ' IN (');
          _list(values, ', ');
          sql.write(')');
        }
      case Tuple(:final elements):
        sql.write('(');
        _list(elements, ', ');
        sql.write(')');
      case Like(
          :final operand,
          :final text,
          :final mode,
          :final caseInsensitive
        ):
        this.expression(operand);
        sql.write(caseInsensitive ? ' ILIKE ' : ' LIKE ');
        final escaped = text
            .replaceAll(r'\', r'\\')
            .replaceAll('%', r'\%')
            .replaceAll('_', r'\_');
        final pattern = switch (mode) {
          LikeMode.contains => '%$escaped%',
          LikeMode.startsWith => '$escaped%',
          LikeMode.endsWith => '%$escaped',
          LikeMode.exact => escaped,
        };
        _bind(pattern, const WireType(WireBase.text), null);
        sql.write(r" ESCAPE '\'");
      case Exists(:final query, :final negated):
        sql.write(negated ? 'NOT EXISTS (' : 'EXISTS (');
        _select(query);
        sql.write(')');
      case CountAll():
        sql.write('COUNT(*)');
      case Cast(:final operand, :final type, :final asText):
        sql.write('CAST(');
        this.expression(operand);
        sql.write(' AS ');
        sql.write(asText ? (type.isList ? 'text[]' : 'text') : _typeName(type));
        sql.write(')');
    }
  }
}
