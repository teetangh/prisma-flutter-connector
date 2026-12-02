/// Abstract syntax tree of a Prisma schema.
///
/// The tree mirrors the source closely: nothing is interpreted here. Every
/// node carries the [SourceSpan] it was parsed from.
library;

import 'package:pfc_schema/src/source/source.dart';

/// Base class of all syntax nodes.
sealed class AstNode {
  const AstNode(this.span);

  /// Where this node is in the source.
  final SourceSpan span;
}

/// A name with its position.
final class Identifier extends AstNode {
  const Identifier(this.name, super.span);

  final String name;

  @override
  String toString() => name;
}

/// The parsed contents of one file.
final class SchemaAst extends AstNode {
  SchemaAst({
    required this.file,
    required List<Declaration> declarations,
  })  : declarations = List.unmodifiable(declarations),
        super(SourceSpan(file, 0, file.text.length));

  final SourceFile file;

  /// Top-level blocks in source order.
  final List<Declaration> declarations;

  Iterable<ModelDeclaration> get models =>
      declarations.whereType<ModelDeclaration>();

  Iterable<EnumDeclaration> get enums =>
      declarations.whereType<EnumDeclaration>();

  Iterable<ConfigBlock> get configBlocks =>
      declarations.whereType<ConfigBlock>();
}

/// A top-level block.
sealed class Declaration extends AstNode {
  const Declaration({
    required this.name,
    required this.documentation,
    required SourceSpan span,
  }) : super(span);

  final Identifier name;

  /// Text of the `///` comments attached to the block, or null.
  final String? documentation;
}

/// Which keyword introduced a [ModelDeclaration].
enum ModelKeyword {
  /// `model`: a table.
  model,

  /// `view`: a database view.
  view,

  /// `type`: a composite type (embedded document).
  type,
}

/// A `model`, `view` or composite `type` block.
final class ModelDeclaration extends Declaration {
  ModelDeclaration({
    required this.keyword,
    required super.name,
    required List<FieldDeclaration> fields,
    required List<Attribute> attributes,
    required super.documentation,
    required super.span,
  })  : fields = List.unmodifiable(fields),
        attributes = List.unmodifiable(attributes);

  final ModelKeyword keyword;
  final List<FieldDeclaration> fields;

  /// Block attributes (`@@id`, `@@map`, ...) in source order.
  final List<Attribute> attributes;
}

/// How many values a field holds.
enum FieldArity {
  /// `String`
  required,

  /// `String?`
  optional,

  /// `String[]`
  list,
}

/// The type of a field as written: a name, or `Unsupported("...")`, plus
/// its arity.
final class FieldType extends AstNode {
  const FieldType({
    required this.name,
    required this.arity,
    this.unsupported,
    required SourceSpan span,
  }) : super(span);

  /// Type name: a scalar, an enum, a model, a composite type, or the literal
  /// `Unsupported`.
  final Identifier name;

  final FieldArity arity;

  /// The database type inside `Unsupported("...")`, when this is one.
  final String? unsupported;

  bool get isUnsupported => unsupported != null;
}

/// One field of a model, view or composite type.
final class FieldDeclaration extends AstNode {
  FieldDeclaration({
    required this.name,
    required this.type,
    required List<Attribute> attributes,
    required this.documentation,
    required SourceSpan span,
  })  : attributes = List.unmodifiable(attributes),
        super(span);

  final Identifier name;
  final FieldType type;

  /// Field attributes (`@id`, `@db.VarChar(255)`, ...) in source order.
  final List<Attribute> attributes;

  final String? documentation;
}

/// An `enum` block.
final class EnumDeclaration extends Declaration {
  EnumDeclaration({
    required super.name,
    required List<EnumValueDeclaration> values,
    required List<Attribute> attributes,
    required super.documentation,
    required super.span,
  })  : values = List.unmodifiable(values),
        attributes = List.unmodifiable(attributes);

  final List<EnumValueDeclaration> values;

  /// Block attributes (`@@map`, `@@schema`).
  final List<Attribute> attributes;
}

/// One value of an enum.
final class EnumValueDeclaration extends AstNode {
  EnumValueDeclaration({
    required this.name,
    required List<Attribute> attributes,
    required this.documentation,
    required SourceSpan span,
  })  : attributes = List.unmodifiable(attributes),
        super(span);

  final Identifier name;

  /// Value attributes (`@map`).
  final List<Attribute> attributes;

  final String? documentation;
}

/// Which keyword introduced a [ConfigBlock].
enum ConfigKeyword { datasource, generator }

/// A `datasource` or `generator` block.
final class ConfigBlock extends Declaration {
  ConfigBlock({
    required this.keyword,
    required super.name,
    required List<ConfigProperty> properties,
    required super.documentation,
    required super.span,
  }) : properties = List.unmodifiable(properties);

  final ConfigKeyword keyword;

  /// `key = value` lines in source order.
  final List<ConfigProperty> properties;
}

/// One `key = value` line of a [ConfigBlock].
final class ConfigProperty extends AstNode {
  const ConfigProperty({
    required this.name,
    required this.value,
    required SourceSpan span,
  }) : super(span);

  final Identifier name;
  final Expression value;
}

/// `@name(args)` on a field or enum value, or `@@name(args)` on a block.
final class Attribute extends AstNode {
  Attribute({
    required List<Identifier> path,
    required List<Argument> arguments,
    required this.isBlockAttribute,
    required this.hasArgumentList,
    required SourceSpan span,
  })  : path = List.unmodifiable(path),
        arguments = List.unmodifiable(arguments),
        super(span);

  /// The dotted name split at the dots: `db.VarChar` is `[db, VarChar]`.
  final List<Identifier> path;

  final List<Argument> arguments;

  /// True for `@@name`, false for `@name`.
  final bool isBlockAttribute;

  /// Whether parentheses were written, even if empty (`@id` vs `@id()`).
  final bool hasArgumentList;

  /// The dotted name without `@`: `id`, `db.VarChar`.
  String get name => path.map((p) => p.name).join('.');

  /// The first positional (unnamed) argument, or null.
  Argument? get firstPositional {
    for (final argument in arguments) {
      if (argument.name == null) return argument;
    }
    return null;
  }

  /// The argument called [name], or null.
  Argument? named(String name) {
    for (final argument in arguments) {
      if (argument.name?.name == name) return argument;
    }
    return null;
  }
}

/// One argument of an attribute or a function call: `value` or `name: value`.
final class Argument extends AstNode {
  const Argument({this.name, required this.value, required SourceSpan span})
      : super(span);

  final Identifier? name;
  final Expression value;
}

/// A value in an argument or a configuration line.
sealed class Expression extends AstNode {
  const Expression(super.span);
}

/// `"text"`, with escapes already decoded in [value].
final class StringLiteral extends Expression {
  const StringLiteral(this.value, super.span);

  final String value;
}

/// `1`, `-2`, `3.14`. [text] is the number exactly as written, so no
/// precision is lost for values that do not fit a Dart number.
final class NumericLiteral extends Expression {
  const NumericLiteral(this.text, super.span);

  final String text;

  bool get isInteger => !text.contains('.');
}

/// `true` or `false`.
final class BooleanLiteral extends Expression {
  // ignore: avoid_positional_boolean_parameters
  const BooleanLiteral(this.value, super.span);

  final bool value;
}

/// A bare name: a field (`authorId`), an enum value (`ADMIN`) or a constant
/// (`Cascade`, `Desc`). May be dotted.
final class Reference extends Expression {
  Reference({required List<Identifier> path, required SourceSpan span})
      : path = List.unmodifiable(path),
        super(span);

  final List<Identifier> path;

  String get name => path.map((p) => p.name).join('.');
}

/// `name(args)`: `now()`, `env("URL")`, `dbgenerated("...")`, and also a
/// field reference with options inside an index (`createdAt(sort: Desc)`).
final class FunctionCall extends Expression {
  FunctionCall({
    required List<Identifier> path,
    required List<Argument> arguments,
    required SourceSpan span,
  })  : path = List.unmodifiable(path),
        arguments = List.unmodifiable(arguments),
        super(span);

  final List<Identifier> path;
  final List<Argument> arguments;

  String get name => path.map((p) => p.name).join('.');

  /// The first positional (unnamed) argument, or null.
  Argument? get firstPositional {
    for (final argument in arguments) {
      if (argument.name == null) return argument;
    }
    return null;
  }

  /// The argument called [name], or null.
  Argument? named(String name) {
    for (final argument in arguments) {
      if (argument.name?.name == name) return argument;
    }
    return null;
  }
}

/// `[a, b, c]`
final class ArrayExpression extends Expression {
  ArrayExpression({
    required List<Expression> elements,
    required SourceSpan span,
  })  : elements = List.unmodifiable(elements),
        super(span);

  final List<Expression> elements;
}

/// Placeholder for an expression that could not be parsed. The problem has
/// already been reported as a diagnostic.
final class InvalidExpression extends Expression {
  const InvalidExpression(super.span);
}
