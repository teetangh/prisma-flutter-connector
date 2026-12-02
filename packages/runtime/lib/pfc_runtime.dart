/// Query runtime: queries as values, planned into a SQL tree, rendered by a
/// dialect and run through a driver adapter, with every value encoded and
/// decoded from the schema's column types.
///
/// This library has no database driver in it. The PostgreSQL adapter is in
/// `package:pfc_runtime/postgres.dart`.
library;

export 'src/adapter/adapter.dart';
export 'src/codec/codec.dart';
export 'src/engine/engine.dart';
export 'src/errors/exceptions.dart';
export 'src/ids/cuid.dart';
export 'src/ids/uuid.dart';
export 'src/metadata/metadata.dart';
export 'src/query/planner.dart' show Plan, QueryPlanner, RelationLoadPlan;
export 'src/query/query.dart';
export 'src/sql/ast.dart';
export 'src/sql/dialect.dart';
export 'src/sql/postgres_dialect.dart';
