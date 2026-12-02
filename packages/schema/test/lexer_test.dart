import 'package:pfc_schema/pfc_schema.dart';
import 'package:test/test.dart';

({List<Token> tokens, List<Diagnostic> diagnostics}) lex(String text) {
  final sink = DiagnosticSink();
  final tokens = Lexer.tokenize(SourceFile('test.prisma', text), sink);
  return (tokens: tokens, diagnostics: sink.diagnostics);
}

/// Token types of [text], without the trailing end-of-file token.
List<TokenType> types(String text) {
  final tokens = lex(text).tokens;
  return [for (final t in tokens.take(tokens.length - 1)) t.type];
}

/// Lexemes of [text], without the trailing end-of-file token.
List<String> lexemes(String text) {
  final tokens = lex(text).tokens;
  return [for (final t in tokens.take(tokens.length - 1)) t.lexeme];
}

void main() {
  group('punctuation', () {
    test('every single-character token', () {
      expect(types('{ } ( ) [ ] , : = . ? !'), [
        TokenType.leftBrace,
        TokenType.rightBrace,
        TokenType.leftParen,
        TokenType.rightParen,
        TokenType.leftBracket,
        TokenType.rightBracket,
        TokenType.comma,
        TokenType.colon,
        TokenType.equals,
        TokenType.dot,
        TokenType.question,
        TokenType.bang,
      ]);
    });

    test('@ and @@ are different tokens', () {
      expect(types('@id @@id'), [
        TokenType.at,
        TokenType.identifier,
        TokenType.atAt,
        TokenType.identifier,
      ]);
    });

    test('three @ signs lex as @@ then @', () {
      expect(types('@@@'), [TokenType.atAt, TokenType.at]);
    });

    test('whitespace separates tokens and is dropped', () {
      expect(lexemes('  a\t b  '), ['a', 'b']);
    });
  });

  group('identifiers and numbers', () {
    test('names with digits and underscores', () {
      expect(lexemes('User user_2 _private A1'), [
        'User',
        'user_2',
        '_private',
        'A1',
      ]);
      expect(
          types('User user_2 _private A1'), everyElement(TokenType.identifier));
    });

    test('a hyphen is part of an identifier after the first character', () {
      expect(lexemes('linux-musl-openssl-3.0.x'), [
        'linux-musl-openssl-3',
        '.',
        '0',
        '.',
        'x',
      ]);
      expect(types('prisma-client-js'), [TokenType.identifier]);
    });

    test('integers and decimals are numbers', () {
      expect(types('0 42 3.14'), everyElement(TokenType.number));
      expect(lexemes('0 42 3.14'), ['0', '42', '3.14']);
    });

    test('a leading minus belongs to the number', () {
      expect(types('-1 -2.5'), everyElement(TokenType.number));
      expect(lexemes('-1 -2.5'), ['-1', '-2.5']);
    });

    test('digits followed by letters are an identifier', () {
      expect(types('2fa'), [TokenType.identifier]);
    });

    test('a dot without digits after it is not part of the number', () {
      expect(types('1.x'), [
        TokenType.number,
        TokenType.dot,
        TokenType.identifier,
      ]);
    });

    test('a number keeps its exact text', () {
      expect(lexemes('9007199254740993 1.50'), ['9007199254740993', '1.50']);
    });

    test('a minus that is not a sign is reported', () {
      final result = lex('-abc');
      expect(
          result.diagnostics.single.code, DiagnosticCode.unexpectedCharacter);
      expect(result.tokens.map((t) => t.type), [
        TokenType.unknown,
        TokenType.identifier,
        TokenType.eof,
      ]);
    });
  });

  group('strings', () {
    test('value is the decoded text, lexeme the source text', () {
      final token = lex('"hello"').tokens.first;
      expect(token.type, TokenType.string);
      expect(token.value, 'hello');
      expect(token.lexeme, '"hello"');
    });

    test('an empty string', () {
      expect(lex('""').tokens.first.value, '');
    });

    test('escapes are decoded', () {
      final token = lex(r'"a\"b\\c\/d\n\r\t\b\f"').tokens.first;
      expect(token.value, 'a"b\\c/d\n\r\t\b\f');
    });

    test('unicode escapes are decoded', () {
      expect(lex(r'"\u0041\u00e9"').tokens.first.value, 'A\u00e9');
    });

    test('characters that are special elsewhere are plain inside a string', () {
      final result = lex('"// not a comment { } @ ()"');
      expect(result.diagnostics, isEmpty);
      expect(result.tokens.first.value, '// not a comment { } @ ()');
      expect(result.tokens, hasLength(2));
    });

    test('non-ASCII text is kept', () {
      expect(
          lex('"na\u00efve \u2603"').tokens.first.value, 'na\u00efve \u2603');
    });

    test('an unknown escape is reported and the character kept', () {
      final result = lex(r'"a\qb"');
      expect(result.diagnostics.single.code, DiagnosticCode.invalidEscape);
      expect(result.tokens.first.value, 'aqb');
    });

    test('a bad unicode escape is reported', () {
      final result = lex(r'"\u12G4"');
      expect(result.diagnostics.single.code, DiagnosticCode.invalidEscape);
    });

    test('an unterminated string stops at the end of the line', () {
      final result = lex('"abc\nnext');
      expect(result.diagnostics.single.code, DiagnosticCode.unterminatedString);
      expect(result.tokens.map((t) => t.type), [
        TokenType.string,
        TokenType.newline,
        TokenType.identifier,
        TokenType.eof,
      ]);
      expect(result.tokens.first.value, 'abc');
    });

    test('an unterminated string at the end of the file', () {
      final result = lex('"abc');
      expect(result.diagnostics.single.code, DiagnosticCode.unterminatedString);
      expect(result.diagnostics.single.span.display, 'test.prisma:1:1');
    });
  });

  group('comments', () {
    test('// is a comment, /// a documentation comment', () {
      final tokens = lex('// plain\n/// doc').tokens;
      expect(tokens[0].type, TokenType.comment);
      expect(tokens[0].value, ' plain');
      expect(tokens[2].type, TokenType.docComment);
      expect(tokens[2].value, ' doc');
    });

    test('a comment ends at the line terminator, which stays a token', () {
      expect(types('a // c\nb'), [
        TokenType.identifier,
        TokenType.comment,
        TokenType.newline,
        TokenType.identifier,
      ]);
    });

    test('braces and quotes inside a comment are ignored', () {
      final result = lex('// { " } @@\nmodel');
      expect(result.diagnostics, isEmpty);
      expect(result.tokens.map((t) => t.type), [
        TokenType.comment,
        TokenType.newline,
        TokenType.identifier,
        TokenType.eof,
      ]);
    });

    test('four slashes are a documentation comment starting with a slash', () {
      final token = lex('//// banner ////').tokens.first;
      expect(token.type, TokenType.docComment);
      expect(token.value, '/ banner ////');
    });

    test('block comments may span lines', () {
      final result = lex('a /* one\ntwo */ b');
      expect(result.diagnostics, isEmpty);
      expect(result.tokens.map((t) => t.type), [
        TokenType.identifier,
        TokenType.blockComment,
        TokenType.identifier,
        TokenType.eof,
      ]);
    });

    test('an unterminated block comment is reported', () {
      final result = lex('a /* never closed');
      expect(
          result.diagnostics.single.code, DiagnosticCode.unterminatedComment);
    });

    test('a single slash is not a comment', () {
      expect(lex('a / b').diagnostics.single.code,
          DiagnosticCode.unexpectedCharacter);
    });
  });

  group('line terminators', () {
    test(r'\n, \r\n and \r each give one newline token', () {
      expect(types('a\nb\r\nc\rd'), [
        TokenType.identifier,
        TokenType.newline,
        TokenType.identifier,
        TokenType.newline,
        TokenType.identifier,
        TokenType.newline,
        TokenType.identifier,
      ]);
    });

    test(r'\r\n is one token of length two', () {
      final newline = lex('a\r\nb').tokens[1];
      expect(newline.span.length, 2);
    });
  });

  group('positions', () {
    test('spans give line and column, both starting at 1', () {
      final tokens = lex('model User {\n  id Int\n}').tokens;
      final id = tokens.firstWhere((t) => t.lexeme == 'id');
      expect(id.span.startLocation.line, 2);
      expect(id.span.startLocation.column, 3);
      expect(id.span.display, 'test.prisma:2:3');
    });

    test(r'columns are right after \r\n line endings', () {
      final tokens = lex('a\r\n  b').tokens;
      final b = tokens.firstWhere((t) => t.lexeme == 'b');
      expect(b.span.startLocation.line, 2);
      expect(b.span.startLocation.column, 3);
    });

    test('the end-of-file token sits at the end of the text', () {
      final eof = lex('abc').tokens.last;
      expect(eof.type, TokenType.eof);
      expect(eof.span.start, 3);
      expect(eof.span.length, 0);
    });

    test('an empty file has only the end-of-file token', () {
      expect(lex('').tokens.map((t) => t.type), [TokenType.eof]);
    });
  });

  group('unexpected characters', () {
    test('each is reported once with its position, and lexing continues', () {
      final result = lex('a # b \$ c');
      expect(result.diagnostics.map((d) => d.code),
          everyElement(DiagnosticCode.unexpectedCharacter));
      expect(result.diagnostics.map((d) => d.span.display), [
        'test.prisma:1:3',
        'test.prisma:1:7',
      ]);
      expect(
        result.tokens.where((t) => t.type == TokenType.identifier).length,
        3,
      );
    });

    test('a character outside the BMP is reported as one character', () {
      final result = lex('a \u{1F600} b');
      expect(result.diagnostics, hasLength(1));
      expect(result.diagnostics.single.span.length, 2);
    });
  });

  group('SourceFile', () {
    test('lineText returns a line without its terminator', () {
      final file = SourceFile('f', 'one\r\ntwo\nthree');
      expect(file.lineCount, 3);
      expect(file.lineText(1), 'one');
      expect(file.lineText(2), 'two');
      expect(file.lineText(3), 'three');
    });

    test('locationOf clamps offsets past the end', () {
      final file = SourceFile('f', 'ab');
      expect(file.locationOf(99).column, 3);
    });
  });
}
