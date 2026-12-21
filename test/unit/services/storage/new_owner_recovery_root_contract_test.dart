import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:reaprime/src/services/storage/new_owner_reset_journal.dart';

const String _classificationOverrideKey = 'ROOT_CONTRACT_CLASSIFICATION';
const String _incorrectClassification = 'incorrect';
const String _discriminatorMarker =
    'ROOT_CONTRACT_DISCRIMINATOR_FAILED: the recovery root boundary contract '
    'did not refuse the ambiguous spelling, or reached child operations on a '
    'linked root';

bool get _misclassifiesLinkedRoot =>
    Platform.environment[_classificationOverrideKey] ==
    _incorrectClassification;

final class _RecordingRootFileSystem
    implements
        NewOwnerResetJournalFileOperations,
        NewOwnerResetJournalBoundedFileRead,
        NewOwnerResetJournalDirectoryObservation {
  _RecordingRootFileSystem({
    required this.boundary,
    required this.boundaryType,
    required this.resolvedSuffixType,
  });

  final String boundary;
  final FileSystemEntityType boundaryType;
  final FileSystemEntityType resolvedSuffixType;

  final List<String> typeQueries = [];
  final List<String> listingQueries = [];
  final List<String> readQueries = [];
  final List<String> stagedOpens = [];

  static const List<String> _harmlessSuffixes = [
    '/',
    '/.',
    '/./',
    '//',
    '/.//',
    '/./.',
  ];

  List<String> get childQueries => [
    for (final query in typeQueries)
      if (query != boundary) query,
    ...listingQueries,
    ...readQueries,
    ...stagedOpens,
  ];

  List<String> get foreignSpellings => [
    for (final query in [...typeQueries, ...listingQueries, ...readQueries])
      if (query != boundary && (query.endsWith('/') || query.contains('/.')))
        query,
  ];

  @override
  FileSystemEntityType typeSync(String path) {
    typeQueries.add(path);
    if (path == boundary) return boundaryType;
    if (_harmlessSuffixes.any((suffix) => path == '$boundary$suffix')) {
      return resolvedSuffixType;
    }
    return FileSystemEntityType.notFound;
  }

  @override
  List<String> listEntryNamesSync(String path) {
    listingQueries.add(path);
    return const [];
  }

  @override
  Uint8List readBytesBoundedSync(String path, {required int maxBytes}) {
    readQueries.add(path);
    throw FileSystemException('contract double holds no file content', path);
  }

  @override
  List<int> readBytesSync(String path) {
    readQueries.add(path);
    throw FileSystemException('contract double holds no file content', path);
  }

  @override
  int lengthSync(String path) {
    readQueries.add(path);
    throw FileSystemException('contract double holds no file content', path);
  }

  @override
  NewOwnerResetJournalStagedWrite openStaged(String path) {
    stagedOpens.add(path);
    throw FileSystemException('contract double holds no file content', path);
  }

  @override
  void renameSync(String from, String to) {
    stagedOpens.add(to);
    throw const FileSystemException('contract double refuses renames');
  }

  @override
  void deleteSync(String path) {
    stagedOpens.add(path);
    throw const FileSystemException('contract double refuses deletes');
  }
}

NewOwnerRetainedSkinPackageHandle _handle() =>
    NewOwnerRetainedSkinPackageHandle(
      skinId: 'studio.skin',
      bundledAssetKey: 'assets/bundled_skins/vendor-bundle.zip',
      byteLength: 8,
      sha256Hex: 'a' * 64,
    );

NewOwnerResetJournalFileStore _storeFor(
  String boundary,
  _RecordingRootFileSystem fileSystem,
) => NewOwnerResetJournalFileStore(
  File(p.join(boundary, newOwnerResetJournalFileName)),
  operations: fileSystem,
);

NewOwnerRetainedSkinPackageRejection? _packageReasonOf(Object? result) =>
    switch (result) {
      NewOwnerRetainedSkinPackageRejected(:final reason) => reason,
      _ => null,
    };

NewOwnerPreparedRetentionRejection? _preparedReasonOf(Object? result) =>
    switch (result) {
      NewOwnerPreparedRetentionRejected(:final reason) => reason,
      _ => null,
    };

void _expectRefusedAtBoundary(
  NewOwnerRetainedSkinPackageReadResult result,
  _RecordingRootFileSystem fileSystem,
) {
  expect(
    _packageReasonOf(result),
    NewOwnerRetainedSkinPackageRejection.recoveryRootUnavailable,
    reason: _discriminatorMarker,
  );
  expect(fileSystem.childQueries, isEmpty, reason: _discriminatorMarker);
}

void _expectPreparedRefusedAtBoundary(
  NewOwnerPreparedRetentionReadResult result,
  _RecordingRootFileSystem fileSystem,
) {
  expect(
    _preparedReasonOf(result),
    NewOwnerPreparedRetentionRejection.recoveryRootUnavailable,
    reason: _discriminatorMarker,
  );
  expect(fileSystem.childQueries, isEmpty, reason: _discriminatorMarker);
}

const String _windowsSkipReason = 'drive prefixes are a Windows path spelling';

void main() {
  const syntheticLink = '/synthetic/owned/link';
  const syntheticDirectory = '/synthetic/owned/plain';
  final String? windowsOnly = Platform.isWindows ? null : _windowsSkipReason;

  _RecordingRootFileSystem directoryDouble(String boundary) =>
      _RecordingRootFileSystem(
        boundary: boundary,
        boundaryType: FileSystemEntityType.directory,
        resolvedSuffixType: FileSystemEntityType.directory,
      );

  _RecordingRootFileSystem linkDouble(String boundary) =>
      _RecordingRootFileSystem(
        boundary: boundary,
        boundaryType: _misclassifiesLinkedRoot
            ? FileSystemEntityType.directory
            : FileSystemEntityType.link,
        resolvedSuffixType: FileSystemEntityType.directory,
      );

  test('root contract refuses ambiguous classification', () {
    final fileSystem = linkDouble(syntheticLink);

    final result = _storeFor(syntheticLink, fileSystem).readRetainedSkinPackage(
      recoveryRoot: Directory('$syntheticLink/'),
      expected: _handle(),
    );

    _expectRefusedAtBoundary(result, fileSystem);
  });

  test('root contract refuses an ambiguous prepared slot', () {
    final fileSystem = linkDouble(syntheticLink);

    final result = _storeFor(
      syntheticLink,
      fileSystem,
    ).readPreparedRetainedRecovery(recoveryRoot: Directory('$syntheticLink/.'));

    _expectPreparedRefusedAtBoundary(result, fileSystem);
  });

  test('root contract accepts ordinary directory', () {
    for (final spelling in [
      '$syntheticDirectory/',
      '$syntheticDirectory/.',
      '$syntheticDirectory/./',
    ]) {
      final fileSystem = directoryDouble(syntheticDirectory);

      final result = _storeFor(syntheticDirectory, fileSystem)
          .readRetainedSkinPackage(
            recoveryRoot: Directory(spelling),
            expected: _handle(),
          );

      expect(
        _packageReasonOf(result),
        NewOwnerRetainedSkinPackageRejection.slotAbsent,
        reason: 'the ordinary spelling "$spelling" was not inspected',
      );
      expect(
        fileSystem.typeQueries.first,
        syntheticDirectory,
        reason: spelling,
      );
      expect(fileSystem.foreignSpellings, isEmpty, reason: spelling);
      expect(
        fileSystem.listingQueries,
        everyElement(syntheticDirectory),
        reason: spelling,
      );
    }
  });

  test('root contract accepts a relative ordinary directory spelling', () {
    const relativeBoundary = 'synthetic/owned/plain';
    final fileSystem = directoryDouble(relativeBoundary);

    final result = _storeFor(relativeBoundary, fileSystem)
        .readRetainedSkinPackage(
          recoveryRoot: Directory('$relativeBoundary/./'),
          expected: _handle(),
        );

    expect(
      _packageReasonOf(result),
      NewOwnerRetainedSkinPackageRejection.slotAbsent,
    );
    expect(fileSystem.typeQueries.first, relativeBoundary);
    expect(fileSystem.foreignSpellings, isEmpty);
  });

  test('root contract peels relative current-directory spellings', () {
    for (final spelling in ['.', './', '././']) {
      final fileSystem = directoryDouble('.');

      final result = _storeFor('.', fileSystem).readRetainedSkinPackage(
        recoveryRoot: Directory(spelling),
        expected: _handle(),
      );

      expect(
        _packageReasonOf(result),
        NewOwnerRetainedSkinPackageRejection.slotAbsent,
        reason:
            'the ordinary current-directory spelling "$spelling" was not peeled '
            'to "." and inspected',
      );
      expect(fileSystem.typeQueries.first, '.', reason: spelling);
      expect(fileSystem.foreignSpellings, isEmpty, reason: spelling);
      expect(
        fileSystem.childQueries.where((query) => query != '.'),
        everyElement(startsWith('./')),
        reason: spelling,
      );
    }
  });

  test('root contract preserves filesystem root spellings', () {
    for (final (spelling, boundary) in [
      ('/', '/'),
      ('//', '//'),
      ('/.', '/'),
      ('/./', '/'),
      ('/./.', '/'),
    ]) {
      final fileSystem = directoryDouble(boundary);

      final result = _storeFor(boundary, fileSystem).readRetainedSkinPackage(
        recoveryRoot: Directory(spelling),
        expected: _handle(),
      );

      expect(
        _packageReasonOf(result),
        NewOwnerRetainedSkinPackageRejection.slotAbsent,
        reason:
            'the filesystem root spelling "$spelling" was not peeled to '
            '"$boundary" and inspected',
      );
      expect(fileSystem.typeQueries.first, boundary, reason: spelling);
      expect(
        fileSystem.childQueries,
        everyElement(startsWith(boundary)),
        reason: 'the child paths of "$spelling" left the peeled root spelling',
      );
    }
  });

  test('root contract refuses an empty root spelling before any lookup', () {
    final retained = directoryDouble(syntheticDirectory);
    final retainedResult = _storeFor(
      syntheticDirectory,
      retained,
    ).readRetainedSkinPackage(recoveryRoot: Directory(''), expected: _handle());

    _expectRefusedAtBoundary(retainedResult, retained);
    expect(retained.typeQueries, isEmpty);

    final prepared = directoryDouble(syntheticDirectory);
    final preparedResult = _storeFor(
      syntheticDirectory,
      prepared,
    ).readPreparedRetainedRecovery(recoveryRoot: Directory(''));

    _expectPreparedRefusedAtBoundary(preparedResult, prepared);
    expect(prepared.typeQueries, isEmpty);
  });

  test('root contract refuses drive-relative parent spellings', () {
    for (final spelling in ['C:..', r'C:\..', r'C:\.\..', r'C:..\..']) {
      final fileSystem = directoryDouble('C:');

      final result = _storeFor('C:', fileSystem).readRetainedSkinPackage(
        recoveryRoot: Directory(spelling),
        expected: _handle(),
      );

      expect(
        _packageReasonOf(result),
        NewOwnerRetainedSkinPackageRejection.recoveryRootUnavailable,
        reason:
            'the drive-relative parent spelling "$spelling" was not '
            'refused at the boundary',
      );
      expect(fileSystem.typeQueries, isEmpty, reason: spelling);
    }
  }, skip: windowsOnly);

  test('root contract preserves a drive spelling without a parent', () {
    const boundary = r'C:\owned\plain';
    final fileSystem = directoryDouble(boundary);

    final result = _storeFor(boundary, fileSystem).readRetainedSkinPackage(
      recoveryRoot: Directory('$boundary\\'),
      expected: _handle(),
    );

    expect(
      _packageReasonOf(result),
      NewOwnerRetainedSkinPackageRejection.slotAbsent,
    );
    expect(fileSystem.typeQueries.first, boundary);
  }, skip: windowsOnly);

  test('root contract refuses a store path hiding a parent behind a drive '
      'prefix', () {
    const boundary = r'C:\owned\plain';
    final fileSystem = directoryDouble(boundary);

    final result = NewOwnerResetJournalFileStore(
      File('C:..\\$newOwnerResetJournalFileName'),
      operations: fileSystem,
    ).readPreparedRetainedRecovery(recoveryRoot: Directory(boundary));

    expect(
      _preparedReasonOf(result),
      NewOwnerPreparedRetentionRejection.journalSlotMismatch,
    );
    expect(
      fileSystem.childQueries,
      isEmpty,
      reason: 'the ambiguous store spelling reached a child operation',
    );
  }, skip: windowsOnly);

  test('root contract refuses raw parent components before any lookup', () {
    for (final spelling in [
      '$syntheticDirectory/../link',
      '$syntheticDirectory/./../plain',
      '../synthetic/owned/plain',
      '/synthetic/owned/..',
      '$syntheticLink/../plain/',
    ]) {
      final fileSystem = directoryDouble(syntheticDirectory);

      final result = _storeFor(syntheticDirectory, fileSystem)
          .readRetainedSkinPackage(
            recoveryRoot: Directory(spelling),
            expected: _handle(),
          );

      expect(
        _packageReasonOf(result),
        NewOwnerRetainedSkinPackageRejection.recoveryRootUnavailable,
        reason: 'the raw parent spelling "$spelling" was not refused',
      );
      expect(fileSystem.typeQueries, isEmpty, reason: spelling);
      expect(fileSystem.childQueries, isEmpty, reason: spelling);
    }
  });

  test(
    'root contract keeps prepared child paths in the validated spelling',
    () {
      final fileSystem = directoryDouble(syntheticDirectory);

      final result = _storeFor(syntheticDirectory, fileSystem)
          .readPreparedRetainedRecovery(
            recoveryRoot: Directory('$syntheticDirectory/./'),
          );

      expect(
        _preparedReasonOf(result),
        NewOwnerPreparedRetentionRejection.envelopeAbsent,
      );
      expect(fileSystem.typeQueries.first, syntheticDirectory);
      expect(fileSystem.foreignSpellings, isEmpty);
      expect(fileSystem.childQueries, isNotEmpty);
      expect(
        fileSystem.childQueries.where((query) => query != syntheticDirectory),
        everyElement(startsWith('$syntheticDirectory/')),
      );
    },
  );
}
