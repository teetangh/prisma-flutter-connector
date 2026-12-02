import 'package:pfc_generator/src/naming.dart';
import 'package:test/test.dart';

void main() {
  test('model names: reserved words and core types get the suffix Model', () {
    expect(modelClassName('User'), 'User');
    expect(modelClassName('Class'), 'ClassModel');
    expect(modelClassName('New'), 'NewModel');
    expect(modelClassName('Enum'), 'EnumModel');
    expect(modelClassName('Future'), 'FutureModel');
    expect(modelClassName('Function'), 'FunctionModel');
    // Not reserved: these are ordinary identifiers.
    expect(modelClassName('Type'), 'Type');
    expect(modelClassName('Record'), 'Record');
  });

  test('field names follow the 1.x table', () {
    expect(fieldMemberName('name'), 'name');
    expect(fieldMemberName('class'), 'classRef');
    expect(fieldMemberName('Class'), 'classRef');
    expect(fieldMemberName('in'), 'inValue');
    expect(fieldMemberName('is'), 'isValue');
    expect(fieldMemberName('default'), 'defaultValue');
    expect(fieldMemberName('this'), 'thisRef');
    expect(fieldMemberName('continue'), 'continueFlag');
    // Reserved but not in the table: the generic suffix.
    expect(fieldMemberName('finally'), 'finallyValue');
    // 1.x did not treat these as reserved.
    expect(fieldMemberName('type'), 'type');
    expect(fieldMemberName('function'), 'function');
    expect(fieldMemberName('required'), 'required');
  });

  test('a leading capital is lowered', () {
    expect(fieldMemberName('Payment'), 'payment');
    expect(fieldMemberName('URL'), 'uRL');
  });

  test('a field named like a member of every model class is renamed', () {
    expect(fieldMemberName('hashCode'), 'hashCodeField');
    expect(fieldMemberName('toJson'), 'toJsonField');
    expect(fieldMemberName('copyWith'), 'copyWithField');
  });

  test('every reserved word in the table is in the reserved set', () {
    // Entries outside the set are never applied, exactly as in 1.x.
    final unused = reservedFieldNames.keys
        .where((k) => !dartReservedWords.contains(k))
        .toSet();
    expect(unused, {'type', 'function', 'required'});
  });

  test('enum values become lowerCamelCase', () {
    expect(enumValueName('PENDING'), 'pending');
    expect(enumValueName('IN_PROGRESS'), 'inProgress');
    expect(enumValueName('A_1'), 'a1');
    expect(enumValueName('inReview'), 'inreview');
    expect(enumValueName('DEFAULT'), 'defaultValue');
    expect(enumValueName('NEW'), 'newValue');
    expect(enumValueName('INDEX'), 'indexValue');
    expect(enumValueName('VALUES'), 'valuesValue');
    expect(enumValueName('_'), 'value');
  });

  test('scalar field enum cases avoid enum members', () {
    expect(scalarFieldCaseName('name'), 'name');
    expect(scalarFieldCaseName('index'), 'indexField');
    expect(scalarFieldCaseName('values'), 'valuesField');
    expect(scalarFieldCaseName('fieldName'), 'fieldNameField');
  });

  test('file names', () {
    expect(snakeCase('User'), 'user');
    expect(snakeCase('ConsultantProfile'), 'consultant_profile');
    expect(snakeCase('ClassModel'), 'class_model');
    expect(snakeCase('OAuthToken'), 'o_auth_token');
  });

  test('string literals', () {
    expect(dartString('plain'), "'plain'");
    expect(dartString("it's"), r"'it\'s'");
    expect(dartString(r'a$b\c'), r"'a\$b\\c'");
    expect(dartString('two\nlines'), r"'two\nlines'");
  });
}
