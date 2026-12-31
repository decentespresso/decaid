import 'dart:io';

import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:saf_stream/saf_stream.dart';
import 'package:saf_util/saf_util.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:reaprime/src/account/account_page.dart';
import 'package:reaprime/src/plugins/plugin_compatibility.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';
import 'package:reaprime/src/plugins/plugin_replacement.dart';
import 'package:reaprime/src/plugins/plugin_source.dart';
import 'package:reaprime/src/plugins/plugin_source_service.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart';
import 'package:reaprime/src/services/security_scoped_file.dart';
import 'package:reaprime/src/widgets/page_action_menu.dart';
import 'package:reaprime/src/widgets/remote_error_snack_bar.dart';
import 'package:reaprime/src/util/user_facing_exception.dart';

const _maxPluginSafDepth = 32;
const _maxPluginSafEntries = 10000;

dynamic parseValue(String value, String type) {
  if (type == 'number') {
    return num.tryParse(value);
  }
  if (type == 'boolean') {
    return switch (value.trim().toLowerCase()) {
      'true' => true,
      'false' => false,
      _ => null,
    };
  }
  return value;
}

class _SecureDraft {
  _SecureDraft({required this.originalIsSet, this.type});

  final bool originalIsSet;
  final String? type;
  String text = '';
  bool clearRequested = false;
}

class _PluginSafCopyState {
  final visitedDirectoryUris = <String>{};
  int entriesSeen = 0;
}

Future<void> copyPluginDirectoryFromSaf(
  String sourceUri,
  Directory destination,
) => _copyPluginDirectoryFromSaf(
  sourceUri,
  destination,
  0,
  _PluginSafCopyState(),
);

Future<void> _copyPluginDirectoryFromSaf(
  String sourceUri,
  Directory destination,
  int depth,
  _PluginSafCopyState state,
) async {
  if (depth > _maxPluginSafDepth) {
    throw const FormatException('Plugin directory exceeds maximum depth');
  }
  if (!state.visitedDirectoryUris.add(sourceUri)) {
    throw FormatException('Plugin contains repeated directory URI: $sourceUri');
  }

  final entries = await SafUtil().list(sourceUri);
  state.entriesSeen += entries.length;
  if (state.entriesSeen > _maxPluginSafEntries) {
    throw const FormatException('Plugin contains too many entries');
  }

  await destination.create(recursive: true);
  for (final entry in entries) {
    if (entry.name == '.' ||
        entry.name == '..' ||
        entry.name.contains('/') ||
        entry.name.contains(r'\')) {
      throw FormatException('Invalid plugin entry name: ${entry.name}');
    }
    final destinationPath = '${destination.path}/${entry.name}';
    if (entry.isDir) {
      await _copyPluginDirectoryFromSaf(
        entry.uri,
        Directory(destinationPath),
        depth + 1,
        state,
      );
    } else {
      await SafStream().copyToLocalFile(entry.uri, destinationPath);
    }
  }
}

class PluginsSettingsView extends StatefulWidget {
  const PluginsSettingsView({
    super.key,
    required this.pluginLoaderService,
    this.pluginSourceService,
    this.decentAccountService,
    this.allowInstall = true,
  });

  static const routeName = '/plugins';

  final PluginLoaderService pluginLoaderService;
  final PluginSourceService? pluginSourceService;
  final DecentAccountService? decentAccountService;
  final bool allowInstall;

  @override
  State<PluginsSettingsView> createState() => _PluginsSettingsViewState();
}

class _PluginsSettingsViewState extends State<PluginsSettingsView> {
  List<PluginManifest> _plugins = [];
  List<PluginBlockedHeader> _blockedPlugins = [];
  Map<String, PluginBlockedBundleUpdate> _blockedBundleUpdates = {};
  Map<String, PluginSource> _sources = {};
  bool _isLoading = true;
  String? _loadError;
  bool _isInstalling = false;
  bool _isCheckingUpdates = false;
  final _repoController = TextEditingController();
  final _detailController = TextEditingController();

  late final PluginSourceService _sourceService =
      widget.pluginSourceService ??
      PluginSourceService(widget.pluginLoaderService);

  @override
  void initState() {
    super.initState();
    _loadPlugins();
  }

  @override
  void dispose() {
    _repoController.dispose();
    _detailController.dispose();
    super.dispose();
  }

  Future<void> _loadPlugins() async {
    if (!mounted) return;

    setState(() {
      _isLoading = true;
      _loadError = null;
    });

    try {
      await widget.pluginLoaderService.initialize();
      if (!mounted) return;

      final plugins = widget.pluginLoaderService.availablePlugins;
      final blockedPlugins = _readBlockedPlugins();
      final blockedBundleUpdates = _readBlockedBundleUpdates();
      _sourceService.seedBundledSources();
      final sources = <String, PluginSource>{};
      for (final plugin in plugins) {
        final source = _sourceService.sourceFor(plugin.id);
        if (source != null) sources[plugin.id] = source;
      }

      setState(() {
        _plugins = plugins;
        _blockedPlugins = blockedPlugins;
        _blockedBundleUpdates = blockedBundleUpdates;
        _sources = sources;
        _isLoading = false;
      });
    } catch (error, stackTrace) {
      Logger('PluginsSettingsView')
          .warning('Failed to initialize plugins', error, stackTrace);
      if (!mounted) return;
      setState(() {
        _loadError = error.toString();
        _isLoading = false;
      });
    }
  }

  List<PluginBlockedHeader> _readBlockedPlugins() =>
      widget.pluginLoaderService.blockedPlugins;

  Map<String, PluginBlockedBundleUpdate> _readBlockedBundleUpdates() => {
    for (final update in widget.pluginLoaderService.blockedBundleUpdates)
      update.pluginId: update,
  };

  String get _hostVersion => widget.pluginLoaderService.hostVersion;

  void _refreshPlugins() {
    _loadPlugins();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(context.l10n.plugins),
        actions: [
          PageActionMenu(
            tooltip: context.l10n.pluginActions,
            checkingLabel: context.l10n.checkingForPluginUpdates,
            enabled: !_isLoading && !_isInstalling,
            onCheckForUpdates: _loadError == null
                ? () => _checkForPluginUpdates(context)
                : null,
            updateCheck: _sourceService.updateCheck,
            onUpdatesChecked: _refreshPlugins,
            installLabel: context.l10n.installPlugin,
            showInstall: widget.allowInstall,
            includeFolder: true,
            onInstall: _loadError == null
                ? (action) => _handleInstallAction(context, action)
                : null,
            leadingAction: MenuItemButton(
              leadingIcon: const Icon(LucideIcons.refreshCw),
              onPressed: _isLoading ? null : _refreshPlugins,
              child: Text(context.l10n.refreshPlugins),
            ),
          ),
        ],
      ),
      body: _buildPluginList(),
    );
  }

  Widget _buildPluginList() {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_loadError != null) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 12,
          children: [
            const Icon(Icons.error_outline, size: 48),
            Text(
              context.l10n.pluginsUnavailable,
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
            ),
            Text(_loadError!, textAlign: TextAlign.center),
            ShadButton(
              onPressed: _refreshPlugins,
              child: Text(context.l10n.retry),
            ),
          ],
        ),
      );
    }

    if (_plugins.isEmpty && _blockedPlugins.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(LucideIcons.puzzle, size: 64),
            const SizedBox(height: 16),
            Text(
              context.l10n.noPluginsInstalled,
              style: TextStyle(fontSize: 18),
            ),
          ],
        ),
      );
    }

    final total = _plugins.length + _blockedPlugins.length;
    return SafeArea(
      child: ListView.builder(
        padding: const EdgeInsets.all(16),
        itemCount: total,
        itemBuilder: (context, index) {
          if (index < _plugins.length) {
            final plugin = _plugins[index];
            final isLoaded = widget.pluginLoaderService.isPluginLoaded(
              plugin.id,
            );
            return _buildPluginCard(context, plugin, isLoaded);
          }
          return _buildBlockedPluginCard(
            context,
            _blockedPlugins[index - _plugins.length],
          );
        },
      ),
    );
  }

  Widget _buildBlockedPluginCard(
    BuildContext context,
    PluginBlockedHeader plugin,
  ) {
    final errorColor = Theme.of(context).colorScheme.error;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        plugin.name,
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        'v${plugin.version}',
                        style: TextStyle(color: Colors.grey[600]),
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<String>(
                  icon: const Icon(LucideIcons.ellipsisVertical),
                  onSelected: (value) {
                    if (value == 'remove') {
                      _confirmRemovePlugin(context, plugin.id);
                    }
                  },
                  itemBuilder: (context) => [
                    PopupMenuItem<String>(
                      value: 'remove',
                      child: Text(
                        context.l10n.remove2,
                        style: TextStyle(color: Colors.red),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.warning_amber_rounded, color: errorColor, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    plugin.message,
                    style: TextStyle(color: errorColor),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPluginCard(
    BuildContext context,
    PluginManifest plugin,
    bool isLoaded,
  ) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        plugin.name,
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        context.l10n.byV(plugin.author, plugin.version),
                        style: TextStyle(color: Colors.grey[600]),
                      ),
                      Text(
                        context.l10n.message(plugin.description),
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                    ],
                  ),
                ),
                Row(
                  children: [
                    Icon(
                      isLoaded ? LucideIcons.check : LucideIcons.circle,
                      color: isLoaded ? Colors.green : Colors.grey,
                      size: 24,
                    ),
                    const SizedBox(width: 8),
                    PopupMenuButton<String>(
                      icon: Icon(LucideIcons.ellipsisVertical),
                      onSelected: (value) =>
                          _handlePluginAction(context, value, plugin.id),
                      itemBuilder: (context) => [
                        PopupMenuItem<String>(
                          value: isLoaded ? 'unload' : 'load',
                          child: Text(
                            isLoaded ? context.l10n.unload : context.l10n.load,
                          ),
                        ),
                        PopupMenuItem<String>(
                          value: 'settings',
                          child: Text(context.l10n.settings),
                        ),
                        PopupMenuItem<String>(
                          value: 'reload',
                          child: Text(context.l10n.reload),
                        ),
                        PopupMenuItem<String>(
                          value: 'remove',
                          child: Text(
                            context.l10n.remove2,
                            style: TextStyle(color: Colors.red),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (plugin.permissions.isNotEmpty)
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.l10n.permissions2,
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: plugin.permissions
                        .map(
                          (permission) => Chip(
                            label: Text(permission.wireName),
                            backgroundColor:
                                permission == PluginPermissions.manageExtensions
                                ? Theme.of(context).colorScheme.errorContainer
                                : Theme.of(context).colorScheme.tertiary,
                            labelStyle: Theme.of(context).textTheme.labelSmall,
                          ),
                        )
                        .toList(),
                  ),
                  if (plugin.permissions.contains(
                    PluginPermissions.manageExtensions,
                  ))
                    const ExtensionManagementWarning(),
                ],
              ),
            _buildSourceLine(context, plugin),
            _buildPendingUpdate(context, plugin),
            _buildIncompatibleUpdate(context, plugin),
            _buildBlockedBundleUpdate(context, plugin),
            const SizedBox(height: 8),
            FutureBuilder<bool>(
              future: widget.pluginLoaderService.shouldAutoLoad(plugin.id),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const SizedBox.shrink();
                }
                final shouldAutoLoad = snapshot.data ?? false;
                return Row(
                  children: [
                    ShadSwitch(
                      value: shouldAutoLoad,
                      onChanged: (value) async {
                        try {
                          await widget.pluginLoaderService.setPluginAutoLoad(
                            plugin.id,
                            value,
                          );
                          if (context.mounted == false) {
                            return;
                          }
                          _showSnackBar(
                            context,
                            value
                                ? context.l10n.pluginWillAutoLoadOnStartup
                                : context.l10n.pluginWillNotAutoLoadOnStartup,
                          );
                          setState(() {});
                        } catch (e, st) {
                          Logger('PluginsSettingsView')
                              .warning('Failed to set auto-load', e, st);
                          if (mounted) {
                            _showSnackBar(
                              context,
                              context.l10n.failedToSetAutoLoad(e),
                              isError: true,
                            );
                          }
                        }
                      },
                    ),
                    const SizedBox(width: 8),
                    Text(context.l10n.autoLoadOnStartup),
                  ],
                );
              },
            ),
            if (plugin.permissions.contains(PluginPermissions.api))
              _buildMachineControlSwitch(context, plugin),
          ],
        ),
      ),
    );
  }

  Widget _buildMachineControlSwitch(
    BuildContext context,
    PluginManifest plugin,
  ) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          ShadSwitch(
            value: widget.pluginLoaderService.machineControlGranted(plugin.id),
            onChanged: (value) async {
              try {
                await widget.pluginLoaderService.setMachineControlGrant(
                  plugin.id,
                  value,
                );
                if (!context.mounted) return;
                _showSnackBar(
                  context,
                  value
                      ? context.l10n.mayNowControlTheMachine(plugin.name)
                      : context.l10n.canNoLongerControlTheMachine(plugin.name),
                );
                setState(() {});
              } catch (e, st) {
                Logger('PluginsSettingsView')
                    .warning('Failed to change machine control', e, st);
                if (context.mounted) {
                  _showSnackBar(
                    context,
                    context.l10n.failedToChangeMachineControl(e),
                    isError: true,
                  );
                }
              }
            },
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(context.l10n.allowMachineControlStartStopShotsChange),
          ),
        ],
      ),
    );
  }

  Future<void> _handlePluginAction(
    BuildContext context,
    String action,
    String pluginId,
  ) async {
    final logger = Logger('PluginsSettingsView');
    try {
      switch (action) {
        case 'load':
          await widget.pluginLoaderService.loadPlugin(pluginId);
          if (context.mounted) {
            _showSnackBar(context, context.l10n.pluginLoadedSuccessfully);
          }
          _refreshPlugins();
          break;
        case 'unload':
          await widget.pluginLoaderService.unloadPlugin(pluginId);
          if (context.mounted) {
            _showSnackBar(context, context.l10n.pluginUnloaded);
          }
          _refreshPlugins();
          break;
        case 'reload':
          await widget.pluginLoaderService.reloadPlugin(pluginId);
          if (context.mounted) {
            _showSnackBar(context, context.l10n.pluginReloaded);
          }
          _refreshPlugins();
          break;
        case 'settings':
          await _showPluginSettings(context, pluginId);
          break;
        case 'remove':
          await _confirmRemovePlugin(context, pluginId);
          break;
      }
    } catch (e, st) {
      logger.warning('Failed to $action plugin $pluginId', e, st);
      if (context.mounted) {
        _showSnackBar(
          context,
          context.l10n.failedToPlugin(context.l10n.message(action), e),
          isError: true,
        );
      }
    }
  }

  Future<void> _copyDirectoryRecursively(
    Directory source,
    Directory destination,
  ) async {
    if (!destination.existsSync()) {
      destination.createSync(recursive: true);
    }

    final entries = source.listSync(recursive: false);

    for (final entry in entries) {
      final newPath = '${destination.path}/${entry.path.split('/').last}';

      if (entry is File) {
        await entry.copy(newPath);
      } else if (entry is Directory) {
        final newDir = Directory(newPath);
        await _copyDirectoryRecursively(entry, newDir);
      }
    }
  }

  Widget _buildSourceLine(BuildContext context, PluginManifest plugin) {
    final source = _sources[plugin.id];
    if (source == null) return const SizedBox.shrink();

    final description = switch (source.kind) {
      PluginSourceKind.githubRelease => context.l10n.githubRelease3(
        source.repo ?? '--',
        source.releaseTag ?? '--',
      ),
      PluginSourceKind.githubBranch => context.l10n.githubBranch3(
        source.repo ?? '--',
        source.branch ?? '--',
        _shortCommit(source.commit),
      ),
      PluginSourceKind.localZip => context.l10n.localZipSnapshot,
      PluginSourceKind.localFolder => context.l10n.localFolderSnapshot,
      PluginSourceKind.localSource => context.l10n.localSourceWrite,
    };

    final checked = source.lastChecked;
    final suffix = source.kind.isManaged && checked != null
        ? context.l10n.checked(checked.toLocal())
        : '';

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$description$suffix',
            style: Theme.of(context).textTheme.labelSmall,
          ),
          if (source.lastError != null)
            Text(
              context.l10n.lastUpdateFailed(
                context.l10n.message(source.lastError!),
              ),
              style: Theme.of(context).textTheme.labelSmall
                  ?.copyWith(color: Colors.red),
            ),
        ],
      ),
    );
  }

  String _shortCommit(String? commit) {
    if (commit == null || commit.isEmpty) return 'unknown';
    return commit.length > 7 ? commit.substring(0, 7) : commit;
  }

  Widget _buildIncompatibleUpdate(BuildContext context, PluginManifest plugin) {
    final update = _sources[plugin.id]?.incompatibleUpdate;
    if (update == null) return const SizedBox.shrink();
    final hostVersion = _hostVersion;
    if (update.hostVersion != hostVersion) return const SizedBox.shrink();
    final compatibility = evaluatePluginCompatibility(
      minDecaidVersion: update.minDecaidVersion,
      hostVersion: hostVersion,
    );
    if (compatibility.compatible) return const SizedBox.shrink();
    final message = pluginIncompatibilityMessage(
      minDecaidVersion: update.minDecaidVersion,
      hostVersion: hostVersion,
    );
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Text(
        context.l10n.updateToIsUnavailable(
          update.version ?? context.l10n.aNewerVersion,
          context.l10n.message(message),
        ),
        style: Theme.of(context).textTheme.labelMedium
            ?.copyWith(color: Theme.of(context).colorScheme.error),
      ),
    );
  }

  Widget _buildBlockedBundleUpdate(
    BuildContext context,
    PluginManifest plugin,
  ) {
    final update = _blockedBundleUpdates[plugin.id];
    if (update == null) return const SizedBox.shrink();
    if (update.hostVersion != _hostVersion) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Text(
        context.l10n.bundledUpdateToIsUnavailable(
          update.bundledVersion,
          context.l10n.message(update.message),
        ),
        style: Theme.of(context).textTheme.labelMedium
            ?.copyWith(color: Theme.of(context).colorScheme.error),
      ),
    );
  }

  Widget _buildPendingUpdate(BuildContext context, PluginManifest plugin) {
    final pending = _sources[plugin.id]?.pendingUpdate;
    if (pending == null) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              context.l10n.updateToNeedsApproval(
                pending.version,
                _pendingReasons(pending),
              ),
              style: Theme.of(context).textTheme.labelMedium,
            ),
          ),
          const SizedBox(width: 8),
          ShadButton.outline(
            onPressed: () => _approvePendingUpdate(context, plugin, pending),
            child: Text(context.l10n.review),
          ),
        ],
      ),
    );
  }

  String _pendingReasons(PluginPendingUpdate pending) => [
    if (pending.addedPermissions.isNotEmpty)
      context.l10n.addsPermissions(pending.addedPermissions.join(', ')),
    if (pending.handsOverSecureSettings) context.l10n.pluginHoldsSecrets,
  ].join('; ');

  Future<void> _approvePendingUpdate(
    BuildContext context,
    PluginManifest plugin,
    PluginPendingUpdate pending,
  ) async {
    final keepSecureSettings = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.updateTo(plugin.name, pending.version)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (pending.addedPermissions.isNotEmpty) ...[
              Text(context.l10n.thisUpdateRequestsNewPermissions),
              const SizedBox(height: 8),
              ...pending.addedPermissions.map((p) => Text('• $p')),
            ],
            if (pending.addedPermissions.contains(
              PluginPermissions.manageExtensions.wireName,
            ))
              const ExtensionManagementWarning(),
            if (pending.handsOverSecureSettings)
              const _SecureSettingsChoiceNote(),
            const SizedBox(height: 12),
            Text(
              context.l10n.currentPermissions(
                plugin.permissions.map((p) => p.wireName).join(', '),
              ),
              style: Theme.of(context).textTheme.labelSmall,
            ),
          ],
        ),
        actions: _replacementActions(
          context,
          approve: context.l10n.approveAndUpdate,
          choosesSecureSettings: pending.handsOverSecureSettings,
        ),
      ),
    );

    if (keepSecureSettings == null || !mounted || !context.mounted) return;

    await _runInstall(
      context,
      (removed) => _installReviewedUpdate(
        plugin.id,
        pending,
        removed: removed,
        keepSecureSettings: pending.handsOverSecureSettings
            ? keepSecureSettings
            : null,
      ),
      successMessage: context.l10n.pluginUpdated,
      action: 'update the plugin',
      retry: () async {
        if (!mounted || !context.mounted) return;
        final current = _sourceService.sourceFor(plugin.id)?.pendingUpdate;
        final installed = widget.pluginLoaderService.getPluginManifest(
          plugin.id,
        );
        if (!mounted ||
            !context.mounted ||
            current == null ||
            installed == null) {
          return;
        }
        await _approvePendingUpdate(context, installed, current);
      },
    );
  }

  Future<void> _checkForPluginUpdates(BuildContext context) async {
    if (!mounted || !context.mounted || _isCheckingUpdates) return;
    _isCheckingUpdates = true;
    ScaffoldMessenger.of(context).clearSnackBars();
    try {
      await _sourceService.updateAllPlugins();
      if (context.mounted) {
        _showSnackBar(context, context.l10n.pluginUpdateCheckDone);
      }
    } catch (e, st) {
      Logger('PluginsSettingsView')
          .warning('Plugin update check failed', e, st);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          remoteErrorSnackBar(
            e,
            action: 'check for plugin updates',
            onRetry: () => _checkForPluginUpdates(context),
          ),
        );
      }
    } finally {
      _isCheckingUpdates = false;
    }
  }

  Future<PluginManifest> _installReviewedUpdate(
    String pluginId,
    PluginPendingUpdate reviewed, {
    required bool? keepSecureSettings,
    required List<String> removed,
  }) {
    final current = _sourceService.sourceFor(pluginId)?.pendingUpdate;
    if (current == null || !current.sameReviewAs(reviewed)) {
      throw PluginApprovalRequiredException(
        'The update changed. Review its permissions again.',
      );
    }
    return _sourceService.approvePendingUpdate(
      pluginId,
      keepSecureSettings: keepSecureSettings,
      onSecureSettingsCleared: removed.addAll,
    );
  }

  Future<void> _handleInstallAction(BuildContext context, String action) async {
    switch (action) {
      case 'github-release':
        await _installFromGitHub(context, release: true);
      case 'github-branch':
        await _installFromGitHub(context, release: false);
      case 'zip':
        await _installFromZip(context);
      case 'folder':
        await _installPlugin(context);
    }
  }

  Future<void> _installFromGitHub(
    BuildContext context, {
    required bool release,
  }) async {
    _repoController.clear();
    _detailController.text = release ? '' : 'main';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          release
              ? context.l10n.installFromGithubRelease
              : context.l10n.installFromGithubBranch,
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _repoController,
              autofocus: true,
              decoration: InputDecoration(
                labelText: context.l10n.repository,
                hintText: 'owner/repo',
              ),
            ),
            TextField(
              controller: _detailController,
              decoration: InputDecoration(
                labelText: release
                    ? context.l10n.assetNameOptional
                    : context.l10n.branch,
                hintText: release ? 'plugin.zip' : 'main',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.l10n.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.l10n.install),
          ),
        ],
      ),
    );

    if (!mounted || !context.mounted) return;
    final repo = _repoController.text.trim();
    final detail = _detailController.text.trim();
    if (confirmed != true || repo.isEmpty) return;
    if (!context.mounted) return;

    await _runInstall(
      context,
      (removed) => release
          ? _sourceService.installFromGitHubRelease(
              repo,
              assetName: detail.isEmpty ? null : detail,
              approveExtensionManagement: (candidate) =>
                  _approveExtensionManagement(context, candidate),
              approveReplacement: (replacement) =>
                  _approveReplacement(context, replacement, removed),
            )
          : _sourceService.installFromGitHubBranch(
              repo,
              branch: detail.isEmpty ? 'main' : detail,
              approveExtensionManagement: (candidate) =>
                  _approveExtensionManagement(context, candidate),
              approveReplacement: (replacement) =>
                  _approveReplacement(context, replacement, removed),
            ),
      successMessage: context.l10n.pluginInstalled,
    );
  }

  Future<void> _installFromZip(BuildContext context) async {
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['zip'],
    );
    final path = picked?.files.firstOrNull?.path;
    if (path == null || !mounted || !context.mounted) return;

    await _runInstall(
      context,
      (removed) => _sourceService.installFromZip(
        path,
        approveExtensionManagement: (candidate) =>
            _approveExtensionManagement(context, candidate),
        approveReplacement: (replacement) =>
            _approveReplacement(context, replacement, removed),
      ),
      successMessage: context.l10n.pluginInstalled,
    );
  }

  Future<void> _runInstall(
    BuildContext context,
    Future<PluginManifest> Function(List<String>) install, {
    required String successMessage,
    String action = 'install the plugin',
    Future<void> Function()? retry,
  }) async {
    if (!mounted || !context.mounted || _isInstalling) return;
    setState(() => _isInstalling = true);
    ScaffoldMessenger.of(context).clearSnackBars();
    try {
      final removed = <String>[];
      final manifest = await install(removed);
      if (context.mounted) {
        _showInstallResult(
          context,
          '$successMessage: ${manifest.name}',
          removed,
        );
      }
    } on PluginInstallDeclinedException {
      return;
    } catch (e, st) {
      Logger('PluginsSettingsView')
          .warning('Plugin installation failed', e, st);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          remoteErrorSnackBar(
            e is PluginApprovalRequiredException
                ? UserFacingFormatException(e.message)
                : e,
            action: action,
            onRetry: e is PluginManualRecoveryRequiredException
                ? null
                : () {
                    if (!mounted || !context.mounted) return;
                    if (retry != null) {
                      retry();
                    } else {
                      _runInstall(
                        context,
                        install,
                        successMessage: successMessage,
                        action: action,
                      );
                    }
                  },
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isInstalling = false);
        _refreshPlugins();
      }
    }
  }

  Future<void> _installPlugin(BuildContext context) async {
    final logger = Logger('PluginsSettingsView');
    Directory? tempDir;
    try {
      tempDir = await Directory.systemTemp.createTemp();
      if (Platform.isAndroid) {
        final selected = await SafUtil().pickDirectory(
          writePermission: false,
          persistablePermission: false,
        );
        if (selected == null) return;
        if (!selected.name.endsWith('.reaplugin')) {
          throw const UserFacingFormatException(
            'Select a folder ending in .reaplugin.',
          );
        }
        await copyPluginDirectoryFromSaf(selected.uri, tempDir);
      } else {
        final selected = await FilePicker.getDirectoryPath();
        if (selected == null) return;
        if (!selected.endsWith('.reaplugin')) {
          throw const UserFacingFormatException(
            'Select a folder ending in .reaplugin.',
          );
        }
        if (Platform.isIOS) {
          final accessed = await SecurityScopedFileService.startAccessing(
            selected,
          );
          if (!accessed) {
            logger.warning(
              'iOS denied read access to picked folder: $selected',
            );
            throw const UserFacingFormatException(
              'Access to the selected folder was denied. Select it again and allow file access.',
            );
          }
        }
        try {
          await _copyDirectoryRecursively(Directory(selected), tempDir);
        } finally {
          if (Platform.isIOS) {
            await SecurityScopedFileService.stopAccessing(selected);
          }
        }
      }

      final removed = <String>[];
      await _sourceService.installFromFolder(
        tempDir.path,
        approveExtensionManagement: (candidate) =>
            _approveExtensionManagement(context, candidate),
        approveReplacement: (replacement) =>
            _approveReplacement(context, replacement, removed),
      );

      if (context.mounted) {
        _showInstallResult(
          context,
          context.l10n.pluginInstalledSuccessfully,
          removed,
        );
      }
      _refreshPlugins();
    } on PluginInstallDeclinedException {
      return;
    } catch (e, st) {
      logger.warning('Failed to install plugin', e, st);
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(remoteErrorSnackBar(e, action: 'install the plugin'));
      }
    } finally {
      try {
        if (await tempDir?.exists() ?? false) {
          await tempDir!.delete(recursive: true);
        }
      } catch (e, st) {
        logger.warning('Failed to clean up plugin staging directory', e, st);
      }
    }
  }

  Future<bool> _approveExtensionManagement(
    BuildContext context,
    PluginManifest candidate,
  ) async {
    if (!mounted || !context.mounted) return false;
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.allowToManagePluginsAndSkins(candidate.name)),
        content: const ExtensionManagementWarning(),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.l10n.cancel),
          ),
          TextButton(
            key: const Key('approve-extension-management'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.l10n.allowAndInstall),
          ),
        ],
      ),
    );
    return approved == true;
  }

  void _showInstallResult(
    BuildContext context,
    String message,
    List<String> removed,
  ) {
    if (removed.isEmpty) {
      _showSnackBar(context, message);
      return;
    }
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(message),
        scrollable: true,
        content: Text(context.l10n.removedSettings(removed.join(', '))),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.l10n.ok),
          ),
        ],
      ),
    );
  }

  Future<PluginReplacementDecision> _approveReplacement(
    BuildContext context,
    PluginReplacement replacement,
    List<String> removed,
  ) async {
    final installed = replacement.installed;
    final candidate = replacement.candidate;
    final added = replacement.addedPermissions;
    final choosesSecureSettings = replacement.handsOverSecureSettings;
    final keepSecureSettings = mounted && context.mounted
        ? await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: Text(
                context.l10n.replaceWith(
                  installed.name,
                  installed.version,
                  candidate.version,
                ),
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (replacement.sourceChanged)
                    Text(context.l10n.thisVersionComesFromADifferentSource),
                  if (added.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(context.l10n.itRequestsNewPermissions),
                    const SizedBox(height: 8),
                    ...added.map((p) => Text('• $p')),
                  ],
                  if (replacement.requiresSettingsReset)
                    Text(context.l10n.theInstalledManifestCannotBeReadRepair)
                  else if (choosesSecureSettings)
                    const _SecureSettingsChoiceNote(),
                ],
              ),
              actions: _replacementActions(
                context,
                approve: replacement.requiresSettingsReset
                    ? context.l10n.replaceAndClearAllSettings
                    : context.l10n.replace,
                choosesSecureSettings:
                    choosesSecureSettings && !replacement.requiresSettingsReset,
              ),
            ),
          )
        : null;
    if (keepSecureSettings == null) {
      throw PluginInstallDeclinedException(candidate.id);
    }
    return PluginReplacementDecision(
      approvedPermissions: added.toSet(),
      clearAllSettings: replacement.requiresSettingsReset,
      onSecureSettingsCleared: removed.addAll,
      keepSecureSettings:
          choosesSecureSettings && !replacement.requiresSettingsReset
          ? keepSecureSettings
          : null,
    );
  }

  List<Widget> _replacementActions(
    BuildContext context, {
    required String approve,
    required bool choosesSecureSettings,
  }) => [
    TextButton(
      onPressed: () => Navigator.of(context).pop(),
      child: Text(context.l10n.cancel),
    ),
    if (choosesSecureSettings) ...[
      TextButton(
        key: const Key('clear-secure-settings'),
        onPressed: () => Navigator.of(context).pop(false),
        child: Text(context.l10n.clearPasswords(approve)),
      ),
      TextButton(
        key: const Key('keep-secure-settings'),
        onPressed: () => Navigator.of(context).pop(true),
        child: Text(context.l10n.keepPasswords(approve)),
      ),
    ] else
      TextButton(
        key: const Key('approve-plugin-replacement'),
        onPressed: () => Navigator.of(context).pop(false),
        child: Text(approve),
      ),
  ];

  Future<void> _confirmRemovePlugin(
    BuildContext context,
    String pluginId,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.removePlugin),
        content: Text(context.l10n.areYouSureYouWantToRemove(pluginId)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              context.l10n.remove2,
              style: TextStyle(color: Colors.red),
            ),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      try {
        await widget.pluginLoaderService.removePlugin(pluginId);
        if (context.mounted) {
          _showSnackBar(context, context.l10n.pluginRemovedSuccessfully);
        }
        _refreshPlugins();
      } catch (e, st) {
        Logger('PluginsSettingsView').warning('Failed to remove plugin', e, st);
        if (context.mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(remoteErrorSnackBar(e, action: 'remove the plugin'));
        }
      }
    }
  }

  Future<void> _showPluginSettings(
    BuildContext context,
    String pluginId,
  ) async {
    final manifest = widget.pluginLoaderService.getPluginManifest(pluginId);
    if (manifest == null) return;

    final settings = await widget.pluginLoaderService.pluginSettings(pluginId);
    final settingsSchema = manifest.settings;

    final usesDecentAccount =
        manifest.permissions.contains(PluginPermissions.proxyDecentApi) ||
        manifest.permissions.contains(PluginPermissions.proxyDecentApiWrite);

    if (settingsSchema.isEmpty && !usesDecentAccount) {
      if (context.mounted) {
        _showSnackBar(
          context,
          context.l10n.thisPluginHasNoConfigurableSettings,
        );
      }
      return;
    }

    final Map<String, dynamic> newSettings = Map.from(settings);
    final enumValuesByKey = <String, List<String>>{
      for (final entry in settingsSchema.entries)
        if (entry.value['type'] == 'enum' &&
            entry.value['secure'] != true &&
            !pluginSettingHint(entry.value, 'hidden'))
          entry.key: parsePluginEnumValues(entry.key, entry.value),
    };
    for (final entry in enumValuesByKey.entries) {
      if (!newSettings.containsKey(entry.key) ||
          entry.value.contains(newSettings[entry.key])) {
        continue;
      }
      final defaultValue = settingsSchema[entry.key]?['default'];
      if (entry.value.contains(defaultValue)) {
        newSettings[entry.key] = defaultValue;
      } else {
        newSettings[entry.key] = null;
      }
    }
    if (context.mounted == false) {
      return;
    }

    final accountStatus = usesDecentAccount
        ? widget.decentAccountService?.verifyStoredCredentialsStatus()
        : null;

    final secureDrafts = <String, _SecureDraft>{
      for (final entry in settingsSchema.entries)
        if (entry.value is Map && entry.value['secure'] == true)
          entry.key: _SecureDraft(
            originalIsSet:
                newSettings[entry.key] is Map &&
                (newSettings[entry.key] as Map)['isSet'] == true,
            type: entry.value['type'] as String?,
          ),
    };
    final invalidJsonKeys = <String>{
      for (final entry in settingsSchema.entries)
        if (!pluginSettingHint(entry.value, 'hidden') &&
            pluginSettingHint(entry.value, 'multiline') &&
            newSettings[entry.key] is String &&
            isInvalidJsonLikeText(newSettings[entry.key] as String))
          entry.key,
    };

    await showDialog<void>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) {
          return AlertDialog(
            constraints: const BoxConstraints(maxWidth: 800),
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(context.l10n.settings2(manifest.name)),
                if (accountStatus != null)
                  _buildDecentAccountStatus(accountStatus),
              ],
            ),
            content: SizedBox(
              width: double.maxFinite,
              child: ListView(
                shrinkWrap: true,
                children: _groupedSettingFields(settingsSchema, (entry) {
                  final key = entry.key;
                  final schema = entry.value;
                  final currentValue = newSettings[key];
                  final defaultValue = schema['default'];
                  final enumValues = enumValuesByKey[key] ?? const <String>[];
                  final selectedEnumValue = enumValues.contains(currentValue)
                      ? currentValue as String
                      : enumValues.contains(defaultValue)
                      ? defaultValue as String
                      : null;
                  final secureDraft = secureDrafts[key];
                  final secureValueIsSet =
                      secureDraft != null &&
                      secureDraft.originalIsSet &&
                      secureDraft.text.isEmpty &&
                      !secureDraft.clearRequested;

                  String getDisplayValue(dynamic value) {
                    if (value == null) return '';
                    if (value is String && enumValues.contains(value)) {
                      return pluginSettingValueLabel(schema, value);
                    }
                    if (value is bool) {
                      return pluginSettingBooleanValueLabel(schema, value) ??
                          (value
                              ? context.l10n.enabled
                              : context.l10n.disabled);
                    }
                    return value.toString();
                  }

                  final booleanValue = currentValue is bool
                      ? currentValue
                      : defaultValue is bool
                      ? defaultValue
                      : false;
                  final booleanLabel = pluginSettingBooleanValueLabel(
                    schema,
                    booleanValue,
                  );
                  final booleanDescription =
                      pluginSettingBooleanValueDescription(
                        schema,
                        booleanValue,
                      );

                  final hasValueDescriptions = enumValues.any(
                    (value) =>
                        pluginSettingValueDescription(schema, value) != null,
                  );

                  return Padding(
                    key: ValueKey('plugin-setting-$key'),
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          context.l10n.message(pluginSettingLabel(key, schema)),
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                          ),
                        ),
                        if (schema['description'] != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Text(
                              context.l10n.message(schema['description']!),
                              style: TextStyle(
                                color: Colors.grey[600],
                                fontSize: 12,
                              ),
                            ),
                          ),
                        const SizedBox(height: 4),
                        if (schema['secure'] == true)
                          ShadInput(
                            placeholder: Text(
                              secureValueIsSet
                                  ? context.l10n.valueSaved
                                  : context.l10n.enterSecureValue,
                            ),
                            initialValue: '',
                            keyboardType: schema['type'] == 'number'
                                ? TextInputType.number
                                : null,
                            onChanged: (value) {
                              setState(() {
                                secureDrafts[key]!.text = value;
                                secureDrafts[key]!.clearRequested = false;
                              });
                            },
                            obscureText: true,
                            autocorrect: false,
                            enableSuggestions: false,
                            enableIMEPersonalizedLearning: false,
                            trailing: secureValueIsSet
                                ? IconButton(
                                    icon: const Icon(
                                      LucideIcons.trash2,
                                      size: 18,
                                    ),
                                    tooltip: context.l10n.clearSavedValue,
                                    onPressed: () {
                                      setState(() {
                                        secureDrafts[key]!.clearRequested =
                                            true;
                                        secureDrafts[key]!.text = '';
                                      });
                                    },
                                  )
                                : null,
                          )
                        else if (schema['type'] == 'boolean')
                          Row(
                            children: [
                              ShadSwitch(
                                value: booleanValue,
                                onChanged: (value) {
                                  setState(() {
                                    newSettings[key] = value;
                                  });
                                },
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      booleanLabel ??
                                          (booleanValue
                                              ? context.l10n.enabled
                                              : context.l10n.disabled),
                                      style: const TextStyle(fontSize: 14),
                                    ),
                                    if (booleanDescription != null)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 2),
                                        child: Text(
                                          booleanDescription,
                                          style: TextStyle(
                                            color: Colors.grey[600],
                                            fontSize: 12,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                          )
                        else if (schema['type'] == 'number')
                          ShadInput(
                            placeholder: Text(context.l10n.enterANumber),
                            initialValue: getDisplayValue(
                              currentValue ?? defaultValue,
                            ),
                            keyboardType: TextInputType.number,
                            onChanged: (value) {
                              final parsedValue = parseValue(value, 'number');
                              if (parsedValue != null) {
                                setState(() {
                                  newSettings[key] = parsedValue;
                                });
                              }
                            },
                          )
                        else if (schema['type'] == 'enum' &&
                            hasValueDescriptions)
                          ShadRadioGroup<String>(
                            initialValue: selectedEnumValue,
                            spacing: 8,
                            onChanged: (value) {
                              if (value != null) {
                                setState(() {
                                  newSettings[key] = value;
                                });
                              }
                            },
                            items: [
                              for (final value in enumValues)
                                ShadRadio<String>(
                                  value: value,
                                  label: Text(
                                    pluginSettingValueLabel(schema, value),
                                  ),
                                  sublabel:
                                      switch (pluginSettingValueDescription(
                                        schema,
                                        value,
                                      )) {
                                        final String description => Text(
                                          description,
                                        ),
                                        null => null,
                                      },
                                ),
                            ],
                          )
                        else if (schema['type'] == 'enum')
                          ShadSelect<String>(
                            initialValue: selectedEnumValue,
                            enabled: enumValues.isNotEmpty,
                            placeholder: Text(context.l10n.selectAValue),
                            selectedOptionBuilder: (context, value) =>
                                Text(pluginSettingValueLabel(schema, value)),
                            onChanged: (value) {
                              if (value != null) {
                                setState(() {
                                  newSettings[key] = value;
                                });
                              }
                            },
                            options: enumValues
                                .map(
                                  (value) => ShadOption<String>(
                                    value: value,
                                    child: Text(
                                      pluginSettingValueLabel(schema, value),
                                    ),
                                  ),
                                )
                                .toList(),
                          )
                        else if (pluginSettingHint(schema, 'multiline'))
                          ShadInput(
                            placeholder: Text(context.l10n.enterValue),
                            initialValue: getDisplayValue(
                              currentValue ?? defaultValue,
                            ),
                            minLines: 3,
                            maxLines: null,
                            keyboardType: TextInputType.multiline,
                            onChanged: (value) {
                              setState(() {
                                newSettings[key] = value;
                                if (isInvalidJsonLikeText(value)) {
                                  invalidJsonKeys.add(key);
                                } else {
                                  invalidJsonKeys.remove(key);
                                }
                              });
                            },
                          )
                        else
                          ShadInput(
                            placeholder: Text(context.l10n.enterValue),
                            initialValue: getDisplayValue(
                              currentValue ?? defaultValue,
                            ),
                            onChanged: (value) {
                              setState(() {
                                newSettings[key] = value;
                              });
                            },
                          ),
                        if (invalidJsonKeys.contains(key))
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              context.l10n.notValidJson,
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        const SizedBox(height: 4),
                        if (defaultValue != null)
                          Text(
                            context.l10n.defaultLabel(
                              getDisplayValue(defaultValue),
                            ),
                            style: TextStyle(
                              color: Colors.grey[500],
                              fontSize: 11,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                      ],
                    ),
                  );
                }),
              ),
            ),
            actions: [
              ShadButton.secondary(
                onPressed: () => Navigator.pop(context),
                child: Text(
                  settingsSchema.isEmpty
                      ? context.l10n.close
                      : context.l10n.cancel,
                ),
              ),
              if (settingsSchema.isNotEmpty)
                ShadButton(
                  onPressed: invalidJsonKeys.isNotEmpty
                      ? null
                      : () async {
                          try {
                            final outgoing = Map<String, dynamic>.from(
                              newSettings,
                            );
                            for (final entry in secureDrafts.entries) {
                              final draft = entry.value;
                              if (draft.clearRequested) {
                                outgoing[entry.key] = null;
                              } else if (draft.text.isEmpty) {
                                outgoing[entry.key] = {
                                  'isSet': draft.originalIsSet,
                                };
                              } else {
                                outgoing[entry.key] =
                                    parseValue(
                                      draft.text,
                                      draft.type ?? 'string',
                                    ) ??
                                    {'isSet': draft.originalIsSet};
                              }
                            }
                            await widget.pluginLoaderService.savePluginSettings(
                              pluginId,
                              outgoing,
                            );
                            if (context.mounted == false) {
                              return;
                            }
                            _showSnackBar(context, context.l10n.settingsSaved);
                            Navigator.pop(context);
                          } catch (e, st) {
                            Logger('PluginsSettingsView')
                                .warning('Failed to save settings', e, st);
                            if (context.mounted) {
                              _showSnackBar(
                                context,
                                context.l10n.failedToSaveSettings(e),
                                isError: true,
                              );
                            }
                          }
                        },
                  child: Text(context.l10n.save),
                ),
            ],
          );
        },
      ),
    );
  }

  List<Widget> _groupedSettingFields(
    Map<String, dynamic> schema,
    Widget Function(MapEntry<String, dynamic> entry) buildField,
  ) {
    final visible = schema.entries.where(
      (entry) => !pluginSettingHint(entry.value, 'hidden'),
    );
    final advanced = visible
        .where((entry) => pluginSettingHint(entry.value, 'advanced'))
        .map(buildField)
        .toList();
    return [
      ...visible
          .where((entry) => !pluginSettingHint(entry.value, 'advanced'))
          .map(buildField),
      if (advanced.isNotEmpty)
        ExpansionTile(
          title: Text(context.l10n.advanced),
          tilePadding: EdgeInsets.zero,
          childrenPadding: EdgeInsets.zero,
          children: advanced,
        ),
    ];
  }

  Widget _buildDecentAccountStatus(Future<DecentAccountStatus> status) {
    return FutureBuilder<DecentAccountStatus>(
      future: status,
      builder: (context, snapshot) {
        final checking = snapshot.connectionState != ConnectionState.done;
        final unavailable =
            snapshot.hasError ||
            snapshot.data == DecentAccountStatus.indeterminate;
        final loggedIn = snapshot.data == DecentAccountStatus.authenticated;
        final label = checking
            ? context.l10n.checkingAccountStatus
            : unavailable
            ? context.l10n.accountStatusUnavailable
            : loggedIn
            ? context.l10n.loggedIn
            : context.l10n.notLoggedIn;

        return Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                context.l10n.decentAccount,
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  if (checking)
                    const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  else
                    Icon(
                      unavailable
                          ? LucideIcons.circleX
                          : loggedIn
                          ? LucideIcons.circleCheck
                          : LucideIcons.circleX,
                      size: 18,
                      color: loggedIn ? Colors.green : Colors.red,
                    ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      label,
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ),
                ],
              ),
              if (!checking && !unavailable && !loggedIn) ...[
                const SizedBox(height: 8),
                ShadButton.outline(
                  onPressed: () =>
                      Navigator.of(context)
                          .popAndPushNamed(AccountPage.routeName),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(LucideIcons.settings, size: 16),
                      SizedBox(width: 6),
                      Text(context.l10n.accountSettings),
                    ],
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  void _showSnackBar(
    BuildContext context,
    String message, {
    bool isError = false,
  }) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? Colors.red : null,
      ),
    );
  }
}

class _SecureSettingsChoiceNote extends StatelessWidget {
  const _SecureSettingsChoiceNote();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(top: 8),
      child: Text(context.l10n.thePluginHoldsStoredPasswordsOrTokens),
    );
  }
}

class ExtensionManagementWarning extends StatelessWidget {
  const ExtensionManagementWarning({super.key});

  static const message =
      'manage.extensions lets this plugin install, replace, configure and '
      'remove plugins and skins on this device, including on instruction '
      'from a remote server, and approve new permissions for any plugin, '
      'itself included. Allow it only for a plugin you trust completely.';

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.error;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.warning_amber_rounded, color: color, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(message, style: TextStyle(color: color)),
          ),
        ],
      ),
    );
  }
}
