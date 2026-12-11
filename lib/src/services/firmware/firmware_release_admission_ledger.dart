import 'dart:convert';
import 'dart:io';

/// Schema version of the durable automatic check ledger this build writes.
const int firmwareReleaseAdmissionLedgerSchemaVersion = 1;

/// Fixed ledger file name inside whichever directory the composition root
/// injects; nothing here derives a path from a request.
const String firmwareReleaseAdmissionLedgerFileName =
    'firmware-release-admission.json';

/// Byte bound of the whole ledger, applied to reads and to writes.
const int firmwareReleaseAdmissionLedgerMaxFileBytes = 512;

const int _maxTimestampLength = 32;

const Set<String> _envelopeKeys = {
  'schemaVersion',
  'nextAutomaticCheckAt',
  'providerRetryAt',
};

/// Durable bound of the one repository-wide automatic metadata check.
///
/// This is policy, never evidence: it names when the next automatic admission
/// is allowed and, when a result reported one, the provider deadline before
/// which no check may be attempted. It holds no release identity, so it can
/// never make metadata current, supply a validator or authorize an install.
final class FirmwareReleaseCheckPolicy {
  const FirmwareReleaseCheckPolicy({
    this.nextAutomaticCheckAt,
    this.providerRetryAt,
  });

  /// A policy that records nothing.
  static const FirmwareReleaseCheckPolicy none = FirmwareReleaseCheckPolicy();

  /// First instant at which another automatic admission is allowed. No earlier
  /// instant is eligible, so a clock that moved backwards can never make this
  /// policy due sooner. Null when no admission was ever recorded.
  final DateTime? nextAutomaticCheckAt;

  /// Provider-reported deadline that defers every check of the repository
  /// until it passes. Null when no result ever reported one.
  final DateTime? providerRetryAt;

  bool get isEmpty => nextAutomaticCheckAt == null && providerRetryAt == null;

  /// Combines this policy with [other] without ever moving a bound earlier.
  FirmwareReleaseCheckPolicy mergedWith(FirmwareReleaseCheckPolicy other) =>
      FirmwareReleaseCheckPolicy(
        nextAutomaticCheckAt: _later(
          nextAutomaticCheckAt,
          other.nextAutomaticCheckAt,
        ),
        providerRetryAt: _later(providerRetryAt, other.providerRetryAt),
      );
}

/// What the injected ledger says about the durable automatic check bound.
sealed class FirmwareReleaseAdmissionState {
  const FirmwareReleaseAdmissionState();
}

/// A trustworthy ledger left by an earlier run.
final class FirmwareReleaseAdmissionRecorded
    extends FirmwareReleaseAdmissionState {
  const FirmwareReleaseAdmissionRecorded(this.policy);

  final FirmwareReleaseCheckPolicy policy;
}

/// No ledger exists yet. This is the only state that lets an automatic check
/// initialize the repository bound.
final class FirmwareReleaseAdmissionMissing
    extends FirmwareReleaseAdmissionState {
  const FirmwareReleaseAdmissionMissing();
}

/// A ledger that cannot be trusted: unreadable, corrupt, oversized, not a file,
/// or written by a schema this build does not understand. A configured
/// automatic check fails closed on it, and nothing here overwrites it.
final class FirmwareReleaseAdmissionUnusable
    extends FirmwareReleaseAdmissionState {
  const FirmwareReleaseAdmissionUnusable();
}

/// Injected seam for the durable bound of the one repository-wide automatic
/// check.
///
/// Both operations report failure as a value: a store that cannot read or write
/// must defer automatic checks, never throw at a caller and never disturb a
/// manual result. Merging is monotone, so an interleaved update can delay a
/// later admission but can never make one due earlier.
abstract interface class FirmwareReleaseAdmissionLedger {
  Future<FirmwareReleaseAdmissionState> read();

  /// Persists [update] merged with what is already stored and returns whether
  /// the state on disk now holds it. False means the automatic check must not
  /// start.
  Future<bool> merge(FirmwareReleaseCheckPolicy update);
}

/// One bounded, versioned JSON record of the automatic check bound and the
/// provider deadline it knows about.
///
/// Semantics:
/// - A missing file is [FirmwareReleaseAdmissionMissing].
/// - A file whose top-level schema parses but is not the exact envelope this
///   build writes, including an unknown later schema version, is
///   [FirmwareReleaseAdmissionUnusable] and is never rewritten.
/// - A record that would say nothing is unusable rather than empty: only an
///   absent file permits initialization.
/// - Each [merge] reads, keeps the later bound of every field and rewrites the
///   file once through a uniquely named staging directory under the same parent
///   and a rename. Operations are serialised within this instance; there is no
///   cross-process lock, so two processes sharing one file are not supported.
/// - Timestamps are stored as UTC ISO-8601 instants and must read back
///   byte-identically, so a shifted or ambiguous instant is refused.
final class FirmwareReleaseAdmissionFileLedger
    implements FirmwareReleaseAdmissionLedger {
  FirmwareReleaseAdmissionFileLedger({required this.file});

  final File file;

  Future<void> _tail = Future<void>.value();

  @override
  Future<FirmwareReleaseAdmissionState> read() => _serialised(_read);

  @override
  Future<bool> merge(FirmwareReleaseCheckPolicy update) =>
      _serialised(() async {
        final stored = await _read();
        final existing = switch (stored) {
          FirmwareReleaseAdmissionRecorded(:final policy) => policy,
          FirmwareReleaseAdmissionMissing() => FirmwareReleaseCheckPolicy.none,
          FirmwareReleaseAdmissionUnusable() => null,
        };
        if (existing == null) return false;
        final merged = existing.mergedWith(update);
        if (merged.isEmpty) return true;
        return _write(merged);
      });

  Future<T> _serialised<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  Future<FirmwareReleaseAdmissionState> _read() async {
    final FileSystemEntityType type;
    try {
      type = await FileSystemEntity.type(file.path, followLinks: false);
    } on FileSystemException {
      return const FirmwareReleaseAdmissionUnusable();
    }
    if (type == FileSystemEntityType.notFound) {
      return const FirmwareReleaseAdmissionMissing();
    }
    if (type != FileSystemEntityType.file) {
      return const FirmwareReleaseAdmissionUnusable();
    }

    final bytes = await _readBounded();
    if (bytes == null) return const FirmwareReleaseAdmissionUnusable();
    return _decode(bytes);
  }

  /// Reads at most the byte bound plus one byte through one opened handle, so a
  /// ledger that grew since it was reached is refused instead of allocated.
  Future<List<int>?> _readBounded() async {
    const limit = firmwareReleaseAdmissionLedgerMaxFileBytes + 1;
    final RandomAccessFile handle;
    try {
      handle = await file.open(mode: FileMode.read);
    } on FileSystemException {
      return null;
    }
    try {
      final bytes = <int>[];
      while (bytes.length < limit) {
        final chunk = await handle.read(limit - bytes.length);
        if (chunk.isEmpty) break;
        bytes.addAll(chunk);
      }
      return bytes.length > firmwareReleaseAdmissionLedgerMaxFileBytes
          ? null
          : bytes;
    } on FileSystemException {
      return null;
    } finally {
      await _closeQuietly(handle);
    }
  }

  FirmwareReleaseAdmissionState _decode(List<int> bytes) {
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      return const FirmwareReleaseAdmissionUnusable();
    }
    if (decoded is! Map<String, dynamic>) {
      return const FirmwareReleaseAdmissionUnusable();
    }
    final version = decoded['schemaVersion'];
    if (version is! int ||
        version != firmwareReleaseAdmissionLedgerSchemaVersion) {
      return const FirmwareReleaseAdmissionUnusable();
    }
    if (!_hasExactKeys(decoded, _envelopeKeys)) {
      return const FirmwareReleaseAdmissionUnusable();
    }

    final nextValue = decoded['nextAutomaticCheckAt'];
    final retryValue = decoded['providerRetryAt'];
    final nextAutomaticCheckAt = nextValue == null
        ? null
        : _parseTimestamp(nextValue);
    final providerRetryAt = retryValue == null
        ? null
        : _parseTimestamp(retryValue);
    if ((nextValue != null && nextAutomaticCheckAt == null) ||
        (retryValue != null && providerRetryAt == null)) {
      return const FirmwareReleaseAdmissionUnusable();
    }

    final policy = FirmwareReleaseCheckPolicy(
      nextAutomaticCheckAt: nextAutomaticCheckAt,
      providerRetryAt: providerRetryAt,
    );
    return policy.isEmpty
        ? const FirmwareReleaseAdmissionUnusable()
        : FirmwareReleaseAdmissionRecorded(policy);
  }

  Future<bool> _write(FirmwareReleaseCheckPolicy policy) async {
    final bytes = utf8.encode(
      jsonEncode({
        'schemaVersion': firmwareReleaseAdmissionLedgerSchemaVersion,
        'nextAutomaticCheckAt': policy.nextAutomaticCheckAt
            ?.toUtc()
            .toIso8601String(),
        'providerRetryAt': policy.providerRetryAt?.toUtc().toIso8601String(),
      }),
    );
    if (bytes.length > firmwareReleaseAdmissionLedgerMaxFileBytes) return false;

    final parent = file.parent;
    Directory? staging;
    try {
      if (!await parent.exists()) await parent.create(recursive: true);
      staging = await parent.createTemp(_stagingDirectoryPrefix);
      final staged = File(
        '${staging.path}/$firmwareReleaseAdmissionLedgerFileName',
      );
      final handle = await staged.open(mode: FileMode.writeOnly);
      try {
        await handle.writeFrom(bytes);
        await handle.flush();
      } finally {
        await handle.close();
      }
      await staged.rename(file.path);
      return true;
    } on FileSystemException {
      return false;
    } finally {
      if (staging != null) await _deleteQuietly(staging);
    }
  }
}

const String _stagingDirectoryPrefix =
    '.$firmwareReleaseAdmissionLedgerFileName.';

DateTime? _later(DateTime? current, DateTime? candidate) {
  if (current == null) return candidate;
  if (candidate == null) return current;
  return candidate.isAfter(current) ? candidate : current;
}

bool _hasExactKeys(Map<String, dynamic> json, Set<String> keys) =>
    json.length == keys.length && json.keys.every(keys.contains);

DateTime? _parseTimestamp(Object? value) {
  if (value is! String || value.length > _maxTimestampLength) return null;
  final parsed = DateTime.tryParse(value);
  if (parsed == null || !parsed.isUtc) return null;
  return parsed.toUtc().toIso8601String() == value ? parsed : null;
}

Future<void> _closeQuietly(RandomAccessFile handle) async {
  try {
    await handle.close();
  } on FileSystemException {
    // A read handle that fails to close cannot change the bytes already read.
  }
}

Future<void> _deleteQuietly(Directory directory) async {
  try {
    await directory.delete(recursive: true);
  } on FileSystemException {
    // Only the staging directory this write created is ever passed here.
  }
}
