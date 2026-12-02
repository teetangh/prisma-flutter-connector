import 'package:pfc_runtime/pfc_runtime.dart';
import 'package:test/test.dart';

void main() {
  group('Uuid.v4', () {
    test('has the canonical version 4 shape', () {
      final id = Uuid.v4();
      expect(id, hasLength(36));
      expect(Uuid.isV4(id), isTrue);
      expect(id[14], '4');
      expect('89ab'.contains(id[19]), isTrue);
      expect(id, id.toLowerCase());
    });

    test('values are distinct', () {
      final ids = {for (var i = 0; i < 5000; i++) Uuid.v4()};
      expect(ids, hasLength(5000));
    });

    test('isV4 rejects other shapes', () {
      expect(Uuid.isV4('550e8400-e29b-11d4-a716-446655440000'), isFalse);
      expect(Uuid.isV4('550E8400-E29B-41D4-A716-446655440000'), isFalse);
      expect(Uuid.isV4('cjld2cjxh0000qzrmn831i7rn'), isFalse);
      expect(Uuid.isV4(''), isFalse);
    });
  });

  group('Cuid.generate', () {
    test('has the cuid layout', () {
      final id = Cuid.generate();
      expect(id, matches(RegExp(r'^c[0-9a-z]{24}$')));
      expect(Cuid.isCuid(id), isTrue);
      expect(Uuid.isV4(id), isFalse);
    });

    test('carries the timestamp and a per-process counter', () {
      const millis = 1535421552101;
      final first = Cuid.generate(timestampMs: millis);
      final second = Cuid.generate(timestampMs: millis);
      expect(first.substring(1, 9), millis.toRadixString(36));
      final a = int.parse(first.substring(9, 13), radix: 36);
      final b = int.parse(second.substring(9, 13), radix: 36);
      expect((b - a) % 1679616, 1);
      expect(first.substring(13, 17), second.substring(13, 17));
    });

    test('values are distinct within one millisecond', () {
      final ids = {
        for (var i = 0; i < 5000; i++)
          Cuid.generate(timestampMs: 1535421552101),
      };
      expect(ids, hasLength(5000));
    });
  });
}
