part of 'unified_de1.dart';

extension UnifiedDe1Raw on UnifiedDe1 {
  void initRawStream() {
    if (_rawStreamInitialized) return;
    _rawStreamInitialized = true;
    _rawInputController.stream.listen((data) async {
      if (data.operation == De1RawOperationType.notify) {
        _log.fine("Ignoring ${data.operation.name}");
        return;
      }
      var endpoint = Endpoint.fromUuid(data.characteristicUUID);
      if (endpoint == null) {
        _log.info("Ignoring unknown endpoint: ${data.characteristicUUID}");
        return;
      }
      try {
        switch (data.operation) {
          case De1RawOperationType.read:
            var response = await _transport.read(endpoint);
            _rawMessageController.add(
              packToRaw(
                data.operation,
                data.characteristicUUID,
                response.buffer.asUint8List(),
              ),
            );
          case De1RawOperationType.write:
            var payload = _hexToBytes(data.payload);
            if (endpoint == Endpoint.readFromMMR &&
                implementation == DeviceImplementation.bengle &&
                _rawMmrReadCollidesWithPumpPurgeStatus(payload)) {
              throw StateError(
                'raw ReadFromMMR request collides with managed '
                'PumpPurgeStatus at 0x803994',
              );
            }
            await _transport.writeWithResponse(endpoint, payload);
            _rawMessageController.add(
              packToRaw(data.operation, data.characteristicUUID, payload),
            );
          case De1RawOperationType.notify:
        }
      } catch (e, st) {
        _log.severe("Failed to process raw: $e", e, st);
      }
    });
  }

  void notifyFrom(Endpoint e, Uint8List data) {
    if (_rawMessageController.isClosed || !_rawMessageController.hasListener) {
      return;
    }
    _rawMessageController.add(
      packToRaw(De1RawOperationType.notify, e.uuid, data),
    );
  }

  De1RawMessage packToRaw(
    De1RawOperationType operation,
    String characteristicUUID,
    Uint8List data,
  ) {
    return De1RawMessage(
      type: De1RawMessageType.response,
      operation: operation,
      characteristicUUID: characteristicUUID,
      payload: data
          .map((byte) => byte.toRadixString(16).padLeft(2, '0').toUpperCase())
          .join(),
    );
  }

  bool _rawMmrReadCollidesWithPumpPurgeStatus(List<int> payload) {
    if (payload.length < 4) return false;
    final start = (payload[1] << 16) | (payload[2] << 8) | payload[3];
    final words = payload[0] + 1;
    final target = BengleMmr.pumpPurgeStatus.address & 0xFFFFFF;
    if (start > target) return false;
    if (start + words * 4 <= target) return false;
    return (target - start) % 16 == 0;
  }

  Uint8List _hexToBytes(String hex) {
    final length = hex.length;
    final bytes = Uint8List(length ~/ 2);
    for (int i = 0; i < length; i += 2) {
      bytes[i ~/ 2] = int.parse(hex.substring(i, i + 2), radix: 16);
    }
    return bytes;
  }
}
