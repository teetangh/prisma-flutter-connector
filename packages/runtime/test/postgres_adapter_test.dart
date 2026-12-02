import 'dart:typed_data';

import 'package:pfc_runtime/pfc_runtime.dart';
import 'package:pfc_runtime/postgres.dart';
import 'package:postgres/postgres.dart' as pg;
import 'package:test/test.dart';

/// A server error as the driver reports it.
pg.ServerException serverError(String code, {String? constraint}) {
  return _FakeServerException(code, constraint);
}

final class _FakeServerException implements pg.ServerException {
  _FakeServerException(this._code, this._constraint);

  final String _code;
  final String? _constraint;

  @override
  String? get code => _code;

  @override
  String? get constraintName => _constraint;

  @override
  String get message => 'server said $_code';

  @override
  pg.Severity get severity => pg.Severity.error;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  group('typedValue', () {
    pg.TypedValue<Object> typed(Object? value, WireBase base,
            {bool isArray = false}) =>
        typedValue(BoundParameter(value, WireType(base, isArray: isArray)));

    test('scalars carry the PostgreSQL type of their column', () {
      expect(typed('a', WireBase.text).type, pg.Type.text);
      expect(typed('a', WireBase.uuid).type, pg.Type.uuid);
      expect(typed(true, WireBase.boolean).type, pg.Type.boolean);
      expect(typed(1, WireBase.int2).type, pg.Type.smallInteger);
      expect(typed(1, WireBase.int4).type, pg.Type.integer);
      expect(typed(1, WireBase.int8).type, pg.Type.bigInteger);
      expect(typed(1.5, WireBase.float8).type, pg.Type.double);
      expect(typed('1.50', WireBase.numeric).type, pg.Type.numeric);
      expect(typed(DateTime.utc(2030), WireBase.timestamp).type,
          pg.Type.timestamp);
      expect(typed(DateTime.utc(2030), WireBase.timestamptz).type,
          pg.Type.timestampTz);
      expect(typed(DateTime.utc(2030), WireBase.date).type, pg.Type.date);
      expect(typed({'a': 1}, WireBase.json).type, pg.Type.json);
      expect(typed({'a': 1}, WireBase.jsonb).type, pg.Type.jsonb);
      expect(typed(Uint8List(2), WireBase.bytea).type, pg.Type.byteArray);
    });

    test('values pass through unchanged', () {
      expect(typed('a', WireBase.text).value, 'a');
      expect(typed(null, WireBase.text).value, isNull);
      expect(typed('12.340', WireBase.numeric).value, '12.340');
      expect(typed([1, 'x'], WireBase.jsonb).value, [1, 'x']);
    });

    test('a null Json parameter is SQL NULL', () {
      expect(typed(null, WireBase.jsonb).isSqlNull, isTrue);
      expect(typed(null, WireBase.json).isSqlNull, isTrue);
      expect(typed({'a': null}, WireBase.jsonb).isSqlNull, isFalse);
    });

    test('lists carry array types', () {
      expect(
          typed(['a'], WireBase.text, isArray: true).type, pg.Type.textArray);
      expect(
          typed([1], WireBase.int4, isArray: true).type, pg.Type.integerArray);
      expect(typed([1], WireBase.int8, isArray: true).type,
          pg.Type.bigIntegerArray);
      expect(typed([true], WireBase.boolean, isArray: true).type,
          pg.Type.booleanArray);
      expect(typed([1.5], WireBase.float8, isArray: true).type,
          pg.Type.doubleArray);
      expect(
        typed([DateTime.utc(2030)], WireBase.timestamptz, isArray: true).type,
        pg.Type.timestampTzArray,
      );
      // Numeric lists travel as text[]; the dialect adds the cast.
      final numeric = typed(['1.5', '2'], WireBase.numeric, isArray: true);
      expect(numeric.type, pg.Type.textArray);
      expect(numeric.value, ['1.5', '2']);
      expect(typed(null, WireBase.text, isArray: true).value, isNull);
    });

    test('a value of the wrong Dart type is not sent', () {
      expect(() => typed(1, WireBase.text), throwsA(isA<TypeError>()));
      expect(() => typed('1', WireBase.int4), throwsA(isA<TypeError>()));
    });
  });

  group('mapPostgresError', () {
    test('constraint violations', () {
      final unique = mapPostgresError(
        serverError('23505', constraint: 'users_email_key'),
      );
      expect(unique, isA<UniqueConstraintException>());
      expect(unique.originalError, isA<pg.ServerException>());
      expect(
          mapPostgresError(serverError('23503')), isA<ForeignKeyException>());
      expect(
          mapPostgresError(serverError('23502')), isA<ConstraintException>());
      expect(
          mapPostgresError(serverError('23514')), isA<ConstraintException>());
    });

    test('serialization failures and deadlocks can be retried', () {
      for (final code in ['40001', '40P01']) {
        final error = mapPostgresError(serverError(code));
        expect(error, isA<TransactionException>());
        expect(error.context?['sqlState'], code);
      }
    });

    test('authentication failures', () {
      expect(mapPostgresError(serverError('28P01')),
          isA<AuthenticationException>());
    });

    test('an unknown server error keeps its SQLSTATE', () {
      final error = mapPostgresError(serverError('XX000'));
      expect(error, isA<PrismaException>());
      expect(error.originalError, isA<pg.ServerException>());
    });

    test('a driver error that is not from the server is a connection error',
        () {
      final error = mapPostgresError(pg.PgException('socket closed'));
      expect(error, isA<ConnectionException>());
    });
  });
}
