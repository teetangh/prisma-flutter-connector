/// Tokens of the Prisma schema language.
library;

import 'package:pfc_schema/src/source/source.dart';

enum TokenType {
  /// A name: `model`, `User`, `db`, `my-binary-target`.
  identifier,

  /// A double-quoted string. [Token.value] holds the decoded text.
  string,

  /// A number: `1`, `-2`, `3.14`.
  number,

  /// `@`
  at,

  /// `@@`
  atAt,

  /// `{`
  leftBrace,

  /// `}`
  rightBrace,

  /// `(`
  leftParen,

  /// `)`
  rightParen,

  /// `[`
  leftBracket,

  /// `]`
  rightBracket,

  /// `,`
  comma,

  /// `:`
  colon,

  /// `=`
  equals,

  /// `.`
  dot,

  /// `?`
  question,

  /// `!`
  bang,

  /// One line terminator (`\n`, `\r\n` or `\r`).
  newline,

  /// A `//` comment. [Token.value] holds the text after the slashes.
  comment,

  /// A `///` documentation comment. [Token.value] holds its text.
  docComment,

  /// A `/* ... */` comment.
  blockComment,

  /// A character that cannot start any token. Already reported.
  unknown,

  /// End of the file.
  eof,
}

final class Token {
  const Token(this.type, this.span, {this.value});

  final TokenType type;
  final SourceSpan span;

  /// Decoded text for strings and comments, otherwise null.
  final String? value;

  /// The exact source text of the token.
  String get lexeme => span.text;

  /// Human-readable description for error messages.
  String get description => switch (type) {
        TokenType.eof => 'end of file',
        TokenType.newline => 'end of line',
        TokenType.string => 'string $lexeme',
        TokenType.identifier => '"$lexeme"',
        TokenType.number => 'number $lexeme',
        TokenType.comment ||
        TokenType.docComment ||
        TokenType.blockComment =>
          'comment',
        _ => '"$lexeme"',
      };

  @override
  String toString() =>
      '${type.name}(${type == TokenType.newline ? r'\n' : lexeme})';
}
