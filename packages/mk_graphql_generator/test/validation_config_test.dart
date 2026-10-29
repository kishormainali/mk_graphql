import 'dart:io';

import 'package:build/build.dart';
import 'package:gql/language.dart';
import 'package:mk_graphql_generator/src/config/builder_options.dart';
import 'package:mk_graphql_generator/src/validation/operation_validator.dart';
import 'package:test/test.dart';

MkGraphQLConfig _config(Map<String, dynamic> options) =>
    MkGraphQLConfig.fromOptions(
      BuilderOptions(options),
      autoDetectedSchemaPath: 'lib/schema.graphql',
    );

void main() {
  group('validate option', () {
    test('defaults to error', () {
      expect(_config({}).validate, ValidationMode.error);
    });

    test('accepts error, warn and off', () {
      expect(_config({'validate': 'error'}).validate, ValidationMode.error);
      expect(_config({'validate': 'warn'}).validate, ValidationMode.warn);
      expect(_config({'validate': 'off'}).validate, ValidationMode.off);
    });

    test('is case-insensitive and accepts booleans', () {
      expect(_config({'validate': 'WARN'}).validate, ValidationMode.warn);
      expect(_config({'validate': false}).validate, ValidationMode.off);
      expect(_config({'validate': true}).validate, ValidationMode.error);
    });

    test('rejects an unknown value instead of guessing', () {
      expect(
        () => _config({'validate': 'warning'}),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.toString(),
            'message',
            allOf(contains('validate'), contains('warning')),
          ),
        ),
      );
    });
  });

  group('reportValidation', () {
    final issues = [
      const ValidationIssue('Cannot query field "x".', line: 3, column: 5),
    ];

    test('error mode logs errors with file and position, and stops', () {
      final errors = <String>[];
      final warnings = <String>[];

      final stop = reportValidation(
        path: 'lib/a.graphql',
        issues: issues,
        mode: ValidationMode.error,
        onError: errors.add,
        onWarning: warnings.add,
      );

      expect(stop, isTrue);
      expect(warnings, isEmpty);
      expect(errors.single, 'lib/a.graphql:3:5: Cannot query field "x".');
    });

    test('warn mode logs warnings and continues', () {
      final errors = <String>[];
      final warnings = <String>[];

      final stop = reportValidation(
        path: 'lib/a.graphql',
        issues: issues,
        mode: ValidationMode.warn,
        onError: errors.add,
        onWarning: warnings.add,
      );

      expect(stop, isFalse);
      expect(errors, isEmpty);
      expect(warnings, hasLength(1));
    });

    test('no issues never stops or logs', () {
      final logged = <String>[];

      final stop = reportValidation(
        path: 'lib/a.graphql',
        issues: const [],
        mode: ValidationMode.error,
        onError: logged.add,
        onWarning: logged.add,
      );

      expect(stop, isFalse);
      expect(logged, isEmpty);
    });
  });

  group('the example app', () {
    // Real-world corpus: valid operations must never be flagged.
    final dir = Directory('../../example/lib/graphql');

    test('its operations validate cleanly against its schema', () {
      final schema = File('${dir.path}/schema.graphql');
      final ops = File('${dir.path}/anime.graphql');
      if (!schema.existsSync() || !ops.existsSync()) {
        markTestSkipped('example app not present');
        return;
      }

      final issues = validateOperations(
        document: parseString(ops.readAsStringSync()),
        schema: parseString(schema.readAsStringSync()),
        customScalars: {'FuzzyDateInt'},
      );

      expect(issues, isEmpty, reason: issues.join('\n'));
    });
  });
}
