/// Dart names for schema names.
///
/// The rules for reserved words are the ones the 1.x generator applied
/// (`lib/src/generator/prisma_parser.dart`), so call sites written against
/// 1.x keep their identifiers.
library;

/// Words that cannot be used as a Dart identifier in generated code: the
/// set 1.x checked, compared case-insensitively as 1.x did. (1.x listed
/// `Function` with a capital, which a lower-cased name never matched, so
/// `function` was not renamed; that is kept.)
const Set<String> dartReservedWords = {
  'abstract', 'as', 'assert', 'async', 'await', 'break', 'case', 'catch',
  'class', 'const', 'continue', 'covariant', 'default', 'deferred', 'do',
  'dynamic', 'else', 'enum', 'export', 'extends', 'extension', 'external',
  'factory', 'false', 'final', 'finally', 'for', 'get', 'hide',
  'if', 'implements', 'import', 'in', 'interface', 'is', 'late', 'library',
  'mixin', 'new', 'null', 'on', 'operator', 'part', 'rethrow', 'return',
  'set', 'show', 'static', 'super', 'switch', 'sync', 'this', 'throw',
  'true', 'try', 'typedef', 'var', 'void', 'while', 'with', 'yield', //
};

/// 1.x's replacements for field names that are reserved words.
const Map<String, String> reservedFieldNames = {
  'class': 'classRef',
  'enum': 'enumValue',
  'type': 'typeValue',
  'default': 'defaultValue',
  'static': 'staticValue',
  'final': 'finalValue',
  'const': 'constValue',
  'void': 'voidValue',
  'return': 'returnValue',
  'continue': 'continueFlag',
  'break': 'breakFlag',
  'switch': 'switchValue',
  'case': 'caseValue',
  'new': 'newValue',
  'null': 'nullValue',
  'true': 'trueValue',
  'false': 'falseValue',
  'is': 'isValue',
  'in': 'inValue',
  'as': 'asValue',
  'if': 'ifValue',
  'else': 'elseValue',
  'for': 'forValue',
  'do': 'doValue',
  'while': 'whileValue',
  'try': 'tryValue',
  'catch': 'catchValue',
  'throw': 'throwValue',
  'this': 'thisRef',
  'super': 'superRef',
  'with': 'withValue',
  'get': 'getValue',
  'set': 'setValue',
  'var': 'varValue',
  'late': 'lateValue',
  'import': 'importValue',
  'export': 'exportValue',
  'part': 'partValue',
  'library': 'libraryValue',
  'abstract': 'abstractValue',
  'extends': 'extendsValue',
  'implements': 'implementsValue',
  'mixin': 'mixinValue',
  'interface': 'interfaceValue',
  'factory': 'factoryValue',
  'operator': 'operatorValue',
  'typedef': 'typedefValue',
  'dynamic': 'dynamicValue',
  'covariant': 'covariantValue',
  'function': 'functionValue',
  'async': 'asyncValue',
  'await': 'awaitValue',
  'sync': 'syncValue',
  'yield': 'yieldValue',
  'assert': 'assertValue',
  'rethrow': 'rethrowValue',
  'required': 'requiredValue',
  'on': 'onValue',
  'show': 'showValue',
  'hide': 'hideValue',
  'deferred': 'deferredValue',
  'external': 'externalValue',
  'extension': 'extensionValue',
};

/// Core library types the generated code itself uses; a model with one of
/// these names would hide the type in its own file. (Not a 1.x rule: 1.x
/// generated code that did not compile for such a model.)
const Set<String> _coreTypeNames = {
  'BigInt', 'DateTime', 'Decimal', 'Function', 'Future', 'List', 'Map', //
  'Object', 'String', 'Uint8List', 'bool', 'double', 'int', 'num',
};

/// Members every generated model class has; a field with one of these names
/// gets the suffix `Field`.
const Set<String> _modelMemberNames = {
  'copyWith', 'fromRow', 'hashCode', 'noSuchMethod', 'runtimeType', //
  'toJson', 'toString',
};

/// Names every Dart enum has, plus the members generated enums add.
const Set<String> _enumMemberNames = {
  'fieldName', 'fromSchemaName', 'hashCode', 'index', 'noSuchMethod', //
  'runtimeType', 'schemaName', 'toJson', 'toString', 'values',
};

bool _isReserved(String name) => dartReservedWords.contains(name.toLowerCase());

/// Dart class name for the model [name]: `Class` becomes `ClassModel`.
String modelClassName(String name) {
  if (_isReserved(name) || _coreTypeNames.contains(name)) {
    return '${name[0].toUpperCase()}${name.substring(1)}Model';
  }
  return name;
}

/// Dart member name for the field [name]: reserved words are replaced
/// (`class` becomes `classRef`), then a leading capital is lowered
/// (`Payment` becomes `payment`).
String fieldMemberName(String name) {
  var result = name;
  if (_isReserved(name)) {
    result = reservedFieldNames[name.toLowerCase()] ?? '${name}Value';
  }
  result = lowerFirst(result);
  if (_modelMemberNames.contains(result)) result = '${result}Field';
  return result;
}

/// Dart name of the enum value [name]: `IN_PROGRESS` becomes `inProgress`;
/// a reserved word gets the suffix `Value` (`DEFAULT` becomes
/// `defaultValue`).
String enumValueName(String name) {
  final parts = name.toLowerCase().split('_');
  var result = parts.first +
      parts
          .skip(1)
          .map((p) => p.isEmpty ? p : p[0].toUpperCase() + p.substring(1))
          .join();
  if (result.isEmpty) result = 'value';
  if (dartReservedWords.contains(result) || _enumMemberNames.contains(result)) {
    result = '${result}Value';
  }
  return result;
}

/// Case name in a `<Model>ScalarField` enum for the member [memberName].
String scalarFieldCaseName(String memberName) =>
    _enumMemberNames.contains(memberName) ? '${memberName}Field' : memberName;

/// [name] with its first letter in lower case.
String lowerFirst(String name) =>
    name.isEmpty ? name : name[0].toLowerCase() + name.substring(1);

/// [name] with its first letter in upper case.
String upperFirst(String name) =>
    name.isEmpty ? name : name[0].toUpperCase() + name.substring(1);

final _upper = RegExp('[A-Z]');

/// File name stem for the model [name]: `ConsultantProfile` becomes
/// `consultant_profile` (the rule 1.x used).
String snakeCase(String name) => name
    .replaceAllMapped(_upper, (m) => '_${m.group(0)!.toLowerCase()}')
    .replaceFirst(RegExp('^_'), '');

/// [text] as a single-quoted Dart string literal.
String dartString(String text) {
  final escaped = text
      .replaceAll(r'\', r'\\')
      .replaceAll("'", r"\'")
      .replaceAll(r'$', r'\$')
      .replaceAll('\n', r'\n')
      .replaceAll('\r', r'\r');
  return "'$escaped'";
}
