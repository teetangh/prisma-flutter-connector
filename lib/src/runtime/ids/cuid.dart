/// Client-side generator for Prisma's `@default(cuid())`.
///
/// Prisma generates `cuid()` values in the client, not in the database, and
/// they follow the original cuid (version 1) layout, all in base 36:
///
/// ```text
/// c  jld2cjxh  0000     qzrm         n831i7rn
/// |  |         |        |            |
/// |  |         |        |            two random blocks (8 chars)
/// |  |         |        process fingerprint (4 chars)
/// |  |         per-process counter (4 chars, wraps at 36^4)
/// |  milliseconds since the Unix epoch (8 chars until the year 2059)
/// literal prefix
/// ```
///
/// Reference: the `cuid` JavaScript package (`index.js`, `lib/pad.js`,
/// `lib/fingerprint.js`).
library;

import 'dart:math';

/// Generates cuid (version 1) identifiers.
abstract final class Cuid {
  static const int _base = 36;
  static const int _blockSize = 4;

  /// 36^4: number of distinct values in one four-character block.
  static const int _discreteValues = 1679616;

  static final Random _random = _secureRandom();

  static int _counter = 0;

  /// Fingerprint of this process, fixed for its lifetime.
  ///
  /// The reference implementation derives it from the process id and the host
  /// name. Those need `dart:io`, which is not available on every platform this
  /// library compiles for, so four random base-36 characters are drawn once
  /// instead. The purpose is the same: to tell apart identifiers created by
  /// different processes in the same millisecond.
  static final String _fingerprint = _randomBlock();

  /// Matches the shape of a cuid: `c` followed by at least 24 base-36
  /// characters (the timestamp grows by one character in 2059).
  static final RegExp _shape = RegExp(r'^c[0-9a-z]{24,}$');

  /// Create a new identifier.
  ///
  /// [timestampMs] overrides the clock (milliseconds since the epoch) and is
  /// meant for tests.
  static String generate({int? timestampMs}) {
    final timestamp = (timestampMs ?? DateTime.now().millisecondsSinceEpoch)
        .toRadixString(_base);
    final counter = _pad(_nextCounter().toRadixString(_base));
    return 'c$timestamp$counter$_fingerprint${_randomBlock()}${_randomBlock()}';
  }

  /// Whether [value] has the shape of a cuid.
  static bool isCuid(String value) => _shape.hasMatch(value);

  static int _nextCounter() {
    if (_counter >= _discreteValues) _counter = 0;
    return _counter++;
  }

  static String _randomBlock() =>
      _pad(_random.nextInt(_discreteValues).toRadixString(_base));

  /// Left-pad with zeros to one block, keeping the last characters if longer.
  static String _pad(String value) {
    final padded = value.padLeft(_blockSize, '0');
    return padded.substring(padded.length - _blockSize);
  }

  static Random _secureRandom() {
    try {
      return Random.secure();
    } on UnsupportedError {
      return Random();
    }
  }
}
