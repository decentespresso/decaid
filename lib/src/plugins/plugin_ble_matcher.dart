import 'package:reaprime/src/models/device/ble_service_identifier.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';

enum PluginBleMatch { match, noMatch, indeterminate }

final String protectedMachineBleServiceUuid = normalizePluginBleUuid(
  de1ServiceUUID,
);
final String sharedPluginBleServiceUuid = normalizePluginBleUuid('ffff');

bool isProtectedMachineBleService(String normalizedUuid) =>
    normalizedUuid == protectedMachineBleServiceUuid;

String normalizePluginBleUuid(String value) {
  final lower = value.toLowerCase();
  if (RegExp(r'^[0-9a-f]{8}$').hasMatch(lower)) {
    return '$lower-0000-1000-8000-00805f9b34fb';
  }
  try {
    return BleServiceIdentifier.parse(lower).long;
  } on ArgumentError {
    throw const FormatException('Invalid BLE UUID');
  }
}

class PluginBleNamePredicate {
  final String mode;
  final String value;

  const PluginBleNamePredicate._(this.mode, this.value);

  factory PluginBleNamePredicate.fromJson(dynamic json) {
    if (json is! Map ||
        json.length != 1 ||
        !const ['exact', 'prefix', 'contains'].contains(json.keys.single) ||
        json.values.single is! String ||
        (json.values.single as String).isEmpty ||
        (json.values.single as String).length > 248) {
      throw const FormatException('Invalid BLE name predicate');
    }
    return PluginBleNamePredicate._(
      json.keys.single as String,
      json.values.single as String,
    );
  }

  bool matches(String name) {
    final lower = name.toLowerCase();
    final expected = value.toLowerCase();
    return switch (mode) {
      'exact' => lower == expected,
      'prefix' => lower.startsWith(expected),
      _ => lower.contains(expected),
    };
  }

  Map<String, String> toJson() => {mode: value};
}

class PluginBleMatcher {
  final List<PluginBleNamePredicate>? namePredicates;
  final bool _nameDeclaredAsList;
  final List<String>? serviceUuids;

  const PluginBleMatcher._(
    this.namePredicates,
    this._nameDeclaredAsList,
    this.serviceUuids,
  );

  factory PluginBleMatcher.fromJson(dynamic json) {
    if (json is! Map ||
        json.isEmpty ||
        json.keys.any((key) => key != 'name' && key != 'serviceUuids')) {
      throw const FormatException('Invalid BLE matcher');
    }
    List<PluginBleNamePredicate>? namePredicates;
    var nameDeclaredAsList = false;
    if (json.containsKey('name')) {
      final name = json['name'];
      if (name is List) {
        if (name.isEmpty || name.length > 64) {
          throw const FormatException('Invalid BLE name predicate list');
        }
        nameDeclaredAsList = true;
        namePredicates = List.unmodifiable(
          name.map(PluginBleNamePredicate.fromJson),
        );
      } else {
        namePredicates = List.unmodifiable([
          PluginBleNamePredicate.fromJson(name),
        ]);
      }
    }
    List<String>? services;
    if (json.containsKey('serviceUuids')) {
      final values = json['serviceUuids'];
      if (values is! List ||
          values.isEmpty ||
          values.length > 64 ||
          values.any((value) => value is! String)) {
        throw const FormatException('Invalid BLE service UUID list');
      }
      services = List.unmodifiable(
        values.cast<String>().map(normalizePluginBleUuid),
      );
    }
    return PluginBleMatcher._(namePredicates, nameDeclaredAsList, services);
  }

  PluginBleMatch evaluate({
    String? name,
    bool nameComplete = false,
    Iterable<String>? serviceUuids,
    bool servicesComplete = true,
  }) {
    var unresolved = false;
    final namePredicates = this.namePredicates;
    if (namePredicates != null) {
      if (name == null) {
        if (nameComplete) return PluginBleMatch.noMatch;
        unresolved = true;
      } else if (!namePredicates.any((predicate) => predicate.matches(name))) {
        return PluginBleMatch.noMatch;
      }
    }
    final requiredServices = this.serviceUuids;
    if (requiredServices != null) {
      if (serviceUuids == null) {
        unresolved = true;
      } else {
        final matches = serviceUuids
            .map(normalizePluginBleUuid)
            .any(requiredServices.contains);
        if (!matches) {
          if (servicesComplete) return PluginBleMatch.noMatch;
          unresolved = true;
        }
      }
    }
    return unresolved ? PluginBleMatch.indeterminate : PluginBleMatch.match;
  }

  Map<String, dynamic> toJson() => {
    if (namePredicates case final predicates?)
      'name': _nameDeclaredAsList
          ? [for (final predicate in predicates) predicate.toJson()]
          : predicates.single.toJson(),
    if (serviceUuids != null) 'serviceUuids': serviceUuids,
  };
}
