import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/plugins/plugin_compatibility.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:reaprime/src/plugins/plugin_package.dart';
import 'package:reaprime/src/plugins/plugin_replacement.dart';
import 'package:reaprime/src/plugins/plugin_source.dart';
import 'package:reaprime/src/plugins/plugin_version.dart';
import 'package:reaprime/src/services/github_credentials.dart';
import 'package:reaprime/src/services/github_rate_limit.dart';
import 'package:reaprime/src/util/github_archive.dart';
import 'package:reaprime/src/util/remote_error.dart';
import 'package:reaprime/src/util/remote_update_exception.dart';
import 'package:reaprime/src/util/remote_update_report.dart';
import 'package:reaprime/src/webui_support/webui_zip_support.dart';

export 'package:reaprime/src/plugins/plugin_source.dart'
    show bundledPluginRepos;

class PluginApprovalRequiredException implements Exception {
  final String message;
  PluginApprovalRequiredException(this.message);

  @override
  String toString() => message;
}

class PluginInstallDeclinedException implements Exception {
  final String pluginId;
  PluginInstallDeclinedException(this.pluginId);

  @override
  String toString() => 'Installation of $pluginId was declined';
}

typedef ExtensionManagementApproval = Future<bool> Function(
  PluginManifest candidate,
);

final _releaseTagPattern = RegExp(r'^v?\d+\.\d+\.\d+$');

typedef _PluginUpdateOutcome = ({
  RemoteUpdateStatus status,
  Map<String, dynamic>? details,
});

class PluginSourceService {
  static const metadataFileName = pluginSourceMetadataFileName;

  final PluginLoaderService _loader;
  final Map<String, String> _canonicalBundledRepos;

  final GithubRateLimit _rateLimit;
  final GithubCredentialProvider? credentials;
  final GitHubReleaseCache _releaseCache;
  final _log = Logger('PluginSourceService');
  final ValueNotifier<Future<void>?> _updateCheck = ValueNotifier(null);
  Future<RemoteUpdateReport>? _updateCheckReport;

  PluginSourceService(
    this._loader, {
    GithubRateLimit? rateLimit,
    GitHubReleaseCache? releaseCache,
    Map<String, String>? canonicalBundledRepos,
    this.credentials,
  }) : _rateLimit = rateLimit ?? GithubRateLimit(),
       _releaseCache = releaseCache ?? GitHubReleaseCache(),
       _canonicalBundledRepos = canonicalBundledRepos ?? bundledPluginRepos;

  ValueListenable<Future<void>?> get updateCheck => _updateCheck;

  PluginSource? sourceFor(String pluginId) {
    try {
      final file = File(
        '${_loader.getPluginDirectory(pluginId)}/$metadataFileName',
      );
      if (!file.existsSync()) return null;
      return PluginSource.fromJson(
        jsonDecode(file.readAsStringSync()) as Map<String, dynamic>,
      );
    } catch (e) {
      _log.fine('No readable source metadata for $pluginId: $e');
      return null;
    }
  }

  void _writeSource(String pluginId, PluginSource source) {
    File('${_loader.getPluginDirectory(pluginId)}/$metadataFileName')
        .writeAsStringSync(jsonEncode(source.toJson()));
  }

  /// Records [change] of [pluginId]'s provenance under the plugin's mutation
  /// lock, unless an install, source write or removal replaced [read], the
  /// record the change was worked out from.
  Future<void> _updateSource(
    String pluginId,
    PluginSource read,
    PluginSource Function(PluginSource current) change, {
    PluginPendingUpdate? requirePending,
  }) => _loader.withPluginMutationLock(
    pluginId,
    () async => _updateSourceLocked(
      pluginId,
      read,
      change,
      requirePending: requirePending,
    ),
  );

  /// [_updateSource] for a caller already holding the mutation lock.
  void _updateSourceLocked(
    String pluginId,
    PluginSource read,
    PluginSource Function(PluginSource current) change, {
    PluginPendingUpdate? requirePending,
  }) {
    final current = sourceFor(pluginId);
    if (current == null || !current.sameInstallAs(read)) {
      _log.info('Provenance of $pluginId changed meanwhile; not recording');
      return;
    }
    if (requirePending != null) {
      final pending = current.pendingUpdate;
      if (pending == null || !pending.sameReviewAs(requirePending)) {
        _log.info(
          'Pending update of $pluginId changed meanwhile; not recording',
        );
        return;
      }
    }
    _writeSource(pluginId, change(current));
  }

  Future<PluginManifest> installFromGitHubRelease(
    String repo, {
    String? assetName,
    bool includePrerelease = false,
    ExtensionManagementApproval? approveExtensionManagement,
    PluginReplacementApprover? approveReplacement,
  }) async {
    final release = await fetchLatestGitHubRelease(
      repo,
      includePrerelease: includePrerelease,
      rateLimit: _rateLimit,
      cache: _releaseCache,
      credentials: credentials,
    );
    final asset = _selectReleaseAsset(release, assetName);
    final bytes = await downloadGitHubArchive(asset.downloadUrl);

    return _withStaging((staging) async {
      _extractArchive(bytes, staging);
      final package = resolvePluginPackage(
        staging,
        hostVersion: _loader.hostVersion,
      );
      _requireTagMatchesManifest(release.tag, package.manifest.version);

      final now = DateTime.now();
      return _install(
        package,
        PluginSource(
          kind: PluginSourceKind.githubRelease,
          repo: repo,
          releaseTag: release.tag,
          assetName: assetName,
          includePrerelease: includePrerelease,
          installedAt: now,
          lastChecked: now,
        ),
        approveExtensionManagement: approveExtensionManagement,
        approveReplacement: approveReplacement,
      );
    });
  }

  Future<PluginManifest> installFromGitHubBranch(
    String repo, {
    String branch = 'main',
    ExtensionManagementApproval? approveExtensionManagement,
    PluginReplacementApprover? approveReplacement,
  }) async {
    final commit = await fetchGitHubBranchCommit(
      repo,
      branch,
      rateLimit: _rateLimit,
      credentials: credentials,
    );
    final bytes = await downloadGitHubArchive(
      gitHubCommitArchiveUrl(repo, commit),
    );

    return _withStaging((staging) async {
      _extractArchive(bytes, staging);
      final package = resolvePluginPackage(
        staging,
        hostVersion: _loader.hostVersion,
      );

      final now = DateTime.now();
      return _install(
        package,
        PluginSource(
          kind: PluginSourceKind.githubBranch,
          repo: repo,
          branch: branch,
          commit: commit,
          installedAt: now,
          lastChecked: now,
        ),
        approveExtensionManagement: approveExtensionManagement,
        approveReplacement: approveReplacement,
      );
    });
  }

  Future<PluginManifest> installFromZip(
    String zipPath, {
    ExtensionManagementApproval? approveExtensionManagement,
    PluginReplacementApprover? approveReplacement,
  }) async {
    final bytes = await File(zipPath).readAsBytes();
    return _withStaging((staging) async {
      _extractArchive(bytes, staging);
      final package = resolvePluginPackage(
        staging,
        hostVersion: _loader.hostVersion,
      );
      return _install(
        package,
        PluginSource(
          kind: PluginSourceKind.localZip,
          installedAt: DateTime.now(),
        ),
        approveExtensionManagement: approveExtensionManagement,
        approveReplacement: approveReplacement,
      );
    });
  }

  Future<PluginManifest> installFromFolder(
    String folderPath, {
    ExtensionManagementApproval? approveExtensionManagement,
    PluginReplacementApprover? approveReplacement,
  }) async {
    final package = resolvePluginPackage(
      Directory(folderPath),
      hostVersion: _loader.hostVersion,
    );
    return _install(
      package,
      PluginSource(
        kind: PluginSourceKind.localFolder,
        installedAt: DateTime.now(),
      ),
      approveExtensionManagement: approveExtensionManagement,
      approveReplacement: approveReplacement,
    );
  }

  Future<PluginManifest> _install(
    PluginPackage package,
    PluginSource source, {
    ExtensionManagementApproval? approveExtensionManagement,
    PluginReplacementApprover? approveReplacement,
    PluginSource? replacing,
    void Function(PluginSource? installedSource)? verifyInstalledSource,
  }) async {
    final candidate = package.manifest;
    final installed = _loader.getPluginManifest(candidate.id);
    final addsExtensionManagement =
        candidate.permissions.contains(PluginPermissions.manageExtensions) &&
        installed?.permissions.contains(PluginPermissions.manageExtensions) !=
            true;
    if (addsExtensionManagement &&
        approveExtensionManagement != null &&
        !await approveExtensionManagement(candidate)) {
      throw PluginInstallDeclinedException(candidate.id);
    }
    return _loader.installPluginPackage(
      package.root,
      source: source,
      replacing: replacing,
      approveReplacement: approveReplacement,
      verifyInstalledSource: verifyInstalledSource,
    );
  }

  /// Gives a bundled plugin the provenance of the repo it is published from,
  /// so it takes part in update checks like any other release-backed plugin.
  ///
  /// Seeds a plugin that has no metadata yet - a fresh install, or an existing
  /// one from before source tracking - and keeps the recorded tag in step with
  /// the installed manifest version when the bundled copy has moved. Metadata
  /// pointing somewhere else is left alone.
  void seedBundledSources() {
    for (final entry in bundledPluginRepos.entries) {
      final pluginId = entry.key;
      final repo = entry.value;
      final manifest = _loader.getPluginManifest(pluginId);
      if (manifest == null) continue;

      final existing = sourceFor(pluginId);
      final tag = 'v${manifest.version}';

      if (existing == null) {
        _writeSource(
          pluginId,
          PluginSource(
            kind: PluginSourceKind.githubRelease,
            repo: repo,
            releaseTag: tag,
            installedAt: DateTime.now(),
          ),
        );
        _log.info('Seeded bundled plugin source: $pluginId from $repo');
        continue;
      }

      final isBundledSource =
          existing.kind == PluginSourceKind.githubRelease &&
          existing.repo == repo;
      if (!isBundledSource) continue;

      final recordedVersion = _releaseTagVersion(existing.releaseTag);
      if (recordedVersion == manifest.version) continue;

      final advanced =
          recordedVersion != null &&
          comparePluginVersions(manifest.version, recordedVersion) > 0;
      if (!advanced) {
        _writeSource(pluginId, existing.copyWith(releaseTag: tag));
        _log.info('Realigned bundled plugin source: $pluginId at $tag');
        continue;
      }

      final pending = existing.pendingUpdate;
      final pendingSatisfied =
          pending != null &&
          comparePluginVersions(manifest.version, pending.version) >= 0;
      final incompatible = existing.incompatibleUpdate;
      final incompatibleSatisfied =
          incompatible != null &&
          (incompatible.version != null
              ? comparePluginVersions(
                      manifest.version,
                      incompatible.version!,
                    ) >=
                    0
              : _releaseTagVersion(incompatible.releaseTag) ==
                    manifest.version);
      _writeSource(
        pluginId,
        existing.copyWith(
          releaseTag: tag,
          clearPendingUpdate: pendingSatisfied,
          clearIncompatibleUpdate: incompatibleSatisfied,
        ),
      );
      _log.info('Realigned bundled plugin source: $pluginId at $tag');
    }
  }

  Future<void> updateAllPlugins({bool automatic = false}) async {
    final report = await checkForPluginUpdates(automatic: automatic);
    if (report.hasFailures) {
      throw RemoteUpdateException(
        attemptedCount: report.results.length,
        failures: report.failures,
      );
    }
  }

  Future<RemoteUpdateReport> checkForPluginUpdates({bool automatic = false}) {
    final existing = _updateCheckReport;
    if (existing != null) return existing;
    final report = _runPluginUpdates(automatic).whenComplete(() {
      _updateCheckReport = null;
      _updateCheck.value = null;
    });
    _updateCheckReport = report;
    _updateCheck.value = report.then<void>((_) {}).catchError((Object _) {});
    return report;
  }

  Future<RemoteUpdateReport> _runPluginUpdates(bool automatic) async {
    _log.info('Starting update check for managed plugins');
    seedBundledSources();
    final results = <RemoteUpdateItemResult>[];

    for (final manifest in _loader.availablePlugins) {
      final source = sourceFor(manifest.id);
      if (source == null || !source.kind.isManaged) continue;
      if (automatic && source.kind == PluginSourceKind.githubBranch) continue;

      try {
        final outcome = await _updatePlugin(manifest, source);
        results.add(
          RemoteUpdateItemResult(
            item: manifest.id,
            status: outcome.status,
            details: outcome.details,
          ),
        );
      } catch (e, st) {
        _log.warning('Failed to update plugin "${manifest.id}"', e, st);
        results.add(
          RemoteUpdateItemResult(
            item: manifest.id,
            status: RemoteUpdateStatus.failed,
            error: e,
          ),
        );
        try {
          await _updateSource(
            manifest.id,
            source,
            (current) => current.copyWith(
              lastChecked: DateTime.now(),
              lastError: remoteErrorMessage(e, action: 'update the plugin'),
            ),
          );
        } catch (metadataError, metadataStackTrace) {
          _log.warning(
            'Failed to record update error for plugin "${manifest.id}"',
            metadataError,
            metadataStackTrace,
          );
        }
      }
    }

    _log.info('Finished update check for managed plugins');
    return RemoteUpdateReport(results);
  }

  Future<_PluginUpdateOutcome> _updatePlugin(
    PluginManifest installed,
    PluginSource source,
  ) async {
    if (_loader.requiresManualRecovery(installed.id)) {
      throw const PluginManualRecoveryRequiredException();
    }
    final now = DateTime.now();

    if (source.kind == PluginSourceKind.githubRelease) {
      final release = await fetchLatestGitHubRelease(
        source.repo!,
        includePrerelease: source.includePrerelease,
        rateLimit: _rateLimit,
        cache: _releaseCache,
        credentials: credentials,
      );
      if (release.tag == source.releaseTag) {
        await _updateSource(
          installed.id,
          source,
          (current) => current.copyWith(
            lastChecked: now,
            clearLastError: true,
            clearIncompatibleUpdate: true,
          ),
        );
        return _updateOutcome(RemoteUpdateStatus.alreadyCurrent);
      }

      final GitHubAsset asset;
      try {
        asset = _selectReleaseAsset(release, source.assetName);
      } catch (_) {
        await _clearStaleIncompatible(installed.id, source, now);
        rethrow;
      }
      if (_matchesIncompatibleRelease(
        source.incompatibleUpdate,
        pluginId: installed.id,
        hostVersion: _loader.hostVersion,
        releaseTag: release.tag,
        asset: asset,
      )) {
        await _updateSource(
          installed.id,
          source,
          (current) => current.copyWith(
            lastChecked: now,
            clearLastError: true,
            clearPendingUpdate: true,
          ),
        );
        return _incompatibleOutcome(source.incompatibleUpdate!);
      }

      final candidateSource = PluginSource(
        kind: PluginSourceKind.githubRelease,
        repo: source.repo,
        releaseTag: release.tag,
        assetName: source.assetName,
        includePrerelease: source.includePrerelease,
        installedAt: now,
        lastChecked: now,
      );
      try {
        final bytes = await downloadGitHubArchive(asset.downloadUrl);
        return await _withStaging((staging) async {
          _extractArchive(bytes, staging);
          final package = resolvePluginPackage(
            staging,
            hostVersion: _loader.hostVersion,
          );
          _requireSamePlugin(installed, package);
          _requireTagMatchesManifest(release.tag, package.manifest.version);

          return _updateOutcome(
            await _applyUnattendedUpdate(
              source,
              package,
              candidateSource,
              asset: asset,
              now: now,
            ),
          );
        });
      } on PluginIncompatibleException catch (e) {
        try {
          _requireIncompatibleCandidateValid(
            installed,
            e,
            releaseTag: release.tag,
          );
        } on PluginPackageException {
          await _clearStaleIncompatible(installed.id, source, now);
          rethrow;
        }
        return _handleIncompatibleUpdate(
          installed,
          source,
          e,
          releaseTag: release.tag,
          asset: asset,
          now: now,
        );
      } catch (_) {
        await _clearStaleIncompatible(installed.id, source, now);
        rethrow;
      }
    }

    final branch = source.branch ?? 'main';
    final commit = await fetchGitHubBranchCommit(
      source.repo!,
      branch,
      rateLimit: _rateLimit,
      credentials: credentials,
    );
    if (commit == source.commit) {
      await _updateSource(
        installed.id,
        source,
        (current) => current.copyWith(
          lastChecked: now,
          clearLastError: true,
          clearIncompatibleUpdate: true,
        ),
      );
      return _updateOutcome(RemoteUpdateStatus.alreadyCurrent);
    }
    if (_matchesIncompatibleBranch(
      source.incompatibleUpdate,
      pluginId: installed.id,
      hostVersion: _loader.hostVersion,
      commit: commit,
    )) {
      await _updateSource(
        installed.id,
        source,
        (current) => current.copyWith(
          lastChecked: now,
          clearLastError: true,
          clearPendingUpdate: true,
        ),
      );
      return _incompatibleOutcome(source.incompatibleUpdate!);
    }

    final candidateSource = PluginSource(
      kind: PluginSourceKind.githubBranch,
      repo: source.repo,
      branch: branch,
      commit: commit,
      installedAt: now,
      lastChecked: now,
    );
    try {
      final bytes = await downloadGitHubArchive(
        gitHubCommitArchiveUrl(source.repo!, commit),
      );
      return await _withStaging((staging) async {
        _extractArchive(bytes, staging);
        final package = resolvePluginPackage(
          staging,
          hostVersion: _loader.hostVersion,
        );
        _requireSamePlugin(installed, package);

        return _updateOutcome(
          await _applyUnattendedUpdate(
            source,
            package,
            candidateSource,
            now: now,
          ),
        );
      });
    } on PluginIncompatibleException catch (e) {
      try {
        _requireIncompatibleCandidateValid(installed, e);
      } on PluginPackageException {
        await _clearStaleIncompatible(installed.id, source, now);
        rethrow;
      }
      return _handleIncompatibleUpdate(
        installed,
        source,
        e,
        commit: commit,
        now: now,
      );
    } catch (_) {
      await _clearStaleIncompatible(installed.id, source, now);
      rethrow;
    }
  }

  _PluginUpdateOutcome _updateOutcome(RemoteUpdateStatus status) =>
      (status: status, details: null);

  _PluginUpdateOutcome _incompatibleOutcome(PluginIncompatibleUpdate update) =>
      (
        status: RemoteUpdateStatus.incompatible,
        details: {
          'minDecaidVersion': update.minDecaidVersion,
          'hostVersion': update.hostVersion,
          'message': pluginIncompatibilityMessage(
            minDecaidVersion: update.minDecaidVersion,
            hostVersion: update.hostVersion,
          ),
        },
      );

  void _requireIncompatibleCandidateValid(
    PluginManifest installed,
    PluginIncompatibleException error, {
    String? releaseTag,
  }) {
    if (error.pluginId != null && error.pluginId != installed.id) {
      throw PluginPackageException(
        'Update for ${installed.id} carries plugin "${error.pluginId}"',
      );
    }
    if (releaseTag == null) return;
    _requireTagMatchesManifest(releaseTag, error.pluginVersion ?? '');
  }

  Future<void> _clearStaleIncompatible(
    String pluginId,
    PluginSource source,
    DateTime now,
  ) async {
    if (source.incompatibleUpdate == null) return;
    await _updateSource(
      pluginId,
      source,
      (current) =>
          current.copyWith(lastChecked: now, clearIncompatibleUpdate: true),
    );
  }

  Future<_PluginUpdateOutcome> _handleIncompatibleUpdate(
    PluginManifest installed,
    PluginSource source,
    PluginIncompatibleException error, {
    required DateTime now,
    String? releaseTag,
    String? commit,
    GitHubAsset? asset,
  }) async {
    final incompatible = PluginIncompatibleUpdate(
      pluginId: installed.id,
      version: error.pluginVersion,
      releaseTag: releaseTag,
      commit: commit,
      assetName: asset?.name,
      assetId: asset?.id,
      assetDigest: asset?.digest,
      assetUpdatedAt: asset?.updatedAt,
      minDecaidVersion: error.minDecaidVersion,
      hostVersion: _loader.hostVersion,
      detectedAt: now,
    );
    await _updateSource(
      installed.id,
      source,
      (current) => current.copyWith(
        lastChecked: now,
        clearLastError: true,
        clearPendingUpdate: true,
        incompatibleUpdate: incompatible,
      ),
    );
    _log.warning(
      'Update for ${installed.id} requires Decaid '
      '${error.minDecaidVersion} or later; keeping '
      '${installed.version} on ${_loader.hostVersion}',
    );
    return _incompatibleOutcome(incompatible);
  }

  bool _matchesIncompatibleRelease(
    PluginIncompatibleUpdate? blocked, {
    required String pluginId,
    required String hostVersion,
    required String releaseTag,
    required GitHubAsset asset,
  }) {
    if (blocked == null) return false;
    if (blocked.pluginId != pluginId) return false;
    if (blocked.hostVersion != hostVersion) return false;
    if (blocked.releaseTag != releaseTag || blocked.commit != null) {
      return false;
    }
    return _assetMatchesStoredIdentity(
      storedName: blocked.assetName,
      storedId: blocked.assetId,
      storedDigest: blocked.assetDigest,
      storedUpdatedAt: blocked.assetUpdatedAt,
      asset: asset,
    );
  }

  bool _matchesIncompatibleBranch(
    PluginIncompatibleUpdate? blocked, {
    required String pluginId,
    required String hostVersion,
    required String commit,
  }) {
    if (blocked == null) return false;
    return blocked.pluginId == pluginId &&
        blocked.hostVersion == hostVersion &&
        blocked.commit == commit &&
        blocked.releaseTag == null;
  }

  bool _assetMatchesStoredIdentity({
    required String? storedName,
    required int? storedId,
    required String? storedDigest,
    required DateTime? storedUpdatedAt,
    required GitHubAsset asset,
  }) =>
      storedName == asset.name &&
      storedId == asset.id &&
      storedDigest == asset.digest &&
      storedUpdatedAt == asset.updatedAt;

  Future<RemoteUpdateStatus> _applyUnattendedUpdate(
    PluginSource source,
    PluginPackage package,
    PluginSource candidateSource, {
    GitHubAsset? asset,
    required DateTime now,
  }) async {
    final pluginId = package.manifest.id;
    try {
      await _install(
        package,
        candidateSource,
        replacing: source,
        approveReplacement: (replacement) =>
            _approveUnattendedReplacement(pluginId, source, replacement),
      );
      return RemoteUpdateStatus.updated;
    } on PluginReplacementApprovalRequiredException catch (e) {
      final replacement = e.replacement;
      final target = candidateSource.releaseTag ?? candidateSource.commit;
      _log.info(
        'Update of $pluginId to $target needs approval (added permissions: '
        '${replacement.addedPermissions.join(', ')}; secure settings handed '
        'over: ${replacement.handsOverSecureSettings})',
      );
      await _updateSource(
        pluginId,
        source,
        (current) => current.copyWith(
          lastChecked: now,
          clearLastError: true,
          clearIncompatibleUpdate: true,
          pendingUpdate: PluginPendingUpdate(
            version: package.manifest.version,
            releaseTag: candidateSource.releaseTag,
            commit: candidateSource.commit,
            assetName: asset?.name,
            assetId: asset?.id,
            assetDigest: asset?.digest,
            assetUpdatedAt: asset?.updatedAt,
            stagedDigest: pluginPackageContentDigest(package.root),
            addedPermissions: replacement.addedPermissions,
            handsOverSecureSettings: replacement.handsOverSecureSettings,
            detectedAt: now,
          ),
        ),
      );
      return RemoteUpdateStatus.pendingApproval;
    }
  }

  Future<PluginReplacementDecision?> _approveUnattendedReplacement(
    String pluginId,
    PluginSource source,
    PluginReplacement replacement,
  ) async {
    if (replacement.handsOverSecureSettings) return null;
    final added = replacement.addedPermissions;
    if (!await _mayAutoApproveAddedPermissions(pluginId, source, added)) {
      return null;
    }
    return PluginReplacementDecision(approvedPermissions: added.toSet());
  }

  Future<PluginManifest> approvePendingUpdate(
    String pluginId, {
    bool? keepSecureSettings,
    void Function(List<String>)? onSecureSettingsCleared,
    ({PluginSource? source})? authorization,
  }) async {
    final source = sourceFor(pluginId);
    final pending = source?.pendingUpdate;
    final installed = _loader.getPluginManifest(pluginId);
    if (_loader.requiresManualRecovery(pluginId)) {
      throw const PluginManualRecoveryRequiredException();
    }
    if (authorization != null &&
        !_matchesAuthorizedSource(authorization.source, source)) {
      throw PluginApprovalRequiredException(
        'Update of $pluginId changed since it was approved; approve again',
      );
    }
    if (source == null || pending == null || installed == null) {
      throw PluginApprovalRequiredException(
        'Plugin $pluginId has no update awaiting approval',
      );
    }
    // Runs inside the loader's mutation lock, after it checked that [source]
    // is still the installed provenance.
    PluginReplacementDecision approval(PluginReplacement replacement) {
      final handsOver = replacement.handsOverSecureSettings;
      if (handsOver != pending.handsOverSecureSettings) {
        _updateSourceLocked(pluginId, source, (current) {
          final currentPending = current.pendingUpdate!;
          return current.copyWith(
            pendingUpdate: PluginPendingUpdate(
              version: currentPending.version,
              releaseTag: currentPending.releaseTag,
              commit: currentPending.commit,
              assetName: currentPending.assetName,
              assetId: currentPending.assetId,
              assetDigest: currentPending.assetDigest,
              assetUpdatedAt: currentPending.assetUpdatedAt,
              stagedDigest: currentPending.stagedDigest,
              addedPermissions: currentPending.addedPermissions,
              handsOverSecureSettings: handsOver,
              detectedAt: currentPending.detectedAt,
            ),
          );
        }, requirePending: pending);
      }
      return PluginReplacementDecision(
        approvedPermissions: pending.addedPermissions.toSet(),
        keepSecureSettings: keepSecureSettings,
        onSecureSettingsCleared: onSecureSettingsCleared,
      );
    }

    void verifyPending(PluginSource? currentSource) {
      final currentPending = currentSource?.pendingUpdate;
      if (currentPending == null || !currentPending.sameReviewAs(pending)) {
        throw PluginApprovalRequiredException(
          'Update of $pluginId changed since it was approved; approve again',
        );
      }
    }

    if (source.kind == PluginSourceKind.githubRelease) {
      final tag = pending.releaseTag;
      if (tag == null) {
        throw PluginApprovalRequiredException(
          'Approved update of $pluginId records no release tag',
        );
      }

      final release = await fetchGitHubReleaseByTag(
        source.repo!,
        tag,
        rateLimit: _rateLimit,
        cache: _releaseCache,
        credentials: credentials,
      );
      final asset = _selectReleaseAsset(release, source.assetName);
      final assetChanged = !_assetMatchesStoredIdentity(
        storedName: pending.assetName,
        storedId: pending.assetId,
        storedDigest: pending.assetDigest,
        storedUpdatedAt: pending.assetUpdatedAt,
        asset: asset,
      );
      final bytes = await downloadGitHubArchive(asset.downloadUrl);

      return _withStaging((staging) async {
        _extractArchive(bytes, staging);
        final PluginPackage package;
        try {
          package = resolvePluginPackage(
            staging,
            hostVersion: _loader.hostVersion,
          );
        } on PluginIncompatibleException catch (e) {
          await _recordIncompatibleApprovalFailure(
            pluginId,
            source,
            pending,
            e,
            releaseTag: release.tag,
            asset: asset,
          );
          rethrow;
        }
        _requireSamePlugin(installed, package);
        _requireTagMatchesManifest(release.tag, package.manifest.version);
        await _requireApprovedCandidate(
          installed,
          source,
          pending,
          package,
          releaseTag: release.tag,
          asset: asset,
          assetChanged: assetChanged,
        );

        final now = DateTime.now();
        return _install(
          package,
          PluginSource(
            kind: PluginSourceKind.githubRelease,
            repo: source.repo,
            releaseTag: release.tag,
            assetName: source.assetName,
            includePrerelease: source.includePrerelease,
            installedAt: now,
            lastChecked: now,
          ),
          replacing: source,
          approveReplacement: approval,
          verifyInstalledSource: verifyPending,
        );
      });
    }

    validateGitHubBranch(source.branch ?? 'main');
    final commit = pending.commit;
    if (commit == null) {
      throw PluginApprovalRequiredException(
        'Approved update of $pluginId records no commit',
      );
    }

    final bytes = await downloadGitHubArchive(
      gitHubCommitArchiveUrl(source.repo!, commit),
    );

    return _withStaging((staging) async {
      _extractArchive(bytes, staging);
      final PluginPackage package;
      try {
        package = resolvePluginPackage(
          staging,
          hostVersion: _loader.hostVersion,
        );
      } on PluginIncompatibleException catch (e) {
        await _recordIncompatibleApprovalFailure(
          pluginId,
          source,
          pending,
          e,
          commit: commit,
        );
        rethrow;
      }
      _requireSamePlugin(installed, package);
      await _requireApprovedCandidate(
        installed,
        source,
        pending,
        package,
        commit: commit,
      );

      final now = DateTime.now();
      return _install(
        package,
        PluginSource(
          kind: PluginSourceKind.githubBranch,
          repo: source.repo,
          branch: source.branch ?? 'main',
          commit: commit,
          installedAt: now,
          lastChecked: now,
        ),
        replacing: source,
        approveReplacement: approval,
        verifyInstalledSource: verifyPending,
      );
    });
  }

  bool _matchesAuthorizedSource(PluginSource? expected, PluginSource? current) {
    if (expected == null || current == null) {
      return expected == null && current == null;
    }
    if (!current.sameInstallAs(expected)) return false;
    final expectedPending = expected.pendingUpdate;
    final currentPending = current.pendingUpdate;
    if (expectedPending == null || currentPending == null) {
      return expectedPending == null && currentPending == null;
    }
    return currentPending.sameReviewAs(expectedPending);
  }

  Future<void> _recordIncompatibleApprovalFailure(
    String pluginId,
    PluginSource source,
    PluginPendingUpdate pending,
    PluginIncompatibleException error, {
    String? releaseTag,
    String? commit,
    GitHubAsset? asset,
  }) async {
    final now = DateTime.now();
    if (error.pluginId != null && error.pluginId != pluginId) {
      await _updateSource(
        pluginId,
        source,
        (current) =>
            current.copyWith(lastChecked: now, clearPendingUpdate: true),
        requirePending: pending,
      );
      throw PluginPackageException(
        'Approved update for $pluginId carries plugin "${error.pluginId}"',
      );
    }
    if (releaseTag != null) {
      _requireTagMatchesManifest(releaseTag, error.pluginVersion ?? '');
    }
    await _updateSource(
      pluginId,
      source,
      (current) => current.copyWith(
        lastChecked: now,
        clearLastError: true,
        clearPendingUpdate: true,
        incompatibleUpdate: PluginIncompatibleUpdate(
          pluginId: pluginId,
          version: error.pluginVersion ?? pending.version,
          releaseTag: releaseTag ?? pending.releaseTag,
          commit: commit ?? pending.commit,
          assetName: asset?.name,
          assetId: asset?.id,
          assetDigest: asset?.digest,
          assetUpdatedAt: asset?.updatedAt,
          minDecaidVersion: error.minDecaidVersion,
          hostVersion: _loader.hostVersion,
          detectedAt: now,
        ),
      ),
      requirePending: pending,
    );
  }

  /// Rejects a candidate that is not the one whose permission delta the user
  /// approved, and records the candidate as the new pending update so the
  /// fresh delta is what gets reviewed next.
  Future<void> _requireApprovedCandidate(
    PluginManifest installed,
    PluginSource source,
    PluginPendingUpdate approved,
    PluginPackage package, {
    String? releaseTag,
    String? commit,
    GitHubAsset? asset,
    bool assetChanged = false,
  }) async {
    final added = addedPluginPermissions(installed, package.manifest);
    final unapproved = added
        .where((p) => !approved.addedPermissions.contains(p))
        .toList();
    final stagedDigest = pluginPackageContentDigest(package.root);
    if (package.manifest.version == approved.version && unapproved.isEmpty) {
      if (!approved.bindsCandidate) return;
      if (!assetChanged && approved.stagedDigest == stagedDigest) return;
    }

    final now = DateTime.now();
    await _updateSource(
      installed.id,
      source,
      (current) => current.copyWith(
        lastChecked: now,
        clearIncompatibleUpdate: true,
        pendingUpdate: PluginPendingUpdate(
          version: package.manifest.version,
          releaseTag: releaseTag,
          commit: commit,
          assetName: asset?.name,
          assetId: asset?.id,
          assetDigest: asset?.digest,
          assetUpdatedAt: asset?.updatedAt,
          stagedDigest: stagedDigest,
          addedPermissions: added,
          handsOverSecureSettings: approved.handsOverSecureSettings,
          detectedAt: now,
        ),
      ),
      requirePending: approved,
    );
    final message = package.manifest.version == approved.version
        ? 'Update of ${installed.id} changed since it was approved; '
              'approve again'
        : 'Update of ${installed.id} changed since it was approved '
              '(${approved.version} -> ${package.manifest.version}); '
              'approve again';
    throw PluginApprovalRequiredException(message);
  }

  void _requireSamePlugin(PluginManifest installed, PluginPackage package) {
    if (package.manifest.id == installed.id) return;
    throw PluginPackageException(
      'Update for ${installed.id} carries plugin "${package.manifest.id}"',
    );
  }

  Future<bool> _mayAutoApproveAddedPermissions(
    String pluginId,
    PluginSource source,
    List<String> added,
  ) async {
    if (added.isEmpty) return true;
    if (!_comesFromCanonicalBundledRepository(pluginId, source)) return false;
    final bundledPermissions = await _bundledPermissions(pluginId);
    if (bundledPermissions == null) return false;
    return added.every(bundledPermissions.contains);
  }

  bool _comesFromCanonicalBundledRepository(
    String pluginId,
    PluginSource source,
  ) {
    if (source.kind != PluginSourceKind.githubRelease) return false;
    final canonical = _canonicalBundledRepos[pluginId];
    if (canonical == null) return false;
    final repo = source.repo?.toLowerCase();
    if (repo == null) return false;
    return repo == canonical.toLowerCase();
  }

  Future<Set<String>?> _bundledPermissions(String pluginId) async {
    final AssetManifest assetManifest;
    try {
      assetManifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    } catch (e) {
      _log.fine('Unable to read bundled plugin asset manifest: $e');
      return null;
    }

    for (final asset in assetManifest.listAssets()) {
      if (!asset.startsWith('assets/plugins/') ||
          !asset.endsWith('/manifest.json')) {
        continue;
      }
      try {
        final decoded = jsonDecode(await rootBundle.loadString(asset));
        if (decoded is! Map<String, dynamic>) continue;
        if (decoded['id'] != pluginId) continue;
        final header = readPluginManifestHeader(decoded);
        final compatibility = evaluatePluginCompatibility(
          minDecaidVersion: header.minDecaidVersion,
          hostVersion: _loader.hostVersion,
          pluginId: header.id,
        );
        if (!compatibility.compatible) continue;
        final manifest = PluginManifest.fromJson(decoded);
        return manifest.permissions.map((p) => p.wireName).toSet();
      } catch (e) {
        _log.fine('Unable to read bundled plugin manifest $asset: $e');
      }
    }
    return null;
  }

  GitHubAsset _selectReleaseAsset(GitHubRelease release, String? assetName) {
    if (assetName != null) {
      final match = release.assets.where((a) => a.name == assetName);
      if (match.isEmpty) {
        throw PluginPackageException(
          'Release ${release.tag} has no asset named "$assetName"',
        );
      }
      return match.first;
    }

    final zips = release.zipAssets;
    if (zips.isEmpty) {
      throw PluginPackageException(
        'Release ${release.tag} has no .zip asset to install',
      );
    }
    if (zips.length > 1) {
      throw PluginPackageException(
        'Release ${release.tag} has ${zips.length} .zip assets '
        '(${zips.map((a) => a.name).join(', ')}); name the one to install',
      );
    }
    return zips.single;
  }

  String? _releaseTagVersion(String? tag) {
    if (tag == null || !_releaseTagPattern.hasMatch(tag)) return null;
    return tag.startsWith('v') ? tag.substring(1) : tag;
  }

  void _requireTagMatchesManifest(String tag, String manifestVersion) {
    if (!_releaseTagPattern.hasMatch(tag)) {
      throw PluginPackageException('Release tag "$tag" is not X.Y.Z or vX.Y.Z');
    }
    final normalized = _releaseTagVersion(tag);
    if (normalized != manifestVersion) {
      throw PluginPackageException(
        'Release tag "$tag" does not match manifest version '
        '"$manifestVersion"',
      );
    }
  }

  void _extractArchive(List<int> bytes, Directory destination) {
    final archive = ZipDecoder().decodeBytes(bytes);
    extractArchiveToDirectory(
      archive,
      destination,
      sanitize: Platform.isWindows,
      log: _log,
    );
  }

  Future<T> _withStaging<T>(Future<T> Function(Directory staging) body) async {
    final staging = await Directory.systemTemp.createTemp('decaid_plugin_');
    try {
      return await body(staging);
    } finally {
      if (staging.existsSync()) {
        try {
          staging.deleteSync(recursive: true);
        } catch (e) {
          _log.warning('Failed to clean plugin staging ${staging.path}', e);
        }
      }
    }
  }
}
