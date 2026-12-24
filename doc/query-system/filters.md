# Filter Types

Type-safe filter classes for query conditions.

## Location

`lib/src/generator/filter_types_generator.dart`

## Overview

Filter types provide compile-time type safety for query conditions. Each Prisma type has a corresponding filter class.

## String Filters

### StringFilter

For required String fields:

```dart
@freezed
class StringFilter with _$StringFilter {
  const factory StringFilter({
    String? equals,
    String? not,
    List<String>? in_,
    List<String>? notIn,
    String? contains,
    String? startsWith,
    String? endsWith,
    StringFilter? not_,
  }) = _StringFilter;
}
```

Usage:

```dart
UserWhereInput(
  email: StringFilter(
    contains: '@company.com',
    endsWith: '.com',
  ),
)
```

### StringNullableFilter

For optional String? fields - adds `isNull`:

```dart
StringNullableFilter(
  isNull: true,  // WHERE name IS NULL
)
```

## Numeric Filters

### IntFilter

```dart
@freezed
class IntFilter with _$IntFilter {
  const factory IntFilter({
    int? equals,
    int? not,
    List<int>? in_,
    List<int>? notIn,
    int? lt,
    int? lte,
    int? gt,
    int? gte,
  }) = _IntFilter;
}
```

Usage:

```dart
UserWhereInput(
  age: IntFilter(
    gte: 18,
    lt: 65,
  ),
)
// WHERE age >= 18 AND age < 65
```

### FloatFilter / DoubleFilter

Same operators as IntFilter but for floating-point numbers.

## Boolean Filter

```dart
@freezed
class BoolFilter with _$BoolFilter {
  const factory BoolFilter({
    bool? equals,
    bool? not,
  }) = _BoolFilter;
}
```

Usage:

```dart
UserWhereInput(
  isActive: BoolFilter(equals: true),
)
```

## DateTime Filters

### DateTimeFilter

```dart
@freezed
class DateTimeFilter with _$DateTimeFilter {
  const factory DateTimeFilter({
    DateTime? equals,
    DateTime? not,
    List<DateTime>? in_,
    List<DateTime>? notIn,
    DateTime? lt,
    DateTime? lte,
    DateTime? gt,
    DateTime? gte,
  }) = _DateTimeFilter;
}
```

Usage:

```dart
UserWhereInput(
  createdAt: DateTimeFilter(
    gte: DateTime.now().subtract(Duration(days: 7)),
  ),
)
// WHERE createdAt >= (7 days ago)
```

## List Filters

For array fields:

```dart
@freezed
class StringListFilter with _$StringListFilter {
  const factory StringListFilter({
    List<String>? equals,
    String? has,
    List<String>? hasEvery,
    List<String>? hasSome,
    bool? isEmpty,
  }) = _StringListFilter;
}
```

Usage:

```dart
PostWhereInput(
  tags: StringListFilter(
    hasSome: ['dart', 'flutter'],
  ),
)
// WHERE tags && ARRAY['dart', 'flutter']
```

## Relation Filters

A to-many relation takes `some`, `every` and `none`; a to-one relation takes
`is_` and `isNot`. Every operator that is set must hold:

```dart
NurseryWhereInput(
  plants: PlantListRelationFilter(
    some: PlantWhereInput(species: StringFilter(equals: 'orchid')),
    none: PlantWhereInput(species: StringFilter(equals: 'moss')),
  ),
)
// nurseries with an orchid AND without moss
```

## Filters Without a Value

A filter that compiles to no condition throws `EmptyFilterException`, in reads
and writes, instead of being dropped and matching every row:

```dart
// species == null -> EmptyFilterException, nothing is deleted
await prisma.plant.deleteMany(
  where: PlantWhereInput(species: StringFilter(equals: species)),
);
```

- To filter only when there is a value, leave the filter out:
  `species: species == null ? null : StringFilter(equals: species)`.
- To match rows whose column is NULL, use `StringFilter(isNull: true)`; for the
  rows that have a value, `StringFilter(isNull: false)`.
- To match every row on purpose, pass a `where` with no filters set.

## Sort Order

```dart
enum SortOrder {
  asc,
  desc,
}
```

Usage:

```dart
UserOrderByInput(
  createdAt: SortOrder.desc,
)
```

To sort by several fields, pass a list. The first item is applied first:

```dart
await prisma.plant.findMany(
  orderBy: const [
    PlantOrderByInput(name: SortOrder.asc),
    PlantOrderByInput(id: SortOrder.desc),
  ],
);
```

## Combining Filters

Multiple conditions are ANDed:

```dart
UserWhereInput(
  email: StringFilter(endsWith: '@company.com'),
  age: IntFilter(gte: 18),
  isActive: BoolFilter(equals: true),
)
// WHERE email LIKE '%@company.com' AND age >= 18 AND isActive = true
```

For OR conditions, use the `OR` field:

```dart
UserWhereInput(
  OR: [
    UserWhereInput(role: StringFilter(equals: 'admin')),
    UserWhereInput(role: StringFilter(equals: 'moderator')),
  ],
)
// WHERE (role = 'admin' OR role = 'moderator')
```
