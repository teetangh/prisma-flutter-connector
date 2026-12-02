/// Lexer for the Prisma schema language.
library;

import 'package:pfc_schema/src/diagnostics/diagnostic.dart';
import 'package:pfc_schema/src/lexer/token.dart';
import 'package:pfc_schema/src/source/source.dart';

/// Turns the text of one [SourceFile] into tokens.
///
/// Whitespace is dropped. Line terminators and comments are kept as tokens:
/// the grammar is line-oriented inside blocks, and documentation comments are
/// attached to declarations by the parser. The token list always ends with a
/// single [TokenType.eof] token.
final class Lexer {
  Lexer(this.file, this._diagnostics) : _text = file.text;

  final SourceFile file;
  final DiagnosticSink _diagnostics;
  final String _text;

  int _position = 0;
  final List<Token> _tokens = [];

  /// Tokenise [file], reporting problems to [diagnostics].
  static List<Token> tokenize(SourceFile file, DiagnosticSink diagnostics) =>
      Lexer(file, diagnostics)._run();

  List<Token> _run() {
    while (_position < _text.length) {
      _scanToken();
    }
    _tokens.add(Token(TokenType.eof, file.span(_text.length, _text.length)));
    return _tokens;
  }

  void _scanToken() {
    final start = _position;
    final unit = _text.codeUnitAt(_position);

    switch (unit) {
      case 0x20 || 0x09: // space, tab
        _position++;
        return;
      case 0x0A: // \n
        _position++;
        _add(TokenType.newline, start);
        return;
      case 0x0D: // \r or \r\n
        _position++;
        if (_peekUnit() == 0x0A) _position++;
        _add(TokenType.newline, start);
        return;
      case 0x7B:
        return _single(TokenType.leftBrace);
      case 0x7D:
        return _single(TokenType.rightBrace);
      case 0x28:
        return _single(TokenType.leftParen);
      case 0x29:
        return _single(TokenType.rightParen);
      case 0x5B:
        return _single(TokenType.leftBracket);
      case 0x5D:
        return _single(TokenType.rightBracket);
      case 0x2C:
        return _single(TokenType.comma);
      case 0x3A:
        return _single(TokenType.colon);
      case 0x3D:
        return _single(TokenType.equals);
      case 0x2E:
        return _single(TokenType.dot);
      case 0x3F:
        return _single(TokenType.question);
      case 0x21:
        return _single(TokenType.bang);
      case 0x40: // @
        _position++;
        if (_peekUnit() == 0x40) {
          _position++;
          _add(TokenType.atAt, start);
        } else {
          _add(TokenType.at, start);
        }
        return;
      case 0x22: // "
        return _scanString();
      case 0x2F: // /
        if (_peekUnit(1) == 0x2F) return _scanLineComment();
        if (_peekUnit(1) == 0x2A) return _scanBlockComment();
      case 0x2D: // -
        if (_isDigit(_peekUnit(1))) return _scanWord();
    }

    if (_isWordStart(unit)) return _scanWord();

    // Anything else cannot start a token. Report it once and move on, taking
    // care not to split a surrogate pair.
    _position++;
    if (_isHighSurrogate(unit) && _isLowSurrogate(_peekUnit())) _position++;
    final span = file.span(start, _position);
    _diagnostics.error(
      DiagnosticCode.unexpectedCharacter,
      'Unexpected character "${span.text}".',
      span,
    );
    _tokens.add(Token(TokenType.unknown, span));
  }

  void _single(TokenType type) {
    final start = _position;
    _position++;
    _add(type, start);
  }

  void _add(TokenType type, int start, {String? value}) {
    _tokens.add(Token(type, file.span(start, _position), value: value));
  }

  /// An identifier or a number.
  ///
  /// Identifiers may contain `-` and `_` after the first character and may
  /// start with a digit, so `123` is a number while `123abc` and `linux-musl`
  /// are identifiers. A leading `-` is only ever the sign of a number.
  void _scanWord() {
    final start = _position;
    final negative = _text.codeUnitAt(_position) == 0x2D;
    if (negative) _position++;

    final wordStart = _position;
    while (_position < _text.length &&
        _isWordPart(_text.codeUnitAt(_position), allowHyphen: !negative)) {
      _position++;
    }

    final word = _text.substring(wordStart, _position);
    if (!_isAllDigits(word)) {
      // `-abc` is not a token: report the sign, keep the word.
      if (negative) {
        _diagnostics.error(
          DiagnosticCode.unexpectedCharacter,
          'Unexpected character "-".',
          file.span(start, start + 1),
        );
        _tokens.add(Token(TokenType.unknown, file.span(start, start + 1)));
        _tokens
            .add(Token(TokenType.identifier, file.span(wordStart, _position)));
        return;
      }
      _add(TokenType.identifier, start);
      return;
    }

    // Optional fraction: a dot followed by at least one digit.
    if (_peekUnit() == 0x2E && _isDigit(_peekUnit(1))) {
      _position++;
      while (_isDigit(_peekUnit())) {
        _position++;
      }
    }
    _add(TokenType.number, start);
  }

  void _scanLineComment() {
    final start = _position;
    _position += 2;
    final isDoc = _peekUnit() == 0x2F;
    if (isDoc) _position++;
    final contentStart = _position;
    while (_position < _text.length) {
      final unit = _text.codeUnitAt(_position);
      if (unit == 0x0A || unit == 0x0D) break;
      _position++;
    }
    _add(
      isDoc ? TokenType.docComment : TokenType.comment,
      start,
      value: _text.substring(contentStart, _position),
    );
  }

  void _scanBlockComment() {
    final start = _position;
    _position += 2;
    final end = _text.indexOf('*/', _position);
    if (end < 0) {
      _position = _text.length;
      _diagnostics.error(
        DiagnosticCode.unterminatedComment,
        'This comment is never closed. Add "*/".',
        file.span(start, start + 2),
      );
    } else {
      _position = end + 2;
    }
    _add(TokenType.blockComment, start);
  }

  void _scanString() {
    final start = _position;
    _position++; // opening quote
    final buffer = StringBuffer();

    while (true) {
      if (_position >= _text.length) {
        return _unterminatedString(start, buffer);
      }
      final unit = _text.codeUnitAt(_position);
      if (unit == 0x0A || unit == 0x0D) {
        return _unterminatedString(start, buffer);
      }
      if (unit == 0x22) {
        _position++;
        _add(TokenType.string, start, value: buffer.toString());
        return;
      }
      if (unit == 0x5C) {
        _scanEscape(buffer);
        continue;
      }
      buffer.writeCharCode(unit);
      _position++;
    }
  }

  void _unterminatedString(int start, StringBuffer buffer) {
    _diagnostics.error(
      DiagnosticCode.unterminatedString,
      'This string is never closed. Strings cannot span lines.',
      file.span(start, _position),
    );
    _add(TokenType.string, start, value: buffer.toString());
  }

  /// Decode one backslash escape (the same set JSON allows).
  void _scanEscape(StringBuffer buffer) {
    final start = _position;
    _position++; // backslash
    if (_position >= _text.length) return;

    final unit = _text.codeUnitAt(_position);
    _position++;
    switch (unit) {
      case 0x22:
        buffer.write('"');
      case 0x5C:
        buffer.write(r'\');
      case 0x2F:
        buffer.write('/');
      case 0x62: // b
        buffer.writeCharCode(0x08);
      case 0x66: // f
        buffer.writeCharCode(0x0C);
      case 0x6E: // n
        buffer.write('\n');
      case 0x72: // r
        buffer.write('\r');
      case 0x74: // t
        buffer.write('\t');
      case 0x75: // u
        final codeUnit = _scanHex4();
        if (codeUnit == null) {
          _diagnostics.error(
            DiagnosticCode.invalidEscape,
            r'Invalid unicode escape. Expected four hexadecimal digits after "\u".',
            file.span(start, _position),
          );
        } else {
          buffer.writeCharCode(codeUnit);
        }
      default:
        // Not a known escape. Undo the consumption of a line terminator so
        // the caller reports the unterminated string at the right place.
        if (unit == 0x0A || unit == 0x0D) {
          _position--;
          return;
        }
        _diagnostics.error(
          DiagnosticCode.invalidEscape,
          'Unknown escape sequence "${_text.substring(start, _position)}". '
          r'A literal backslash is written as "\\".',
          file.span(start, _position),
        );
        buffer.writeCharCode(unit);
    }
  }

  int? _scanHex4() {
    if (_position + 4 > _text.length) return null;
    final digits = _text.substring(_position, _position + 4);
    final value = int.tryParse(digits, radix: 16);
    if (value == null || !RegExp(r'^[0-9a-fA-F]{4}$').hasMatch(digits)) {
      return null;
    }
    _position += 4;
    return value;
  }

  int _peekUnit([int ahead = 0]) {
    final index = _position + ahead;
    return index < _text.length ? _text.codeUnitAt(index) : -1;
  }

  static bool _isDigit(int unit) => unit >= 0x30 && unit <= 0x39;

  static bool _isLetter(int unit) =>
      (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A);

  static bool _isWordStart(int unit) =>
      _isLetter(unit) || _isDigit(unit) || unit == 0x5F;

  static bool _isWordPart(int unit, {required bool allowHyphen}) =>
      _isWordStart(unit) || (allowHyphen && unit == 0x2D);

  static bool _isAllDigits(String word) {
    if (word.isEmpty) return false;
    for (var i = 0; i < word.length; i++) {
      if (!_isDigit(word.codeUnitAt(i))) return false;
    }
    return true;
  }

  static bool _isHighSurrogate(int unit) => unit >= 0xD800 && unit <= 0xDBFF;

  static bool _isLowSurrogate(int unit) => unit >= 0xDC00 && unit <= 0xDFFF;
}
