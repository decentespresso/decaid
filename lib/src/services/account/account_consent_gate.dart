import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:reaprime/src/services/account/account_consent_store.dart';

typedef AccountConsentPrompt = Future<AccountConsentDecision?> Function(
  String callerLabel,
);

class ActiveSkinConsent {
  final String? id;
  final String name;
  final String path;

  const ActiveSkinConsent({this.id, required this.name, required this.path});

  String get key {
    final installedId = id?.trim();
    return installedId != null && installedId.isNotEmpty
        ? 'skin:$installedId'
        : 'skin:path:${_pathDigest(path)}';
  }
}

class AccountConsentGate {
  final AccountConsentStore _store;
  final AccountConsentPrompt _prompt;
  final Set<String> _trustedConsentKeys;
  final bool _trustAllConsent;
  final Logger _log;
  final Map<String, _PendingConsentRequest> _pending = {};
  final Map<String, String> _callerLabels = {};

  AccountConsentGate({
    required this._store,
    required this._prompt,
    Set<String> trustedConsentKeys = const {},
    this._trustAllConsent = false,
    Logger? log,
  }) : _trustedConsentKeys = Set.unmodifiable(
         trustedConsentKeys
             .map((key) => key.trim())
             .where((key) => key.isNotEmpty),
       ),
       _log = log ?? Logger('AccountConsentGate');

  void registerCallerLabel(String callerId, String label) {
    final id = callerId.trim();
    final value = label.trim();
    if (id.isNotEmpty && value.isNotEmpty) _callerLabels[id] = value;
  }

  Future<bool> requireConsent(String callerId) async {
    final id = callerId.trim();
    final subject = _subjectFor(id);
    if (subject == null) return false;
    if (_trustAllConsent || _trustedConsentKeys.contains(subject.key)) {
      return true;
    }

    final resetGeneration = _store.resetGeneration;
    final pending = _pendingDecision(subject.key, resetGeneration);
    if (pending != null) return _delivered(await pending, resetGeneration);

    final AccountConsentDecision? known;
    try {
      known = await _store.read(subject.key);
    } catch (error, stackTrace) {
      _log.warning(
        'Failed to read consent for ${subject.key}',
        error,
        stackTrace,
      );
      return false;
    }
    if (resetGeneration != _store.resetGeneration) return false;
    if (known != null) return known == AccountConsentDecision.allowed;

    final pendingAfterRead = _pendingDecision(subject.key, resetGeneration);
    if (pendingAfterRead != null) {
      return _delivered(await pendingAfterRead, resetGeneration);
    }

    final request = _promptAndPersist(subject, resetGeneration);
    final entry = _PendingConsentRequest(resetGeneration, request);
    _pending[subject.key] = entry;
    final bool decision;
    try {
      decision = await request;
    } finally {
      if (identical(_pending[subject.key], entry)) {
        _pending.remove(subject.key);
      }
    }
    return _delivered(decision, resetGeneration);
  }

  bool _delivered(bool allowed, int resetGeneration) =>
      allowed && resetGeneration == _store.resetGeneration;

  Future<bool>? _pendingDecision(String key, int resetGeneration) {
    final entry = _pending[key];
    if (entry == null) return null;
    if (entry.resetGeneration == resetGeneration) return entry.decision;
    _pending.remove(key);
    return null;
  }

  Future<bool> _promptAndPersist(
    _ConsentSubject subject,
    int resetGeneration,
  ) async {
    final AccountConsentDecision? decision;
    try {
      decision = await _prompt(subject.label);
    } catch (error, stackTrace) {
      _log.warning(
        'Consent prompt failed for ${subject.key}',
        error,
        stackTrace,
      );
      return false;
    }
    if (decision == null) return false;

    final bool persisted;
    try {
      persisted = await _store.writeIfCurrent(
        subject.key,
        decision,
        resetGeneration: resetGeneration,
      );
    } catch (error, stackTrace) {
      _log.warning(
        'Failed to persist consent for ${subject.key}',
        error,
        stackTrace,
      );
      return false;
    }
    if (!persisted) return false;
    if (resetGeneration != _store.resetGeneration) return false;
    return decision == AccountConsentDecision.allowed;
  }

  _ConsentSubject? _subjectFor(String callerId) {
    if (callerId.startsWith('skin:')) {
      final id = callerId.substring(5).trim();
      if (id.isEmpty) return null;
      return _ConsentSubject(callerId, _callerLabels[callerId] ?? 'Skin "$id"');
    }

    if (callerId.startsWith('plugin:')) {
      final id = callerId.substring(7);
      if (id.trim().isEmpty) return null;
      return _ConsentSubject(callerId, 'Plugin "$id"');
    }
    if (callerId.startsWith('api:')) {
      final id = callerId.substring(4);
      if (id.trim().isEmpty) return null;
      return _ConsentSubject(
        callerId,
        _callerLabels[callerId] ?? 'API client "$id"',
      );
    }
    return null;
  }
}

String _pathDigest(String path) => sha256
    .convert(utf8.encode(p.normalize(p.absolute(path.trim()))))
    .toString();

class _ConsentSubject {
  final String key;
  final String label;

  const _ConsentSubject(this.key, this.label);
}

class _PendingConsentRequest {
  final int resetGeneration;
  final Future<bool> decision;

  const _PendingConsentRequest(this.resetGeneration, this.decision);
}
