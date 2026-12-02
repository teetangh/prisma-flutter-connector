/// Values are encoded and decoded by the column's schema type.
library;

import 'dart:typed_data';

import 'package:decimal/decimal.dart';
import 'package:pfc_runtime/pfc_runtime.dart';
import 'package:test/test.dart';

const codec = ValueCodec();

SqlType t(ScalarKind kind, {bool isList = false, String? nativeType}) =>
    SqlType(kind, isList: isList, nativeType: nativeType);

const mood = EnumMeta(
  name: 'Mood',
  values: [
    EnumValueMeta(name: 'HAPPY', dbName: 'happy'),
    EnumValueMeta(name: 'SAD'),
  ],
);
const moodType = SqlType(ScalarKind.enumeration, enumMeta: mood);
const moodList = SqlType(ScalarKind.enumeration, enumMeta: mood, isList: true);

final throwsInvalidValue = throwsA(isA<InvalidFieldValueException>());

void main() {
  group('encode', () {
    test('null stays null for every type', () {
      for (final kind in ScalarKind.values) {
        expect(codec.encode(null, t(kind)), isNull, reason: kind.name);
        expect(codec.encode(null, t(kind, isList: true)), isNull);
      }
    });

    test('String, bool, int, double pass through', () {
      expect(codec.encode('x', t(ScalarKind.string)), 'x');
      expect(codec.encode(true, t(ScalarKind.boolean)), true);
      expect(codec.encode(7, t(ScalarKind.int)), 7);
      expect(codec.encode(1.5, t(ScalarKind.float)), 1.5);
      expect(codec.encode(2, t(ScalarKind.float)), 2.0);
      expect(codec.encode(2, t(ScalarKind.float)), isA<double>());
    });

    test('BigInt becomes a 64-bit integer', () {
      expect(codec.encode(BigInt.from(42), t(ScalarKind.bigInt)), 42);
      expect(
        codec.encode(BigInt.parse('9007199254740993'), t(ScalarKind.bigInt)),
        9007199254740993,
      );
      expect(codec.encode(5, t(ScalarKind.bigInt)), 5);
    });

    test('a BigInt outside 64 bits is refused, not truncated', () {
      expect(
        () =>
            codec.encode(BigInt.two.pow(64), t(ScalarKind.bigInt), field: 'n'),
        throwsA(isA<InvalidFieldValueException>()
            .having((e) => e.field, 'field', 'n')
            .having((e) => e.message, 'message', contains('64-bit'))),
      );
    });

    test('Decimal is sent as its exact text', () {
      expect(codec.encode(Decimal.parse('0.10'), t(ScalarKind.decimal)), '0.1');
      expect(
        codec.encode(Decimal.parse('12345678901234567890.123456'),
            t(ScalarKind.decimal)),
        '12345678901234567890.123456',
      );
      expect(codec.encode(3, t(ScalarKind.decimal)), '3');
      expect(codec.encode(BigInt.from(4), t(ScalarKind.decimal)), '4');
    });

    test('a double is not accepted for a Decimal column', () {
      // 0.1 + 0.2 as a double is 0.30000000000000004: never let binary
      // floating point into a decimal column by accident.
      expect(() => codec.encode(0.1 + 0.2, t(ScalarKind.decimal)),
          throwsInvalidValue);
    });

    test('DateTime is sent as UTC', () {
      final local = DateTime(2030, 1, 2, 3, 4, 5);
      final encoded = codec.encode(local, t(ScalarKind.dateTime))! as DateTime;
      expect(encoded.isUtc, isTrue);
      expect(encoded.isAtSameMomentAs(local), isTrue);
    });

    test('Json passes through, whatever its shape', () {
      final value = {
        'a': [1, 'two', null, true],
      };
      expect(codec.encode(value, t(ScalarKind.json)), same(value));
      expect(codec.encode('text', t(ScalarKind.json)), 'text');
      expect(codec.encode(1, t(ScalarKind.json)), 1);
    });

    test('Bytes become a Uint8List', () {
      final encoded = codec.encode([1, 2, 255], t(ScalarKind.bytes));
      expect(encoded, isA<Uint8List>());
      expect(encoded, [1, 2, 255]);
      final already = Uint8List.fromList([9]);
      expect(codec.encode(already, t(ScalarKind.bytes)), same(already));
    });

    test('an enum value name becomes its database label', () {
      expect(codec.encode('HAPPY', moodType), 'happy');
      expect(codec.encode('SAD', moodType), 'SAD');
    });

    test('an unknown enum value name is refused and lists the valid ones', () {
      expect(
        () => codec.encode('ANGRY', moodType, field: 'mood'),
        throwsA(isA<InvalidFieldValueException>()
            .having((e) => e.message, 'message', contains('HAPPY, SAD'))
            .having((e) => e.field, 'field', 'mood')),
      );
      // The database label is not accepted in place of the name.
      expect(() => codec.encode('happy', moodType), throwsInvalidValue);
    });

    test('lists encode each element', () {
      expect(codec.encode(['a', 'b'], t(ScalarKind.string, isList: true)),
          ['a', 'b']);
      expect(codec.encode(['HAPPY', 'SAD'], moodList), ['happy', 'SAD']);
      expect(
        codec.encode(
            [Decimal.parse('1.5')], t(ScalarKind.decimal, isList: true)),
        ['1.5'],
      );
      expect(codec.encode(<String>[], t(ScalarKind.string, isList: true)),
          isEmpty);
    });

    test('a value of the wrong Dart type is refused', () {
      final cases = <(Object, SqlType)>[
        (1, t(ScalarKind.string)),
        ('1', t(ScalarKind.int)),
        (1.5, t(ScalarKind.int)),
        ('true', t(ScalarKind.boolean)),
        ('1', t(ScalarKind.bigInt)),
        ('1.5', t(ScalarKind.float)),
        ('1.5', t(ScalarKind.decimal)),
        ('2030-01-01', t(ScalarKind.dateTime)),
        ('abc', t(ScalarKind.bytes)),
        (1, moodType),
        ('a', t(ScalarKind.string, isList: true)),
        ([1], t(ScalarKind.string, isList: true)),
      ];
      for (final (value, type) in cases) {
        expect(() => codec.encode(value, type, field: 'f'), throwsInvalidValue,
            reason: '$value as ${type.kind.name}');
      }
    });

    test('the error names the field, the type and what was given', () {
      expect(
        () => codec.encode(1, t(ScalarKind.string), field: 'email'),
        throwsA(isA<InvalidFieldValueException>()
            .having((e) => e.field, 'field', 'email')
            .having((e) => e.expectedType, 'expectedType', 'string')
            .having((e) => e.message, 'message',
                'Field "email" of type string takes a String, but got a int.')),
      );
    });
  });

  group('decode', () {
    test('null stays null', () {
      for (final kind in ScalarKind.values) {
        expect(codec.decode(null, t(kind)), isNull, reason: kind.name);
      }
    });

    test('BigInt from the driver integer', () {
      final decoded = codec.decode(9007199254740993, t(ScalarKind.bigInt));
      expect(decoded, isA<BigInt>());
      expect(decoded, BigInt.parse('9007199254740993'));
    });

    test('Decimal from the driver text, exactly', () {
      final decoded = codec.decode('1234.560000', t(ScalarKind.decimal));
      expect(decoded, isA<Decimal>());
      expect(decoded, Decimal.parse('1234.56'));
      expect(codec.decode('0.1', t(ScalarKind.decimal)), Decimal.parse('0.1'));
      expect(
        codec.decode('99999999999999999999.999999', t(ScalarKind.decimal)),
        Decimal.parse('99999999999999999999.999999'),
      );
    });

    test('DateTime is always UTC', () {
      final decoded = codec.decode(
          DateTime(2030, 1, 2), t(ScalarKind.dateTime))! as DateTime;
      expect(decoded.isUtc, isTrue);
      final already = DateTime.utc(2030, 1, 2, 3, 4, 5, 678);
      expect(codec.decode(already, t(ScalarKind.dateTime)), already);
    });

    test('double from an integer-valued number', () {
      expect(codec.decode(2, t(ScalarKind.float)), 2.0);
      expect(codec.decode(2, t(ScalarKind.float)), isA<double>());
    });

    test('Json is returned as the driver decoded it', () {
      final value = {'a': 1};
      expect(codec.decode(value, t(ScalarKind.json)), same(value));
      expect(codec.decode([1, 2], t(ScalarKind.json)), [1, 2]);
    });

    test('Bytes', () {
      expect(codec.decode(Uint8List.fromList([1, 2]), t(ScalarKind.bytes)),
          isA<Uint8List>());
    });

    test('a database label becomes the enum value name', () {
      expect(codec.decode('happy', moodType), 'HAPPY');
      expect(codec.decode('SAD', moodType), 'SAD');
      expect(codec.decode(['happy', 'SAD'], moodList), ['HAPPY', 'SAD']);
    });

    test('an unknown label is an error by default', () {
      expect(
        () => codec.decode('angry', moodType, field: 'mood'),
        throwsA(isA<InvalidFieldValueException>()
            .having((e) => e.value, 'value', 'angry')
            .having((e) => e.message, 'message', contains('Regenerate'))),
      );
    });

    test('an unknown label can be passed through instead', () {
      const lenient =
          ValueCodec(unknownEnumValue: UnknownEnumValue.passThrough);
      expect(lenient.decode('angry', moodType), 'angry');
      expect(lenient.decode('happy', moodType), 'HAPPY');
      expect(lenient.decode(['angry', 'happy'], moodList), ['angry', 'HAPPY']);
    });

    test('lists decode each element', () {
      expect(codec.decode([1, 2], t(ScalarKind.bigInt, isList: true)),
          [BigInt.one, BigInt.two]);
      expect(codec.decode(['1.5', '2'], t(ScalarKind.decimal, isList: true)),
          [Decimal.parse('1.5'), Decimal.fromInt(2)]);
      expect(codec.decode(<Object?>[], t(ScalarKind.string, isList: true)),
          isEmpty);
    });

    test('a value the driver should not have returned is an error', () {
      expect(() => codec.decode(1, t(ScalarKind.string)), throwsInvalidValue);
      expect(() => codec.decode('x', t(ScalarKind.int)), throwsInvalidValue);
      expect(
          () => codec.decode('x', t(ScalarKind.boolean)), throwsInvalidValue);
      expect(() => codec.decode('not a number', t(ScalarKind.decimal)),
          throwsInvalidValue);
      expect(() => codec.decode('x', t(ScalarKind.string, isList: true)),
          throwsInvalidValue);
    });

    test('round trips', () {
      final values = <(Object, SqlType)>[
        ('text', t(ScalarKind.string)),
        (true, t(ScalarKind.boolean)),
        (42, t(ScalarKind.int)),
        (BigInt.parse('-9223372036854775808'), t(ScalarKind.bigInt)),
        (1.25, t(ScalarKind.float)),
        (Decimal.parse('18.123456'), t(ScalarKind.decimal)),
        (DateTime.utc(2030, 6, 1, 12), t(ScalarKind.dateTime)),
        ('HAPPY', moodType),
      ];
      for (final (value, type) in values) {
        expect(codec.decode(codec.encode(value, type), type), value,
            reason: '$value');
      }
    });
  });
}
