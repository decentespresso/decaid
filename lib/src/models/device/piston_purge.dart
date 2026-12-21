import 'package:reaprime/src/models/errors.dart';

const int kAppPresenceFeatureBit = 0x01;
const int kAppPistonPurgeFeatureBit = 0x04;
const int kPistonPurgeFeatureCapsBit = 0x02;

class PistonPurgeStatus {
  const PistonPurgeStatus({
    required this.requiredFlag,
    required this.cause,
    required this.stage,
    required this.lastResult,
  });

  final bool requiredFlag;
  final int cause;
  final int stage;
  final int lastResult;

  Map<String, dynamic> toJson() => {
    'required': requiredFlag,
    'cause': cause,
    'stage': stage,
    'lastResult': lastResult,
  };

  static PistonPurgeStatus decodeFrame(
    List<int> frame, {
    required int expectedAddress,
  }) {
    if (frame.length < 8) {
      throw PistonPurgeProtocolException(
        'PumpPurgeStatus frame too short (${frame.length} bytes)',
      );
    }
    final address = (frame[1] << 16) | (frame[2] << 8) | frame[3];
    if (address != expectedAddress) {
      throw PistonPurgeProtocolException(
        'PumpPurgeStatus response address 0x'
        '${address.toRadixString(16)} does not match 0x'
        '${expectedAddress.toRadixString(16)}',
      );
    }
    final flag = frame[4];
    if (flag != 0 && flag != 1) {
      throw PistonPurgeProtocolException(
        'PumpPurgeStatus required flag $flag is invalid',
      );
    }
    return PistonPurgeStatus(
      requiredFlag: flag == 1,
      cause: frame[5],
      stage: frame[6],
      lastResult: frame[7],
    );
  }

  @override
  bool operator ==(Object other) =>
      other is PistonPurgeStatus &&
      requiredFlag == other.requiredFlag &&
      cause == other.cause &&
      stage == other.stage &&
      lastResult == other.lastResult;

  @override
  int get hashCode => Object.hash(requiredFlag, cause, stage, lastResult);

  @override
  String toString() =>
      'PistonPurgeStatus(required: $requiredFlag, cause: $cause, '
      'stage: $stage, lastResult: $lastResult)';
}

abstract interface class PistonPurgeCapability {
  bool get pistonPurgeSupported;

  Future<PistonPurgeStatus> readPistonPurgeStatus();

  PistonPurgeStartTicket beginPistonPurgeStart();

  Future<void> dispatchPistonPurgeStart(
    PistonPurgeStartTicket ticket, {
    void Function()? verifyOwner,
  });
}

abstract interface class PistonPurgeStartTicket {
  bool get dispatched;

  bool get isCancelled;

  void cancel();
}

class PistonPurgeUnsupportedException implements Exception {
  final String message;

  const PistonPurgeUnsupportedException([
    this.message = 'pistonPurge is not supported',
  ]);

  @override
  String toString() => 'PistonPurgeUnsupportedException: $message';
}

class PistonPurgeProtocolException implements Exception {
  final String message;

  const PistonPurgeProtocolException(this.message);

  @override
  String toString() => 'PistonPurgeProtocolException: $message';
}

class PistonPurgeSessionChangedException implements Exception {
  const PistonPurgeSessionChangedException();

  @override
  String toString() =>
      'PistonPurgeSessionChangedException: pistonPurge session changed';
}

class PistonPurgeStateConflictException implements Exception {
  const PistonPurgeStateConflictException([
    this.message =
        'pistonPurge requires current raw Idle StateInfo on a negotiated '
        'Bengle session',
  ]);

  final String message;

  @override
  String toString() => 'PistonPurgeStateConflictException: $message';
}

class PistonPurgeStartPendingException implements Exception {
  const PistonPurgeStartPendingException([
    this.message = 'a pistonPurge start is already pending',
  ]);

  final String message;

  @override
  String toString() => 'PistonPurgeStartPendingException: $message';
}

class PistonPurgeStartCancelledException implements Exception {
  const PistonPurgeStartCancelledException([
    this.message = 'the pistonPurge start was superseded before dispatch',
  ]);

  final String message;

  @override
  String toString() => 'PistonPurgeStartCancelledException: $message';
}

class PistonPurgeStatusUnavailableException
    implements PistonPurgeCommandTimeoutException, MmrTimeoutException {
  PistonPurgeStatusUnavailableException({
    this.quarantined = false,
    this.cause,
    this.timeout = const Duration(seconds: 2),
  });

  final bool quarantined;

  @override
  final Object? cause;

  @override
  final Duration timeout;

  @override
  bool get outcomeUnknown => true;

  @override
  String get mmrItemName => 'pumpPurgeStatus';

  @override
  String toString() =>
      'PistonPurgeStatusUnavailableException: pistonPurge status unavailable'
      '${quarantined ? ' (awaiting late reply discard)' : ''}'
      '${cause == null ? '' : ' ($cause)'}';
}

class PistonPurgeCommandTimeoutException implements Exception {
  const PistonPurgeCommandTimeoutException({
    required this.outcomeUnknown,
    this.cause,
  });

  final bool outcomeUnknown;
  final Object? cause;

  @override
  String toString() =>
      'PistonPurgeCommandTimeoutException: commanded start acknowledgement '
      'was lost (outcomeUnknown: $outcomeUnknown)${cause == null ? '' : ' ($cause)'}';
}
