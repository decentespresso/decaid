part of 'unified_de1.dart';

const Duration _pistonPurgeProbeTimeout = Duration(milliseconds: 500);
const Duration _pistonPurgeStatusTimeout = Duration(seconds: 2);
const Duration _pistonPurgeParkCheckDelay = Duration(seconds: 1);

final class _PumpPurgeStatusAttempt {
  _PumpPurgeStatusAttempt({
    required this.owner,
    required this.generation,
    required this.epoch,
    required this.requestSeq,
    required this.hintSeq,
  });

  final Object owner;
  final int generation;
  final int epoch;
  final int requestSeq;
  final int hintSeq;
  int? dispatchIngressSeq;
  bool matchingStatusFrameObserved = false;
}

extension UnifiedDe1PistonPurge on UnifiedDe1 {
  int _appFeatureFlagsWord({required bool includePistonPurge}) =>
      kAppPresenceFeatureBit |
      (includePistonPurge ? kAppPistonPurgeFeatureBit : 0);

  bool _shouldNegotiatePistonPurge() =>
      implementation == DeviceImplementation.bengle &&
      isBengleModelValue(_connectedModelValue ?? -1);

  void _finishPistonPurgeOptIn() {
    final done = _pistonPurgeOptInDone;
    _pistonPurgeOptInDone = null;
    _pistonPurgeOptInOwner = null;
    _pistonPurgeOptInGeneration = -1;
    if (done != null && !done.isCompleted) done.complete();
  }

  void _clearPistonPurge() {
    final pending = _pistonPurgeStart;
    _pistonPurgeStart = null;
    pending?._markCancelledByDevice();
    ++_pistonPurgeEpoch;
    _pistonPurgeNegotiated = false;
    _pistonPurgeReady = false;
    _pistonPurgeOwner = null;
    _pistonPurgeGeneration = -1;
    _pistonPurgeSupportedEpoch = -1;
    _finishPistonPurgeOptIn();
    _transport.clearRawStateInfoEvidence();
  }

  void _clearPistonPurgeSession() {
    _pistonPurgeInitOwner = null;
    _clearPistonPurge();
    _resetPumpPurgeFreshness();
  }

  void _cancelOwnedPistonPurgeStart() {
    _pistonPurgeStart?.cancel();
  }

  void _releasePistonPurgeStart(_UnifiedDe1PistonPurgeStartTicket ticket) {
    if (identical(_pistonPurgeStart, ticket)) _pistonPurgeStart = null;
  }

  bool _pistonPurgeBaseSessionCurrent(
    Object? owner,
    int generation,
    int epoch,
  ) =>
      owner != null &&
      _sessionActive &&
      identical(_sessionOwner, owner) &&
      generation >= 0 &&
      generation == _transport.connectionGeneration &&
      epoch == _pistonPurgeEpoch;

  bool get _pistonPurgeNegotiatedSessionCurrent =>
      _pistonPurgeNegotiated &&
      _pistonPurgeOwner != null &&
      identical(_pistonPurgeOwner, _sessionOwner) &&
      _pistonPurgeGeneration == _transport.connectionGeneration &&
      _pistonPurgeSupportedEpoch == _pistonPurgeEpoch;

  bool get _pistonPurgeSupportedNow =>
      _pistonPurgeReady && _pistonPurgeNegotiatedSessionCurrent;

  bool _isPumpPurgeAttemptCurrent(_PumpPurgeStatusAttempt attempt) =>
      _pistonPurgeSupportedNow &&
      identical(_pistonPurgeOwner, attempt.owner) &&
      _pistonPurgeGeneration == attempt.generation &&
      _pistonPurgeSupportedEpoch == attempt.epoch &&
      _pistonPurgeBaseSessionCurrent(
        attempt.owner,
        attempt.generation,
        attempt.epoch,
      );

  void _resetPumpPurgeFreshness() {
    ++_pumpPurgeRequirementSeq;
    ++_pumpPurgeHintSeq;
    _setPumpPurgeRequired(null);
    _pumpPurgeLatestIngressState = null;
    _pumpPurgeInRawPurgeState = false;
    _pumpPurgeInRawAirPurge = false;
    _pumpPurgeLastRawSubstateByte = null;
    _pumpPurgeRefreshQueued = false;
    _pumpPurgeStatusInFlight = null;
    _pumpPurgeStatusAttempt = null;
    _cancelPumpPurgeParkCheck();
    _clearPumpPurgeQuarantine();
  }

  void _disposePumpPurgeFreshness() {
    _resetPumpPurgeFreshness();
    _pumpPurgeParkTimer?.cancel();
    _pumpPurgeParkTimer = null;
    if (!_pumpPurgeRequirementChanges.isClosed) {
      _pumpPurgeRequirementChanges.close();
    }
  }

  void _setPumpPurgeRequired(bool? value) {
    if (_pumpPurgeRequired == value) return;
    _pumpPurgeRequired = value;
    _schedulePumpPurgeSnapshotUpdate();
  }

  void _schedulePumpPurgeSnapshotUpdate() {
    if (_pumpPurgeSnapshotUpdateScheduled ||
        _pumpPurgeRequirementChanges.isClosed) {
      return;
    }
    _pumpPurgeSnapshotUpdateScheduled = true;
    scheduleMicrotask(() {
      _pumpPurgeSnapshotUpdateScheduled = false;
      if (!_pumpPurgeRequirementChanges.isClosed) {
        _pumpPurgeRequirementChanges.add(null);
      }
    });
  }

  void _cancelPumpPurgeParkCheck() {
    _pumpPurgeParkTimer?.cancel();
    _pumpPurgeParkTimer = null;
  }

  void _schedulePumpPurgeParkCheck() {
    _cancelPumpPurgeParkCheck();
    _pumpPurgeParkTimer = Timer(_pistonPurgeParkCheckDelay, () {
      _pumpPurgeParkTimer = null;
      if (!_pistonPurgeSupportedNow) return;
      _requestPumpPurgeStatusRefresh();
    });
  }

  void _invalidateStalePumpPurgeFalse() {
    ++_pumpPurgeRequirementSeq;
    if (_pumpPurgeRequired == false) {
      _setPumpPurgeRequired(null);
    }
  }

  void _applyPumpPurgeAuthorityHint({required bool invalidateInFlight}) {
    ++_pumpPurgeHintSeq;
    if (invalidateInFlight) ++_pumpPurgeRequirementSeq;
    _setPumpPurgeRequired(true);
  }

  void _onRawStateInfoIngress(ByteData frame) {
    if (implementation != DeviceImplementation.bengle) return;
    if (frame.lengthInBytes < 2) return;
    final stateByte = frame.getUint8(0);
    final substateByte = frame.getUint8(1);
    final previousIngress = _pumpPurgeLatestIngressState;
    _pumpPurgeLatestIngressState = mapDe1StateInfoToMachineStateSnapshot(
      stateByte: stateByte,
      substateByte: substateByte,
      bengle: true,
    );
    final rawState = De1StateEnum.fromHexValue(stateByte);
    final isPurge = rawState == De1StateEnum.pistonPurge;
    final wasPurge = _pumpPurgeInRawPurgeState;
    final isAirPurge = rawState == De1StateEnum.airPurge;
    final wasAirPurge = _pumpPurgeInRawAirPurge;
    final supported = _pistonPurgeSupportedNow;
    final isHint = rawState == De1StateEnum.idle && substateByte == 26;
    final wasHint =
        previousIngress != null &&
        previousIngress.state == MachineState.idle &&
        previousIngress.substate == MachineSubstate.pumpPurgeNeeded;
    var shouldRefresh = false;
    if (isPurge != wasPurge) {
      _pumpPurgeInRawPurgeState = isPurge;
      if (supported) {
        _invalidateStalePumpPurgeFalse();
        if (isPurge) {
          _cancelPumpPurgeParkCheck();
        } else {
          _schedulePumpPurgeParkCheck();
        }
        shouldRefresh = true;
      }
    } else if (isPurge && supported) {
      if (substateByte == 14 && _pumpPurgeLastRawSubstateByte != 14) {
        _schedulePumpPurgeParkCheck();
        shouldRefresh = true;
      }
    }
    if (isAirPurge != wasAirPurge) {
      _pumpPurgeInRawAirPurge = isAirPurge;
      if (supported) {
        _invalidateStalePumpPurgeFalse();
        if (!isAirPurge) shouldRefresh = true;
      }
    }
    if (supported && isHint) {
      _applyPumpPurgeAuthorityHint(invalidateInFlight: !wasHint);
      if (!wasHint) shouldRefresh = true;
    }
    if (supported && shouldRefresh) {
      _requestPumpPurgeStatusRefresh();
    }
    _pumpPurgeLastRawSubstateByte = isPurge ? substateByte : null;
  }

  bool _isPumpPurgeStatusFrame(Uint8List bytes) {
    if (bytes.length < 4) return false;
    final address = (bytes[1] << 16) | (bytes[2] << 8) | bytes[3];
    return address == (BengleMmr.pumpPurgeStatus.address & 0xFFFFFF);
  }

  bool get _isPumpPurgeQuarantineCurrent =>
      _pumpPurgeStatusQuarantined &&
      identical(_pumpPurgeQuarantineOwner, _sessionOwner) &&
      _pumpPurgeQuarantineGeneration == _transport.connectionGeneration;

  void _clearPumpPurgeQuarantine() {
    _pumpPurgeStatusQuarantined = false;
    _pumpPurgeQuarantineOwner = null;
    _pumpPurgeQuarantineGeneration = -1;
    _pumpPurgeLateReplySub?.cancel();
    _pumpPurgeLateReplySub = null;
  }

  void _markPumpPurgeStatusQuarantined(Object owner, int generation) {
    if (!identical(_sessionOwner, owner) ||
        _transport.connectionGeneration != generation) {
      return;
    }
    _pumpPurgeStatusQuarantined = true;
    _pumpPurgeQuarantineOwner = owner;
    _pumpPurgeQuarantineGeneration = generation;
    _pumpPurgeRefreshQueued = false;
    _pumpPurgeLateReplySub?.cancel();
    _pumpPurgeLateReplySub = _mmr.listen((data) {
      if (!identical(_sessionOwner, owner) ||
          _transport.connectionGeneration != generation) {
        return;
      }
      if (!_isPumpPurgeStatusFrame(data.buffer.asUint8List())) return;
      _clearPumpPurgeQuarantine();
    });
  }

  void _requestPumpPurgeStatusRefresh() {
    if (!_pistonPurgeSupportedNow) return;
    if (_isPumpPurgeQuarantineCurrent) return;
    if (_pumpPurgeStatusInFlight != null) {
      _pumpPurgeRefreshQueued = true;
      return;
    }
    _pumpPurgeRefreshQueued = false;
    unawaited(
      _readPistonPurgeStatusFresh()
          .then<void>(
            (_) {},
            onError: (Object error, StackTrace stack) {
              _log.fine('pistonPurge background status refresh failed: $error');
            },
          )
          .whenComplete(_runQueuedPumpPurgeStatusRefresh),
    );
  }

  void _runQueuedPumpPurgeStatusRefresh() {
    if (!_pumpPurgeRefreshQueued) return;
    _pumpPurgeRefreshQueued = false;
    if (!_pistonPurgeSupportedNow) return;
    if (_isPumpPurgeQuarantineCurrent) return;
    if (_pumpPurgeStatusInFlight != null) {
      _pumpPurgeRefreshQueued = true;
      return;
    }
    _requestPumpPurgeStatusRefresh();
  }

  int _decodePistonPurgeWordFrame(
    List<int> frame, {
    required int expectedAddress,
    required String label,
  }) {
    if (frame.length < 8) {
      throw PistonPurgeProtocolException(
        '$label response too short (${frame.length} bytes)',
      );
    }
    final address = (frame[1] << 16) | (frame[2] << 8) | frame[3];
    if (address != expectedAddress) {
      throw PistonPurgeProtocolException(
        '$label response address 0x${address.toRadixString(16)} '
        'does not match 0x${expectedAddress.toRadixString(16)}',
      );
    }
    return frame[4] | (frame[5] << 8) | (frame[6] << 16) | (frame[7] << 24);
  }

  Future<bool> _probePistonPurgeFeatureCaps(
    Object owner,
    int generation,
    int epoch,
  ) async {
    if (!_pistonPurgeBaseSessionCurrent(owner, generation, epoch)) return false;
    try {
      final frame = await _mmrReadRaw(
        BengleMmr.featureCaps.address,
        label: BengleMmr.featureCaps.name,
        timeout: _pistonPurgeProbeTimeout,
        retries: 0,
        strictResponse: true,
        retryOnTimeout: false,
        beforeDispatch: () {
          if (!_pistonPurgeBaseSessionCurrent(owner, generation, epoch)) {
            throw const PistonPurgeSessionChangedException();
          }
        },
        shouldRetryAfterRecovery: () =>
            _pistonPurgeBaseSessionCurrent(owner, generation, epoch),
      );
      if (!_pistonPurgeBaseSessionCurrent(owner, generation, epoch)) {
        return false;
      }
      final mask = _decodePistonPurgeWordFrame(
        frame,
        expectedAddress: BengleMmr.featureCaps.address,
        label: BengleMmr.featureCaps.name,
      );
      return (mask & kPistonPurgeFeatureCapsBit) != 0;
    } catch (error, stackTrace) {
      if (error is DeviceNotConnectedException &&
          error is! GattAttributeUnavailableException) {
        rethrow;
      }
      _log.warning(
        'Bengle FeatureCaps probe unavailable; keeping legacy mode: $error',
        error,
        stackTrace,
      );
      return false;
    }
  }

  Future<void> _writeAppFeatureFlagsBound(
    Object owner,
    int generation,
    int epoch,
    int flags, {
    bool allowUnguardedDispatch = false,
  }) async {
    bool isCurrent() =>
        _pistonPurgeBaseSessionCurrent(owner, generation, epoch);
    if (!isCurrent()) throw const PistonPurgeSessionChangedException();
    final retryOnTimeout = (flags & kAppPistonPurgeFeatureBit) == 0;
    if (!_transport.supportsGuardedDispatch) {
      if (!allowUnguardedDispatch) {
        throw UnsupportedError(
          'Transport does not support guarded serial writes',
        );
      }
      await _mmrWriteRaw(
        MMRItem.appFeatureFlags.address,
        _packMMRInt(flags),
        label: MMRItem.appFeatureFlags.name,
        retryOnTimeout: retryOnTimeout,
        shouldRetryAfterRecovery: isCurrent,
      );
      if (!isCurrent()) throw const PistonPurgeSessionChangedException();
      return;
    }
    await _mmrWriteRaw(
      MMRItem.appFeatureFlags.address,
      _packMMRInt(flags),
      label: MMRItem.appFeatureFlags.name,
      retryOnTimeout: retryOnTimeout,
      beforeDispatch: () {
        if (!isCurrent()) throw const PistonPurgeSessionChangedException();
      },
      shouldRetryAfterRecovery: isCurrent,
    );
    if (!isCurrent()) throw const PistonPurgeSessionChangedException();
  }

  void _beginPistonPurgeOptIn(Object owner, int generation) {
    final done = Completer<void>();
    _pistonPurgeOptInDone = done;
    _pistonPurgeOptInOwner = owner;
    _pistonPurgeOptInGeneration = generation;
  }

  Future<void> _negotiatePistonPurgeOnConnect({
    required Object owner,
    required int generation,
    required int epoch,
    required bool alwaysWritePresence,
  }) async {
    final candidateSupported = await _probePistonPurgeFeatureCaps(
      owner,
      generation,
      epoch,
    );
    if (!_pistonPurgeBaseSessionCurrent(owner, generation, epoch)) return;
    if (!candidateSupported) {
      if (alwaysWritePresence) {
        await _writeAppFeatureFlagsBound(
          owner,
          generation,
          epoch,
          _appFeatureFlagsWord(includePistonPurge: false),
          allowUnguardedDispatch: true,
        );
      }
      return;
    }
    _beginPistonPurgeOptIn(owner, generation);
    try {
      await _writeAppFeatureFlagsBound(
        owner,
        generation,
        epoch,
        _appFeatureFlagsWord(includePistonPurge: true),
      );
      if (!_pistonPurgeBaseSessionCurrent(owner, generation, epoch)) return;
      _pistonPurgeNegotiated = true;
      _pistonPurgeReady = false;
      _pistonPurgeOwner = owner;
      _pistonPurgeGeneration = generation;
      _pistonPurgeSupportedEpoch = epoch;
      _transport.clearRawStateInfoEvidence();
    } finally {
      _finishPistonPurgeOptIn();
    }
    await _transport.refreshRawStateInfo();
  }

  Future<void> _renegotiatePistonPurgeAfterRecovery(
    Object owner,
    int generation,
    int epoch,
  ) async {
    if (!_shouldNegotiatePistonPurge()) return;
    if (!_pistonPurgeBaseSessionCurrent(owner, generation, epoch)) return;
    try {
      final supported = await _probePistonPurgeFeatureCaps(
        owner,
        generation,
        epoch,
      );
      if (!supported) return;
      if (!_pistonPurgeBaseSessionCurrent(owner, generation, epoch)) return;
      _beginPistonPurgeOptIn(owner, generation);
      try {
        await _writeAppFeatureFlagsBound(
          owner,
          generation,
          epoch,
          _appFeatureFlagsWord(includePistonPurge: true),
        );
        if (!_pistonPurgeBaseSessionCurrent(owner, generation, epoch)) return;
        _pistonPurgeNegotiated = true;
        _pistonPurgeOwner = owner;
        _pistonPurgeGeneration = generation;
        _pistonPurgeSupportedEpoch = epoch;
        _transport.clearRawStateInfoEvidence();
        unawaited(_transport.refreshRawStateInfo());
        final initComplete = identical(_pistonPurgeInitOwner, owner);
        final becameReady = initComplete && !_pistonPurgeReady;
        _pistonPurgeReady = initComplete;
        if (becameReady) {
          _requestPumpPurgeStatusRefresh();
        }
      } finally {
        _finishPistonPurgeOptIn();
      }
    } catch (error, stackTrace) {
      _log.warning(
        'Bengle piston purge renegotiation after recovery failed: $error',
        error,
        stackTrace,
      );
    }
  }

  Future<PistonPurgeStatus> _readPistonPurgeStatusFresh() async {
    if (!_pistonPurgeSupportedNow) {
      throw const PistonPurgeUnsupportedException();
    }
    if (_isPumpPurgeQuarantineCurrent) {
      throw PistonPurgeStatusUnavailableException(quarantined: true);
    }
    final owner = _pistonPurgeOwner!;
    final generation = _pistonPurgeGeneration;
    final epoch = _pistonPurgeSupportedEpoch;
    bool pinnedCurrent() =>
        _pistonPurgeSupportedNow &&
        identical(_pistonPurgeOwner, owner) &&
        _pistonPurgeGeneration == generation &&
        _pistonPurgeSupportedEpoch == epoch &&
        _pistonPurgeBaseSessionCurrent(owner, generation, epoch);

    var waitedForObsolete = false;
    while (true) {
      if (!pinnedCurrent()) {
        throw const PistonPurgeSessionChangedException();
      }
      if (_isPumpPurgeQuarantineCurrent) {
        throw PistonPurgeStatusUnavailableException(quarantined: true);
      }
      final inFlight = _pumpPurgeStatusInFlight;
      final attempt = _pumpPurgeStatusAttempt;
      if (inFlight == null || attempt == null) {
        return await _startPumpPurgeStatusAttemptFor(owner, generation, epoch);
      }
      if (!identical(attempt.owner, owner) ||
          attempt.generation != generation ||
          attempt.epoch != epoch) {
        throw const PistonPurgeSessionChangedException();
      }
      if (attempt.requestSeq != _pumpPurgeRequirementSeq) {
        if (waitedForObsolete) {
          throw const PistonPurgeSessionChangedException();
        }
        waitedForObsolete = true;
        try {
          await inFlight;
        } catch (_) {}
        continue;
      }
      final status = await inFlight;
      if (!pinnedCurrent() || attempt.requestSeq != _pumpPurgeRequirementSeq) {
        throw const PistonPurgeSessionChangedException();
      }
      return status;
    }
  }

  Future<PistonPurgeStatus> _startPumpPurgeStatusAttemptFor(
    Object owner,
    int generation,
    int epoch,
  ) {
    if (!_pistonPurgeSupportedNow ||
        !identical(_pistonPurgeOwner, owner) ||
        _pistonPurgeGeneration != generation ||
        _pistonPurgeSupportedEpoch != epoch ||
        !_pistonPurgeBaseSessionCurrent(owner, generation, epoch)) {
      throw const PistonPurgeSessionChangedException();
    }
    final attempt = _PumpPurgeStatusAttempt(
      owner: owner,
      generation: generation,
      epoch: epoch,
      requestSeq: _pumpPurgeRequirementSeq,
      hintSeq: _pumpPurgeHintSeq,
    );
    final completer = Completer<PistonPurgeStatus>();
    final future = completer.future;
    _pumpPurgeStatusInFlight = future;
    _pumpPurgeStatusAttempt = attempt;
    unawaited(_runPumpPurgeStatusAttempt(attempt, completer));
    return future;
  }

  Future<void> _runPumpPurgeStatusAttempt(
    _PumpPurgeStatusAttempt attempt,
    Completer<PistonPurgeStatus> completer,
  ) async {
    try {
      final status = await _executePumpPurgeStatusAttempt(attempt);
      if (!completer.isCompleted) completer.complete(status);
    } catch (error, stackTrace) {
      if (!completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
    } finally {
      if (identical(_pumpPurgeStatusInFlight, completer.future)) {
        _pumpPurgeStatusInFlight = null;
        _pumpPurgeStatusAttempt = null;
      }
      _runQueuedPumpPurgeStatusRefresh();
    }
  }

  bool _hasPumpPurgeStatusAddress(List<int>? frame) {
    if (frame == null || frame.length < 4) return false;
    final address = (frame[1] << 16) | (frame[2] << 8) | frame[3];
    return address == (BengleMmr.pumpPurgeStatus.address & 0xFFFFFF);
  }

  Future<PistonPurgeStatus> _executePumpPurgeStatusAttempt(
    _PumpPurgeStatusAttempt attempt,
  ) async {
    if (!_isPumpPurgeAttemptCurrent(attempt) ||
        attempt.requestSeq != _pumpPurgeRequirementSeq) {
      throw const PistonPurgeSessionChangedException();
    }
    var dispatched = false;
    int? dispatchSeq;
    List<int>? frame;
    final ingressSub = _transport.mmrIngress.listen((event) {
      final boundary = attempt.dispatchIngressSeq;
      if (boundary == null || event.$1 <= boundary) return;
      if (!_isPumpPurgeAttemptCurrent(attempt)) return;
      if (!_isPumpPurgeStatusFrame(event.$2.buffer.asUint8List())) {
        return;
      }
      attempt.matchingStatusFrameObserved = true;
    });
    try {
      final responseFrame = await _mmrReadRaw(
        BengleMmr.pumpPurgeStatus.address,
        label: BengleMmr.pumpPurgeStatus.name,
        timeout: _pistonPurgeStatusTimeout,
        retries: 0,
        strictResponse: true,
        retryOnTimeout: false,
        beforeDispatch: () {
          if (!_isPumpPurgeAttemptCurrent(attempt)) {
            throw const PistonPurgeSessionChangedException();
          }
          if (_isPumpPurgeQuarantineCurrent) {
            throw PistonPurgeStatusUnavailableException(quarantined: true);
          }
          if (attempt.requestSeq != _pumpPurgeRequirementSeq) {
            throw const PistonPurgeSessionChangedException();
          }
          dispatchSeq = _pumpPurgeRequirementSeq;
          attempt.dispatchIngressSeq = _transport.mmrIngressSequence;
          dispatched = true;
        },
        shouldRetryAfterRecovery: () =>
            _isPumpPurgeAttemptCurrent(attempt) &&
            attempt.requestSeq == _pumpPurgeRequirementSeq,
      );
      frame = responseFrame;
      final status = PistonPurgeStatus.decodeFrame(
        responseFrame,
        expectedAddress: BengleMmr.pumpPurgeStatus.address,
      );
      if (!_isPumpPurgeAttemptCurrent(attempt) ||
          attempt.requestSeq != _pumpPurgeRequirementSeq ||
          dispatchSeq != _pumpPurgeRequirementSeq) {
        throw const PistonPurgeSessionChangedException();
      }
      if (attempt.hintSeq != _pumpPurgeHintSeq && !status.requiredFlag) {
        throw const PistonPurgeSessionChangedException();
      }
      _setPumpPurgeRequired(status.requiredFlag);
      if (!status.requiredFlag) {
        _cancelPumpPurgeParkCheck();
      }
      return status;
    } on PistonPurgeProtocolException {
      if (dispatched && !_hasPumpPurgeStatusAddress(frame)) {
        _markPumpPurgeStatusQuarantined(attempt.owner, attempt.generation);
      }
      if (attempt.matchingStatusFrameObserved &&
          _isPumpPurgeQuarantineCurrent) {
        _clearPumpPurgeQuarantine();
      }
      final quarantinePreserved =
          dispatched &&
          _isPumpPurgeQuarantineCurrent &&
          !_hasPumpPurgeStatusAddress(frame);
      if (_isPumpPurgeAttemptCurrent(attempt) &&
          attempt.hintSeq == _pumpPurgeHintSeq &&
          (quarantinePreserved ||
              attempt.requestSeq == _pumpPurgeRequirementSeq)) {
        _setPumpPurgeRequired(null);
      }
      rethrow;
    } on PistonPurgeSessionChangedException {
      rethrow;
    } on PistonPurgeUnsupportedException {
      rethrow;
    } catch (error) {
      if (error is PistonPurgeStatusUnavailableException) {
        rethrow;
      }
      if (dispatched && !attempt.matchingStatusFrameObserved) {
        _markPumpPurgeStatusQuarantined(attempt.owner, attempt.generation);
      }
      final quarantinePreserved = dispatched && _isPumpPurgeQuarantineCurrent;
      if (_isPumpPurgeAttemptCurrent(attempt) &&
          attempt.hintSeq == _pumpPurgeHintSeq &&
          (quarantinePreserved ||
              attempt.requestSeq == _pumpPurgeRequirementSeq)) {
        _setPumpPurgeRequired(null);
      }
      if (error is MmrTimeoutException ||
          error is TimeoutException ||
          error is BleTimeoutException) {
        throw PistonPurgeStatusUnavailableException(
          quarantined: dispatched && !attempt.matchingStatusFrameObserved,
          cause: error,
        );
      }
      if (dispatched &&
          _isPumpPurgeAttemptCurrent(attempt) &&
          error is! PistonPurgeSessionChangedException &&
          error is! PistonPurgeUnsupportedException) {
        throw PistonPurgeStatusUnavailableException(
          quarantined: !attempt.matchingStatusFrameObserved,
          cause: error,
        );
      }
      rethrow;
    } finally {
      unawaited(ingressSub.cancel());
    }
  }

  PistonPurgeStartTicket _beginPistonPurgeStart() {
    if (!_pistonPurgeSupportedNow) {
      throw const PistonPurgeUnsupportedException();
    }
    if (_pistonPurgeStart != null) {
      throw const PistonPurgeStartPendingException();
    }
    if (!_transport.rawStateInfoIsRawIdle) {
      if (!_transport.hasRawStateInfoEvidence) {
        unawaited(_transport.refreshRawStateInfo());
      }
      throw const PistonPurgeStateConflictException();
    }
    final ticket = _UnifiedDe1PistonPurgeStartTicket(
      this,
      owner: _pistonPurgeOwner!,
      generation: _pistonPurgeGeneration,
      epoch: _pistonPurgeSupportedEpoch,
    );
    _pistonPurgeStart = ticket;
    return ticket;
  }

  Future<void> _dispatchPistonPurgeStart(
    PistonPurgeStartTicket ticket, {
    void Function()? verifyOwner,
  }) async {
    if (ticket is! _UnifiedDe1PistonPurgeStartTicket ||
        !identical(ticket.device, this)) {
      throw const PistonPurgeStartCancelledException();
    }
    if (!ticket.claimDispatch()) {
      throw const PistonPurgeStartPendingException(
        'the pistonPurge start ticket is already being dispatched',
      );
    }
    ticket.attachOwnerGuard(verifyOwner);
    try {
      ticket.verifyForDispatch(markDispatched: false);
      final data = Uint8List(1)..[0] = De1StateEnum.pistonPurge.hexValue;
      await _transport.writeWithResponse(
        Endpoint.requestedState,
        data,
        retryOnTimeout: false,
        beforeDispatch: () {
          ticket.verifyForDispatch(markDispatched: true);
        },
      );
    } on SerialWriteStalledException catch (error) {
      throw PistonPurgeCommandTimeoutException(
        outcomeUnknown: ticket.dispatched,
        cause: error,
      );
    } on BleTimeoutException catch (error) {
      throw PistonPurgeCommandTimeoutException(
        outcomeUnknown: ticket.dispatched,
        cause: error,
      );
    } on TimeoutException catch (error) {
      throw PistonPurgeCommandTimeoutException(
        outcomeUnknown: ticket.dispatched,
        cause: error,
      );
    } finally {
      _releasePistonPurgeStart(ticket);
    }
  }

  void _markPistonPurgeReadyForOwner({Object? owner}) {
    final target = owner ?? _sessionOwner;
    if (target == null || !identical(target, _sessionOwner)) return;
    _pistonPurgeInitOwner = target;
    if (!_pistonPurgeNegotiatedSessionCurrent) return;
    final becameReady = !_pistonPurgeReady;
    _pistonPurgeReady = true;
    if (becameReady) {
      _requestPumpPurgeStatusRefresh();
    }
  }

  void _invalidatePistonPurgeNegotiationForOwner({Object? owner}) {
    if (owner != null && !identical(owner, _sessionOwner)) return;
    _clearPistonPurgeSession();
  }
}

final class _UnifiedDe1PistonPurgeStartTicket
    implements PistonPurgeStartTicket {
  _UnifiedDe1PistonPurgeStartTicket(
    this.device, {
    required this.owner,
    required this.generation,
    required this.epoch,
  });

  final UnifiedDe1 device;
  final Object owner;
  final int generation;
  final int epoch;
  bool _cancelled = false;
  bool _claimed = false;
  bool _dispatched = false;
  void Function()? _verifyOwner;

  @override
  bool get dispatched => _dispatched;

  @override
  bool get isCancelled => _cancelled;

  @override
  void cancel() {
    _cancelled = true;
    if (!_dispatched) device._releasePistonPurgeStart(this);
  }

  void _markCancelledByDevice() {
    _cancelled = true;
  }

  bool claimDispatch() {
    if (_claimed) return false;
    if (_cancelled) {
      throw const PistonPurgeStartCancelledException();
    }
    _claimed = true;
    return true;
  }

  void attachOwnerGuard(void Function()? guard) {
    _verifyOwner = guard;
  }

  void verifyForDispatch({required bool markDispatched}) {
    if (_cancelled) {
      throw const PistonPurgeStartCancelledException();
    }
    if (!_claimed) {
      throw const PistonPurgeStartCancelledException(
        'the pistonPurge start was not claimed for dispatch',
      );
    }
    if (!identical(device._pistonPurgeStart, this)) {
      throw const PistonPurgeStartCancelledException(
        'the pistonPurge start was superseded',
      );
    }
    if (!device._pistonPurgeSupportedNow ||
        !identical(device._pistonPurgeOwner, owner) ||
        device._pistonPurgeGeneration != generation ||
        device._pistonPurgeSupportedEpoch != epoch ||
        !device._pistonPurgeBaseSessionCurrent(owner, generation, epoch)) {
      throw const PistonPurgeStartCancelledException(
        'the pistonPurge session changed',
      );
    }
    if (!device._transport.rawStateInfoIsRawIdle) {
      throw const PistonPurgeStateConflictException();
    }
    _verifyOwner?.call();
    if (markDispatched) {
      if (_dispatched) {
        throw const PistonPurgeStartCancelledException(
          'the pistonPurge start was already dispatched',
        );
      }
      _dispatched = true;
    }
  }
}

mixin PistonPurgeDevice on UnifiedDe1 implements PistonPurgeCapability {
  @override
  bool get pistonPurgeSupported => _pistonPurgeSupportedNow;

  @override
  Future<PistonPurgeStatus> readPistonPurgeStatus() =>
      _readPistonPurgeStatusFresh();

  @override
  PistonPurgeStartTicket beginPistonPurgeStart() => _beginPistonPurgeStart();

  @override
  Future<void> dispatchPistonPurgeStart(
    PistonPurgeStartTicket ticket, {
    void Function()? verifyOwner,
  }) => _dispatchPistonPurgeStart(ticket, verifyOwner: verifyOwner);

  @override
  Future<void> requestState(MachineState newState) async {
    if (newState == MachineState.pistonPurge) {
      final ticket = beginPistonPurgeStart();
      await dispatchPistonPurgeStart(ticket);
      return;
    }
    await super.requestState(newState);
  }

  @protected
  void invalidatePistonPurgeNegotiation({Object? owner}) =>
      _invalidatePistonPurgeNegotiationForOwner(owner: owner);

  @protected
  void markPistonPurgeReady({Object? owner}) =>
      _markPistonPurgeReadyForOwner(owner: owner);
}
