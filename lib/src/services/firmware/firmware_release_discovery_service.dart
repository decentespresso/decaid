import 'dart:async';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:reaprime/src/services/firmware/de1_release_image_format_profile.dart';
import 'package:reaprime/src/services/firmware/firmware_release_admission_ledger.dart';
import 'package:reaprime/src/services/firmware/firmware_release_check_cadence.dart';
import 'package:reaprime/src/services/firmware/firmware_release_evidence_store.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';
import 'package:reaprime/src/services/github_rate_limit.dart';

const String firmwareReleaseDiscoveryDirectoryName = 'firmware-release';

const FirmwareReleaseFamily firmwareAutomaticCheckFamily =
    FirmwareReleaseFamily.de1;
const FirmwareReleaseChannel firmwareAutomaticCheckChannel =
    FirmwareReleaseChannel.stable;

class FirmwareReleaseDiscoveryService {
  FirmwareReleaseDiscoveryService({
    required http.Client client,
    required Directory stateDirectory,
    required Future<bool> Function() automaticChecksEnabled,
    FirmwareReleaseSourceLimits limits = const FirmwareReleaseSourceLimits(),
    FirmwareReleaseMetadataCache? cache,
    FirmwareReleaseAdmissionLedger? admissionLedger,
    DateTime Function()? now,
    Logger? logger,
  }) : _client = client,
       _log = logger ?? Logger('FirmwareReleaseDiscovery') {
    _cadence = _createCadence(
      client: client,
      stateDirectory: stateDirectory,
      automaticChecksEnabled: automaticChecksEnabled,
      limits: limits,
      cache: cache,
      admissionLedger: admissionLedger,
      now: now ?? clock.now,
      shuttingDown: () => _disposed,
    );
  }

  static FirmwareReleaseCheckCadence _createCadence({
    required http.Client client,
    required Directory stateDirectory,
    required Future<bool> Function() automaticChecksEnabled,
    required FirmwareReleaseSourceLimits limits,
    required FirmwareReleaseMetadataCache? cache,
    required FirmwareReleaseAdmissionLedger? admissionLedger,
    required DateTime Function() now,
    required bool Function() shuttingDown,
  }) {
    final provider = FirmwareReleaseProvider(
      client: client,
      cache: cache ?? FirmwareReleaseMetadataCache(),
      limits: limits,
      rateLimit: GithubRateLimit(now: now),
      imageFormatProfiles: const [De1ReleaseImageFormatProfile()],
      evidenceStore: FirmwareReleaseEvidenceFileStore(
        file: File(
          p.join(stateDirectory.path, firmwareReleaseEvidenceFileName),
        ),
        repository: firmwareReleaseRepository,
      ),
    );
    return FirmwareReleaseCheckCadence(
      provider.check,
      automaticChecksEnabled,
      now,
      admissionLedger:
          admissionLedger ??
          FirmwareReleaseAdmissionFileLedger(
            file: File(
              p.join(
                stateDirectory.path,
                firmwareReleaseAdmissionLedgerFileName,
              ),
            ),
          ),
      shuttingDown: shuttingDown,
    );
  }

  final http.Client _client;
  final Logger _log;
  late final FirmwareReleaseCheckCadence _cadence;

  final Set<Future<void>> _owned = {};

  bool _disposed = false;
  Future<void>? _teardown;

  Future<FirmwareReleaseCheck> check({
    required FirmwareReleaseFamily family,
    required FirmwareReleaseChannel channel,
  }) {
    if (_disposed) {
      return Future.value(
        FirmwareReleaseCheck(
          family: family,
          channel: channel,
          status: FirmwareReleaseCheckStatus.unavailable,
          issue: FirmwareReleaseCheckIssue.sourceUnavailable,
          detail: 'discovery service is shut down',
        ),
      );
    }
    return _own(_cadence.check(family: family, channel: channel));
  }

  Future<FirmwareAutomaticCheckOutcome> checkAutomatically() {
    if (_disposed) {
      return Future.value(
        const FirmwareAutomaticCheckSkipped(
          FirmwareAutomaticCheckRefusal.shuttingDown,
        ),
      );
    }
    return _own(
      _cadence.checkAutomatically(
        family: firmwareAutomaticCheckFamily,
        channel: firmwareAutomaticCheckChannel,
      ),
    );
  }

  void triggerAutomaticCheck() {
    if (_disposed) return;
    unawaited(_trigger());
  }

  Future<void> _trigger() async {
    try {
      await checkAutomatically();
    } catch (error, stackTrace) {
      _log.warning(
        'Automatic firmware metadata check failed',
        error,
        stackTrace,
      );
    }
  }

  Future<void> dispose() {
    final existing = _teardown;
    if (existing != null) return existing;
    _disposed = true;
    _client.close();
    return _teardown = _drain();
  }

  Future<void> _drain() async {
    while (_owned.isNotEmpty) {
      await Future.wait(_owned.toList());
    }
  }

  Future<T> _own<T>(Future<T> operation) {
    late final Future<void> tracked;
    tracked = operation.then((_) {}, onError: (Object _) {}).whenComplete(() {
      _owned.remove(tracked);
    });
    _owned.add(tracked);
    return operation;
  }
}
