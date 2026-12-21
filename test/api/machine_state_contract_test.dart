import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:yaml/yaml.dart';

List<String> _enumValues(String specPath, String schemaName) {
  final spec = loadYaml(File(specPath).readAsStringSync()) as YamlMap;
  final schemas = (spec['components'] as YamlMap)['schemas'] as YamlMap;
  final schema = schemas[schemaName] as YamlMap?;
  if (schema == null) {
    fail('$specPath $schemaName: schema is missing');
  }
  final values = schema['enum'];
  if (values is! YamlList) {
    fail(
      '$specPath $schemaName: expected an enum list, found ${values.runtimeType}',
    );
  }
  return values
      .map((value) {
        if (value is! String) {
          fail('$specPath $schemaName: enum entry $value is not a string');
        }
        return value;
      })
      .toList(growable: false);
}

void _expectMatchesRuntimeEnum({
  required String specPath,
  required String enumName,
  required Iterable<String> runtimeValues,
}) {
  final expected = runtimeValues.toSet();
  final actual = _enumValues(specPath, enumName);

  final seen = <String>{};
  final duplicates = <String>{};
  for (final value in actual) {
    if (!seen.add(value)) {
      duplicates.add(value);
    }
  }

  final actualSet = actual.toSet();
  final missing = expected.difference(actualSet).toList()..sort();
  final unexpected = actualSet.difference(expected).toList()..sort();
  final duplicateList = duplicates.toList()..sort();

  expect(
    missing.isEmpty && unexpected.isEmpty && duplicateList.isEmpty,
    isTrue,
    reason:
        '$specPath $enumName does not match serialized Dart enum values:\n'
        '  missing (${missing.length}): ${missing.join(', ')}\n'
        '  unexpected (${unexpected.length}): ${unexpected.join(', ')}\n'
        '  duplicates (${duplicateList.length}): ${duplicateList.join(', ')}',
  );
}

void main() {
  test('assets/api/rest_v1.yml MachineState matches serialized MachineState values', () {
    _expectMatchesRuntimeEnum(
      specPath: 'assets/api/rest_v1.yml',
      enumName: 'MachineState',
      runtimeValues: MachineState.values.map((value) => value.name),
    );
  });

  test('assets/api/rest_v1.yml MachineSubstate matches serialized MachineSubstate values', () {
    _expectMatchesRuntimeEnum(
      specPath: 'assets/api/rest_v1.yml',
      enumName: 'MachineSubstate',
      runtimeValues: MachineSubstate.values.map((value) => value.name),
    );
  });

  test('assets/api/websocket_v1.yml MachineState matches serialized MachineState values', () {
    _expectMatchesRuntimeEnum(
      specPath: 'assets/api/websocket_v1.yml',
      enumName: 'MachineState',
      runtimeValues: MachineState.values.map((value) => value.name),
    );
  });

  test('assets/api/websocket_v1.yml MachineSubstate matches serialized MachineSubstate values', () {
    _expectMatchesRuntimeEnum(
      specPath: 'assets/api/websocket_v1.yml',
      enumName: 'MachineSubstate',
      runtimeValues: MachineSubstate.values.map((value) => value.name),
    );
  });
}
