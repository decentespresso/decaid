import 'package:reaprime/src/models/data/workflow.dart';

enum _Source { absent, ambiguous, hint, firmware }

class De1appSerial {
  const De1appSerial._(this._source, [this._serial]);

  static const absent = De1appSerial._(_Source.absent);
  static const ambiguous = De1appSerial._(_Source.ambiguous);
  final _Source _source;
  final String? _serial;

  static De1appSerial fromBlock(Object? block, {bool firmware = false}) {
    if (block == null || block == '') return absent;
    if (block is! Map) return ambiguous;
    if (!block.containsKey('sn')) return absent;
    final value = block['sn'];
    if (value is! String && value is! int) return ambiguous;
    final serial = value.toString().trim();
    final number = int.tryParse(serial);
    if (number == null ||
        number <= 0 ||
        number > 0x7fffffff ||
        number.toString() != serial) {
      return ambiguous;
    }
    return De1appSerial._(firmware ? _Source.firmware : _Source.hint, serial);
  }

  De1appSerial merge(De1appSerial other) {
    if (this == absent) return other;
    if (other == absent) return this;
    if (_serial != other._serial) return ambiguous;
    return _source == _Source.firmware ? this : other;
  }

  WorkflowMachine get machine => _source == _Source.firmware
      ? WorkflowMachine(
          provenanceStatus: WorkflowMachineProvenanceStatus.captured,
          serialNumber: _serial,
        )
      : const WorkflowMachine(
          provenanceStatus: WorkflowMachineProvenanceStatus.unavailable,
        );
}
