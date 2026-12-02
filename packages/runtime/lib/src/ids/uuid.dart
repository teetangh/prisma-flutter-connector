/// Client-side generator for `@default(uuid())`.
library;

import 'dart:math';

/// Generates UUIDs.
abstract final class Uuid {
  static final Random _random = _secureRandom();

  static final RegExp _v4Shape = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
  );

  /// A random (version 4, RFC 9562) UUID in lower-case canonical form.
  static String v4() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40; // version 4
    bytes[8] = (bytes[8] & 0x3f) | 0x80; // variant 10xx
    final hex = [
      for (final byte in bytes) byte.toRadixString(16).padLeft(2, '0'),
    ].join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20)}';
  }

  /// Whether [value] is a version 4 UUID in lower-case canonical form.
  static bool isV4(String value) => _v4Shape.hasMatch(value);

  static Random _secureRandom() {
    try {
      return Random.secure();
    } on UnsupportedError {
      return Random();
    }
  }
}
