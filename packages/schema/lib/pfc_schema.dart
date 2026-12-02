/// Parser, resolver and validator for the Prisma schema language.
///
/// ```dart
/// final result = loadSchema([SchemaSource('schema.prisma', text)]);
/// if (result.hasErrors) {
///   result.diagnostics.forEach(print); // path:line:column: error: ...
/// } else {
///   for (final model in result.schema.models) {
///     print('${model.name} -> ${model.tableName}');
///   }
/// }
/// ```
///
/// This library is pure Dart and does no I/O. To read `.prisma` files from
/// disk, including a directory of them, use `package:pfc_schema/io.dart`.
library;

export 'src/ast/ast.dart';
export 'src/diagnostics/diagnostic.dart';
export 'src/dump/normalized_dump.dart';
export 'src/lexer/lexer.dart';
export 'src/lexer/token.dart';
export 'src/loader.dart';
export 'src/parser/parser.dart';
export 'src/resolver/resolver.dart' show ResolveResult, SchemaResolver;
export 'src/schema/defaults.dart';
export 'src/schema/field.dart';
export 'src/schema/model.dart';
export 'src/schema/native_type.dart';
export 'src/schema/relation.dart';
export 'src/schema/schema.dart';
export 'src/source/source.dart';
