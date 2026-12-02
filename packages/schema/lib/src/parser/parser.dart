/// Recursive-descent parser for the Prisma schema language.
library;

import 'package:pfc_schema/src/ast/ast.dart';
import 'package:pfc_schema/src/diagnostics/diagnostic.dart';
import 'package:pfc_schema/src/lexer/lexer.dart';
import 'package:pfc_schema/src/lexer/token.dart';
import 'package:pfc_schema/src/source/source.dart';

/// The syntax tree of one file together with what went wrong reading it.
final class ParseResult {
  ParseResult({required this.ast, required List<Diagnostic> diagnostics})
      : diagnostics = List.unmodifiable(diagnostics);

  final SchemaAst ast;
  final List<Diagnostic> diagnostics;

  bool get hasErrors => diagnostics.any((d) => d.isError);
}

/// Parses one schema file.
///
/// The parser never throws on bad input and never drops a line without
/// saying so: anything it cannot understand becomes a [Diagnostic], and it
/// resynchronises at the next line or block so that one mistake does not hide
/// the rest of the file.
///
/// Grammar, informally (`NL` is a line terminator):
///
/// ```text
/// schema      = { model | enum | config }
/// model       = ("model" | "view" | "type") NAME "{" { field | blockAttr } "}"
/// field       = NAME type { "@" path [args] } NL
/// type        = (NAME | "Unsupported" "(" STRING ")") ["?" | "[" "]"]
/// enum        = "enum" NAME "{" { NAME { "@" path [args] } NL | blockAttr } "}"
/// config      = ("datasource" | "generator") NAME "{" { NAME "=" expr NL } "}"
/// blockAttr   = "@@" path [args] NL
/// path        = NAME { "." NAME }
/// args        = "(" [ arg { "," arg } [","] ] ")"
/// arg         = [NAME ":"] expr
/// expr        = STRING | NUMBER | "[" [ expr { "," expr } [","] ] "]"
///             | path [args]
/// ```
///
/// Line terminators end a field, but are ignored between `(`...`)` and
/// `[`...`]`, so argument lists and arrays may span lines.
final class Parser {
  Parser._(this._file, this._tokens, this._diagnostics);

  final SourceFile _file;
  final List<Token> _tokens;
  final DiagnosticSink _diagnostics;
  int _index = 0;

  /// Documentation lines seen since the last declaration or blank line.
  final List<String> _pendingDocs = [];

  /// Token index the parser went back to after reporting a `(` or `[` that
  /// is never closed, so that an enclosing list does not report it again.
  int? _unclosedAt;

  /// Parse the text of [file].
  static ParseResult parse(SourceFile file) {
    final diagnostics = DiagnosticSink();
    // Block comments carry no meaning and may appear between any two
    // tokens, so they are dropped before parsing.
    final tokens = [
      for (final token in Lexer.tokenize(file, diagnostics))
        if (token.type != TokenType.blockComment) token,
    ];
    final parser = Parser._(file, tokens, diagnostics);
    final ast = parser._parseSchema();
    return ParseResult(ast: ast, diagnostics: diagnostics.diagnostics);
  }

  // ---------------------------------------------------------------------
  // Top level
  // ---------------------------------------------------------------------

  static const _blockKeywords = {
    'model',
    'view',
    'type',
    'enum',
    'datasource',
    'generator',
  };

  SchemaAst _parseSchema() {
    final declarations = <Declaration>[];
    while (true) {
      _skipBlockTrivia();
      final token = _peek;
      if (token.type == TokenType.eof) break;

      if (token.type == TokenType.identifier &&
          _blockKeywords.contains(token.lexeme)) {
        final declaration = _parseDeclaration();
        if (declaration != null) declarations.add(declaration);
        continue;
      }

      _pendingDocs.clear();
      if (token.type == TokenType.rightBrace) {
        _error(
          DiagnosticCode.unexpectedToken,
          'Unexpected "}": there is no open block to close.',
          token.span,
        );
        _advance();
        continue;
      }
      if (token.type != TokenType.unknown) {
        _error(
          DiagnosticCode.unexpectedToken,
          'Expected a block (model, view, type, enum, datasource or '
          'generator) but found ${token.description}.',
          token.span,
        );
      }
      _skipStrayTopLevel();
    }
    return SchemaAst(file: _file, declarations: declarations);
  }

  /// Skip a line that is not a declaration. If it opens a brace, skip the
  /// whole braced body so its contents are not reported one line at a time.
  void _skipStrayTopLevel() {
    while (!_isAtEnd && !_check(TokenType.newline)) {
      if (_check(TokenType.leftBrace)) {
        _skipBalancedBraces();
        return;
      }
      _advance();
    }
  }

  void _skipBalancedBraces() {
    var depth = 0;
    while (!_isAtEnd) {
      final type = _advance().type;
      if (type == TokenType.leftBrace) depth++;
      if (type == TokenType.rightBrace) {
        depth--;
        if (depth <= 0) return;
      }
    }
  }

  Declaration? _parseDeclaration() {
    final documentation = _takeDocs();
    final keyword = _advance();

    if (!_check(TokenType.identifier)) {
      _error(
        DiagnosticCode.expectedIdentifier,
        'Expected a name after "${keyword.lexeme}" but found '
        '${_peek.description}.',
        _peek.span,
      );
      _skipStrayTopLevel();
      return null;
    }
    final name = _identifier();

    if (keyword.lexeme == 'type' && _check(TokenType.equals)) {
      _error(
        DiagnosticCode.legacySyntax,
        'Type aliases ("type ${name.name} = ...") are no longer part of the '
        'schema language. Use the type directly on each field.',
        keyword.span.to(_peek.span),
      );
      _skipStrayTopLevel();
      return null;
    }

    if (!_check(TokenType.leftBrace)) {
      _error(
        DiagnosticCode.unexpectedToken,
        'Expected "{" to start the body of ${keyword.lexeme} "${name.name}" '
        'but found ${_peek.description}.',
        _peek.span,
      );
      _skipStrayTopLevel();
      return null;
    }
    final open = _advance();

    switch (keyword.lexeme) {
      case 'enum':
        return _parseEnumBody(keyword, name, open, documentation);
      case 'datasource':
        return _parseConfigBody(
            ConfigKeyword.datasource, keyword, name, open, documentation);
      case 'generator':
        return _parseConfigBody(
            ConfigKeyword.generator, keyword, name, open, documentation);
      default:
        final modelKeyword = switch (keyword.lexeme) {
          'view' => ModelKeyword.view,
          'type' => ModelKeyword.type,
          _ => ModelKeyword.model,
        };
        return _parseModelBody(
            modelKeyword, keyword, name, open, documentation);
    }
  }

  // ---------------------------------------------------------------------
  // Blocks
  // ---------------------------------------------------------------------

  ModelDeclaration _parseModelBody(
    ModelKeyword modelKeyword,
    Token keyword,
    Identifier name,
    Token open,
    String? documentation,
  ) {
    final fields = <FieldDeclaration>[];
    final attributes = <Attribute>[];

    while (true) {
      _skipBlockTrivia();
      final token = _peek;
      if (token.type == TokenType.rightBrace ||
          token.type == TokenType.eof ||
          _looksLikeBlockStart()) {
        break;
      }
      if (token.type == TokenType.atAt) {
        _pendingDocs.clear();
        attributes.add(_parseAttribute());
        _expectEndOfLine('block attribute');
        continue;
      }
      if (token.type == TokenType.identifier) {
        final field = _parseField();
        if (field != null) fields.add(field);
        continue;
      }
      _pendingDocs.clear();
      _unexpectedInBlock(token, 'a field or a block attribute (@@...)');
    }

    final end = _closeBlock(open, '${keyword.lexeme} "${name.name}"');
    return ModelDeclaration(
      keyword: modelKeyword,
      name: name,
      fields: fields,
      attributes: attributes,
      documentation: documentation,
      span: keyword.span.to(end),
    );
  }

  FieldDeclaration? _parseField() {
    final leadingDocs = _takeDocs();
    final name = _identifier();

    if (_check(TokenType.colon)) {
      _error(
        DiagnosticCode.legacySyntax,
        'Field declarations do not use a colon. Write '
        '"${name.name} <Type>" instead of "${name.name}: <Type>".',
        _peek.span,
      );
      _advance();
    }

    final type = _parseFieldType(name);
    if (type == null) {
      _skipToEndOfLine();
      return null;
    }

    final attributes = <Attribute>[];
    while (_check(TokenType.at)) {
      attributes.add(_parseAttribute());
    }

    if (_check(TokenType.atAt)) {
      _error(
        DiagnosticCode.unexpectedToken,
        'Block attributes (@@...) go on their own line, not on a field. '
        'Did you mean "@${_peekAhead(1).lexeme}"?',
        _peek.span,
      );
      _skipToEndOfLine();
    }

    final trailingDocs = _trailingDoc();
    final end = _previous.span;
    _expectEndOfLine('field "${name.name}"');

    return FieldDeclaration(
      name: name,
      type: type,
      attributes: attributes,
      documentation: leadingDocs ?? trailingDocs,
      span: name.span.to(end),
    );
  }

  FieldType? _parseFieldType(Identifier fieldName) {
    if (!_check(TokenType.identifier)) {
      _error(
        DiagnosticCode.expectedType,
        'Field "${fieldName.name}" has no type. A field is written as '
        '"<name> <Type>", for example "${fieldName.name} String".',
        fieldName.span,
      );
      return null;
    }

    final typeName = _identifier();
    var end = typeName.span;
    String? unsupported;

    if (typeName.name == 'Unsupported' && _check(TokenType.leftParen)) {
      final open = _advance();
      if (_check(TokenType.string)) {
        unsupported = _advance().value;
      } else {
        _error(
          DiagnosticCode.expectedExpression,
          'Unsupported(...) takes the database type as a string, for '
          'example Unsupported("circle").',
          _peek.span,
        );
        unsupported = '';
      }
      if (_check(TokenType.rightParen)) {
        end = _advance().span;
      } else {
        _error(
          DiagnosticCode.unclosedDelimiter,
          'Expected ")" to close Unsupported(.',
          open.span,
        );
      }
    }

    var arity = FieldArity.required;
    if (_check(TokenType.leftBracket)) {
      final open = _advance();
      if (_check(TokenType.rightBracket)) {
        end = _advance().span;
        arity = FieldArity.list;
      } else {
        _error(
          DiagnosticCode.unclosedDelimiter,
          'Expected "]" after "[" in the type of "${fieldName.name}". '
          'A list type is written as "${typeName.name}[]".',
          open.span,
        );
        arity = FieldArity.list;
      }
      if (_check(TokenType.question)) {
        _error(
          DiagnosticCode.optionalList,
          'Optional lists are not supported. Use either '
          '"${typeName.name}[]" or "${typeName.name}?".',
          typeName.span.to(_peek.span),
        );
        end = _advance().span;
      }
    } else if (_check(TokenType.question)) {
      end = _advance().span;
      arity = FieldArity.optional;
    } else if (_check(TokenType.bang)) {
      _error(
        DiagnosticCode.legacySyntax,
        'Fields are required by default; "!" is not needed.',
        _peek.span,
      );
      end = _advance().span;
    }

    return FieldType(
      name: typeName,
      arity: arity,
      unsupported: unsupported,
      span: typeName.span.to(end),
    );
  }

  EnumDeclaration _parseEnumBody(
    Token keyword,
    Identifier name,
    Token open,
    String? documentation,
  ) {
    final values = <EnumValueDeclaration>[];
    final attributes = <Attribute>[];

    while (true) {
      _skipBlockTrivia();
      final token = _peek;
      if (token.type == TokenType.rightBrace ||
          token.type == TokenType.eof ||
          _looksLikeBlockStart()) {
        break;
      }
      if (token.type == TokenType.atAt) {
        _pendingDocs.clear();
        attributes.add(_parseAttribute());
        _expectEndOfLine('block attribute');
        continue;
      }
      if (token.type == TokenType.identifier) {
        final leadingDocs = _takeDocs();
        final valueName = _identifier();
        final valueAttributes = <Attribute>[];
        while (_check(TokenType.at)) {
          valueAttributes.add(_parseAttribute());
        }
        final trailingDocs = _trailingDoc();
        final end = _previous.span;
        _expectEndOfLine('enum value "${valueName.name}"');
        values.add(EnumValueDeclaration(
          name: valueName,
          attributes: valueAttributes,
          documentation: leadingDocs ?? trailingDocs,
          span: valueName.span.to(end),
        ));
        continue;
      }
      _pendingDocs.clear();
      _unexpectedInBlock(token, 'an enum value or a block attribute (@@...)');
    }

    final end = _closeBlock(open, 'enum "${name.name}"');
    return EnumDeclaration(
      name: name,
      values: values,
      attributes: attributes,
      documentation: documentation,
      span: keyword.span.to(end),
    );
  }

  ConfigBlock _parseConfigBody(
    ConfigKeyword configKeyword,
    Token keyword,
    Identifier name,
    Token open,
    String? documentation,
  ) {
    final properties = <ConfigProperty>[];

    while (true) {
      _skipBlockTrivia();
      final token = _peek;
      if (token.type == TokenType.rightBrace ||
          token.type == TokenType.eof ||
          _looksLikeBlockStart()) {
        break;
      }
      _pendingDocs.clear();
      if (token.type != TokenType.identifier) {
        _unexpectedInBlock(token, 'a "key = value" line');
        continue;
      }
      final key = _identifier();
      if (!_check(TokenType.equals)) {
        _error(
          DiagnosticCode.unexpectedToken,
          'Expected "=" after "${key.name}" but found ${_peek.description}. '
          'Lines in a ${keyword.lexeme} block are written "key = value".',
          _peek.span,
        );
        _skipToEndOfLine();
        continue;
      }
      _advance();
      final value = _parseExpression();
      properties.add(ConfigProperty(
        name: key,
        value: value,
        span: key.span.to(value.span),
      ));
      _expectEndOfLine('"${key.name}"');
    }

    final end = _closeBlock(open, '${keyword.lexeme} "${name.name}"');
    return ConfigBlock(
      keyword: configKeyword,
      name: name,
      properties: properties,
      documentation: documentation,
      span: keyword.span.to(end),
    );
  }

  /// Whether the next tokens are `<keyword> <name> {`, the start of a new
  /// top-level block. No field can look like that, so seeing it inside a
  /// block means the closing brace of the current block is missing.
  bool _looksLikeBlockStart() =>
      _peek.type == TokenType.identifier &&
      _blockKeywords.contains(_peek.lexeme) &&
      _peekAhead(1).type == TokenType.identifier &&
      _peekAhead(2).type == TokenType.leftBrace;

  SourceSpan _closeBlock(Token open, String what) {
    if (_check(TokenType.rightBrace)) return _advance().span;
    _error(
      DiagnosticCode.unclosedBlock,
      'The body of $what is never closed. Add "}".',
      open.span,
    );
    return _previous.span;
  }

  void _unexpectedInBlock(Token token, String expected) {
    if (token.type != TokenType.unknown) {
      _error(
        DiagnosticCode.unexpectedToken,
        'Expected $expected but found ${token.description}.',
        token.span,
      );
    }
    // Always make progress, then drop the rest of the line.
    _advance();
    _skipToEndOfLine();
  }

  // ---------------------------------------------------------------------
  // Attributes, arguments, expressions
  // ---------------------------------------------------------------------

  Attribute _parseAttribute() {
    final marker = _advance(); // @ or @@
    final isBlock = marker.type == TokenType.atAt;

    final path = <Identifier>[];
    if (_check(TokenType.identifier)) {
      path.addAll(_parsePath());
    } else {
      _error(
        DiagnosticCode.expectedIdentifier,
        'Expected an attribute name after "${marker.lexeme}" but found '
        '${_peek.description}.',
        _peek.span,
      );
    }

    var end = path.isEmpty ? marker.span : path.last.span;
    var arguments = const <Argument>[];
    var hasArgumentList = false;
    if (_check(TokenType.leftParen)) {
      hasArgumentList = true;
      final parsed = _parseArguments();
      arguments = parsed.arguments;
      end = parsed.end;
    }

    return Attribute(
      path: path,
      arguments: arguments,
      isBlockAttribute: isBlock,
      hasArgumentList: hasArgumentList,
      span: marker.span.to(end),
    );
  }

  List<Identifier> _parsePath() {
    final path = <Identifier>[_identifier()];
    while (_check(TokenType.dot)) {
      final dot = _advance();
      if (!_check(TokenType.identifier)) {
        _error(
          DiagnosticCode.expectedIdentifier,
          'Expected a name after "." but found ${_peek.description}.',
          dot.span,
        );
        break;
      }
      path.add(_identifier());
    }
    return path;
  }

  ({List<Argument> arguments, SourceSpan end}) _parseArguments() {
    final open = _advance(); // (
    final arguments = <Argument>[];

    while (true) {
      _skipInlineTrivia();
      if (_check(TokenType.rightParen)) {
        return (arguments: arguments, end: _advance().span);
      }
      if (_isAtEnd || _check(TokenType.rightBrace)) {
        _error(
          DiagnosticCode.unclosedDelimiter,
          'This "(" is never closed. Add ")".',
          open.span,
        );
        return (arguments: arguments, end: _previous.span);
      }

      final argument = _parseArgument();
      arguments.add(argument);
      final wasInvalid = argument.value is InvalidExpression;
      if (wasInvalid) {
        _recoverInDelimiter(TokenType.rightParen, stopAtComma: true);
      }

      final resume = _index;
      _skipInlineTrivia();
      if (_check(TokenType.comma)) {
        _advance();
        continue;
      }
      if (_check(TokenType.rightParen)) {
        return (arguments: arguments, end: _advance().span);
      }
      if (!wasInvalid) _reportMissingClose(open, resume, ')');
      return (arguments: arguments, end: _previous.span);
    }
  }

  /// Called when neither a separator nor the closing delimiter follows an
  /// element. If the line ended first, the delimiter opened by [open] was
  /// never closed: report that and go back to the end of the line, so the
  /// declarations below are still parsed. Otherwise report the unexpected
  /// token and skip to the closing delimiter on this line.
  void _reportMissingClose(Token open, int resume, String close) {
    final crossedLine = _index != resume;
    if (_unclosedAt == resume) {
      _index = resume;
      return;
    }
    if (crossedLine || _isAtEnd || _check(TokenType.rightBrace)) {
      _error(
        DiagnosticCode.unclosedDelimiter,
        'This "${open.lexeme}" is never closed. Add "$close".',
        open.span,
      );
      _index = resume;
      _unclosedAt = resume;
      return;
    }
    _error(
      DiagnosticCode.unexpectedToken,
      'Expected "," or "$close" but found ${_peek.description}.',
      _peek.span,
    );
    final closeType =
        close == ')' ? TokenType.rightParen : TokenType.rightBracket;
    _recoverInDelimiter(closeType);
    if (_check(closeType)) _advance();
  }

  Argument _parseArgument() {
    if (_check(TokenType.identifier) && _peekAhead(1).type == TokenType.colon) {
      final name = _identifier();
      _advance(); // :
      _skipInlineTrivia();
      final value = _parseExpression();
      return Argument(name: name, value: value, span: name.span.to(value.span));
    }
    final value = _parseExpression();
    return Argument(value: value, span: value.span);
  }

  Expression _parseExpression() {
    final token = _peek;
    switch (token.type) {
      case TokenType.string:
        _advance();
        return StringLiteral(token.value ?? '', token.span);
      case TokenType.number:
        _advance();
        return NumericLiteral(token.lexeme, token.span);
      case TokenType.leftBracket:
        return _parseArray();
      case TokenType.identifier:
        final path = _parsePath();
        final span = path.first.span.to(path.last.span);
        if (_check(TokenType.leftParen)) {
          final parsed = _parseArguments();
          return FunctionCall(
            path: path,
            arguments: parsed.arguments,
            span: span.to(parsed.end),
          );
        }
        if (path.length == 1) {
          if (path.first.name == 'true') return BooleanLiteral(true, span);
          if (path.first.name == 'false') return BooleanLiteral(false, span);
        }
        return Reference(path: path, span: span);
      default:
        _error(
          DiagnosticCode.expectedExpression,
          'Expected a value (a string, a number, a name, a function call or '
          'a list) but found ${token.description}.',
          token.span,
        );
        return InvalidExpression(
            _file.span(token.span.start, token.span.start));
    }
  }

  ArrayExpression _parseArray() {
    final open = _advance(); // [
    final elements = <Expression>[];

    while (true) {
      _skipInlineTrivia();
      if (_check(TokenType.rightBracket)) {
        return ArrayExpression(
            elements: elements, span: open.span.to(_advance().span));
      }
      if (_isAtEnd || _check(TokenType.rightBrace)) {
        _error(
          DiagnosticCode.unclosedDelimiter,
          'This "[" is never closed. Add "]".',
          open.span,
        );
        return ArrayExpression(
            elements: elements, span: open.span.to(_previous.span));
      }

      final element = _parseExpression();
      final wasInvalid = element is InvalidExpression;
      if (wasInvalid) {
        _recoverInDelimiter(TokenType.rightBracket, stopAtComma: true);
      } else {
        elements.add(element);
      }

      final resume = _index;
      _skipInlineTrivia();
      if (_check(TokenType.comma)) {
        _advance();
        continue;
      }
      if (_check(TokenType.rightBracket)) {
        return ArrayExpression(
            elements: elements, span: open.span.to(_advance().span));
      }
      if (!wasInvalid) _reportMissingClose(open, resume, ']');
      return ArrayExpression(
          elements: elements, span: open.span.to(_previous.span));
    }
  }

  /// After an error inside `(...)` or `[...]`: skip to the matching [close]
  /// on the same line, or stop at the end of the line so the damage stays
  /// within one declaration.
  void _recoverInDelimiter(TokenType close, {bool stopAtComma = false}) {
    var depth = 0;
    while (!_isAtEnd) {
      final type = _peek.type;
      if (type == TokenType.newline || type == TokenType.rightBrace) return;
      if (depth == 0 && type == close) return;
      if (depth == 0 && stopAtComma && type == TokenType.comma) return;
      if (type == TokenType.leftParen || type == TokenType.leftBracket) depth++;
      if (type == TokenType.rightParen || type == TokenType.rightBracket) {
        if (depth == 0) return;
        depth--;
      }
      _advance();
    }
  }

  // ---------------------------------------------------------------------
  // Trivia, documentation and recovery
  // ---------------------------------------------------------------------

  /// Skip line terminators and comments between declarations or fields,
  /// collecting `///` lines as documentation for whatever comes next. A blank
  /// line detaches the documentation collected so far.
  void _skipBlockTrivia() {
    var lineHasContent = false;
    while (true) {
      final token = _peek;
      switch (token.type) {
        case TokenType.newline:
          if (!lineHasContent) _pendingDocs.clear();
          lineHasContent = false;
          _advance();
        case TokenType.docComment:
          _pendingDocs.add(_docText(token));
          lineHasContent = true;
          _advance();
        case TokenType.comment || TokenType.blockComment:
          lineHasContent = true;
          _advance();
        default:
          return;
      }
    }
  }

  /// Skip line terminators and comments inside `(...)` and `[...]`.
  void _skipInlineTrivia() {
    while (true) {
      switch (_peek.type) {
        case TokenType.newline ||
              TokenType.comment ||
              TokenType.docComment ||
              TokenType.blockComment:
          _advance();
        default:
          return;
      }
    }
  }

  String? _takeDocs() {
    if (_pendingDocs.isEmpty) return null;
    final text = _pendingDocs.join('\n');
    _pendingDocs.clear();
    return text;
  }

  /// A `///` comment at the end of the current line, if there is one.
  String? _trailingDoc() {
    while (_check(TokenType.blockComment)) {
      _advance();
    }
    if (_check(TokenType.docComment)) return _docText(_advance());
    return null;
  }

  static String _docText(Token token) => (token.value ?? '').trim();

  /// Require the current line to end here (comments aside).
  void _expectEndOfLine(String what) {
    while (_check(TokenType.comment) ||
        _check(TokenType.docComment) ||
        _check(TokenType.blockComment)) {
      _advance();
    }
    final token = _peek;
    if (token.type == TokenType.newline) {
      // Leave the terminator for [_skipBlockTrivia]: it marks this line as
      // non-empty, so documentation directly below is still attached.
      return;
    }
    if (token.type == TokenType.rightBrace || token.type == TokenType.eof) {
      return;
    }
    if (token.type != TokenType.unknown) {
      _error(
        DiagnosticCode.unexpectedToken,
        'Unexpected ${token.description} after $what. Each declaration '
        'goes on its own line.',
        token.span,
      );
    }
    _skipToEndOfLine();
  }

  void _skipToEndOfLine() {
    while (!_isAtEnd &&
        !_check(TokenType.newline) &&
        !_check(TokenType.rightBrace)) {
      _advance();
    }
  }

  // ---------------------------------------------------------------------
  // Token helpers
  // ---------------------------------------------------------------------

  Token get _peek => _tokens[_index];

  Token get _previous => _tokens[_index > 0 ? _index - 1 : 0];

  Token _peekAhead(int count) {
    final index = _index + count;
    return index < _tokens.length ? _tokens[index] : _tokens.last;
  }

  bool get _isAtEnd => _peek.type == TokenType.eof;

  bool _check(TokenType type) => _peek.type == type;

  Token _advance() {
    final token = _tokens[_index];
    if (token.type != TokenType.eof) _index++;
    return token;
  }

  Identifier _identifier() {
    final token = _advance();
    return Identifier(token.lexeme, token.span);
  }

  void _error(DiagnosticCode code, String message, SourceSpan span) =>
      _diagnostics.error(code, message, span);
}
