/// Native database types (`@db.VarChar(255)`).
library;

import 'package:pfc_schema/src/source/source.dart';

/// The database-specific type written as `@<datasource>.<Name>(args)`.
final class NativeType {
  NativeType({
    required this.name,
    required List<String> arguments,
    required this.span,
  }) : arguments = List.unmodifiable(arguments);

  /// The type name: `VarChar`, `Timestamptz`, `Decimal`.
  final String name;

  /// Arguments as written: `["255"]`, `["18", "6"]`. Empty when none.
  final List<String> arguments;

  /// Where the attribute is written.
  final SourceSpan span;

  /// The argument at [index] as an integer, or null.
  int? intArgument(int index) =>
      index < arguments.length ? int.tryParse(arguments[index]) : null;

  @override
  bool operator ==(Object other) =>
      other is NativeType &&
      other.name == name &&
      other.arguments.length == arguments.length &&
      Iterable<int>.generate(arguments.length)
          .every((i) => other.arguments[i] == arguments[i]);

  @override
  int get hashCode => Object.hash(name, Object.hashAll(arguments));

  @override
  String toString() =>
      arguments.isEmpty ? name : '$name(${arguments.join(', ')})';
}
