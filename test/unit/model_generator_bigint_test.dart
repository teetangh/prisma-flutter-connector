import 'package:test/test.dart';
import 'package:prisma_flutter_connector/src/generator/cb_model_generator.dart';
import 'package:prisma_flutter_connector/src/generator/prisma_parser.dart';

/// Collapse all whitespace runs to single spaces so assertions are not
/// sensitive to dart_style line-wrapping decisions.
String flatten(String code) => code.replaceAll(RegExp(r'\s+'), ' ');

void main() {
  group('CbModelGenerator BigInt @default handling', () {
    late PrismaParser parser;

    const schema = '''
model SeedVault {
  id           String @id @default(cuid())
  storedGrams BigInt @default(0)
  limitGrams   BigInt?
  totalGrams   BigInt
}
''';

    setUp(() {
      parser = PrismaParser();
    });

    String generateSeedVault() {
      final parsed = parser.parse(schema);
      final generator = CbModelGenerator(parsed);
      return generator.generateModel(parsed.models.first);
    }

    group('main model class', () {
      test(
          'BigInt field with literal default is a required param (no '
          '@Default — BigInt has no const constructor)', () {
        final flat = flatten(generateSeedVault());

        expect(flat, contains('required BigInt storedGrams'));
        // No @Default annotation may appear anywhere in the file: cuid() is
        // a runtime default and @Default(0) on a BigInt would not compile.
        expect(flat, isNot(contains('@Default(')));
      });

      test('required BigInt without default stays required', () {
        final flat = flatten(generateSeedVault());

        expect(flat, contains('required BigInt totalGrams'));
      });

      test('optional BigInt is nullable', () {
        final flat = flatten(generateSeedVault());

        expect(flat, contains('BigInt? limitGrams'));
      });
    });

    group('fromJson', () {
      test("BigInt with default falls back to BigInt.parse('<default>')", () {
        final flat = flatten(generateSeedVault());

        expect(
            flat,
            contains("storedGrams: json['storedGrams'] != null "
                "? BigInt.parse(json['storedGrams'].toString()) "
                ": BigInt.parse('0')"));
      });

      test('required BigInt without default uses plain BigInt.parse', () {
        final flat = flatten(generateSeedVault());

        expect(
            flat,
            contains(
                "totalGrams: BigInt.parse(json['totalGrams'].toString())"));
        // Not null-guarded and no fallback
        expect(flat, isNot(contains("json['totalGrams'] != null")));
      });

      test('optional BigInt uses null-guarded parse', () {
        final flat = flatten(generateSeedVault());

        expect(
            flat,
            contains("limitGrams: json['limitGrams'] != null "
                "? BigInt.parse(json['limitGrams'].toString()) "
                ": null"));
      });
    });

    group('toJson', () {
      test('serializes BigInt via .toString()', () {
        final flat = flatten(generateSeedVault());

        // storedGrams is non-nullable in the model (required param)
        expect(flat, contains("'storedGrams': storedGrams.toString()"));
        expect(flat, contains("'totalGrams': totalGrams.toString()"));
        // limitGrams is nullable → null-aware toString
        expect(flat, contains("'limitGrams': limitGrams?.toString()"));
      });
    });

    group('CreateSeedVaultInput', () {
      test(
          'BigInt with default is nullable WITHOUT @Default — the database '
          'applies the schema default when omitted', () {
        final code = generateSeedVault();
        final flat = flatten(code);

        // Isolate the CreateSeedVaultInput class body
        final start = flat.indexOf('class CreateSeedVaultInput');
        expect(start, greaterThanOrEqualTo(0));
        final end = flat.indexOf('class ', start + 1);
        final createInput = flat.substring(start, end);

        expect(createInput, contains('BigInt? storedGrams'));
        expect(createInput, isNot(contains('@Default(')));
        // Required BigInt without schema default is still required
        expect(createInput, contains('required BigInt totalGrams'));
        // CreateInput toJson serializes BigInt via toString and skips nulls
        expect(
            createInput,
            contains("if (storedGrams != null) "
                "'storedGrams': storedGrams?.toString()"));
      });
    });
  });
}
