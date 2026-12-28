import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/localization/app_localizations.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/services/security_scoped_file.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/skin_feature/skin_view.dart';
import 'package:reaprime/src/webui_support/webui_service.dart';
import 'package:reaprime/src/webui_support/webui_storage.dart';
import 'package:reaprime/src/widgets/page_action_menu.dart';
import 'package:reaprime/src/widgets/remote_error_snack_bar.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:reaprime/src/skin_feature/skin_camera_controls.dart';
import 'package:reaprime/src/skin_feature/skin_camera_platform.dart';
import 'package:url_launcher/url_launcher.dart';

class SkinSelectorPage extends StatefulWidget {
  const SkinSelectorPage({
    super.key,
    required this.settingsController,
    required this.webUIService,
    required this.webUIStorage,
  });

  static const routeName = '/skins';

  final SettingsController settingsController;
  final WebUIService webUIService;
  final WebUIStorage webUIStorage;

  @override
  State<SkinSelectorPage> createState() => _SkinSelectorPageState();
}

class _SkinSelectorPageState extends State<SkinSelectorPage>
    with WidgetsBindingObserver {
  String? _selectedSkinId;
  static const String _liveEditSkinId = '__live_edit__';
  static const String _newCopyTarget = '/install-as-new-copy';
  final TextEditingController _repoController = TextEditingController();
  final TextEditingController _detailController = TextEditingController();
  final Logger _log = Logger('SkinSelector');
  bool _storagePermissionGranted = false;
  bool _isInstalling = false;
  bool _isCheckingUpdates = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _selectedSkinId = widget.webUIStorage.defaultSkin?.id;
    _checkStoragePermission();
  }

  @override
  void dispose() {
    _repoController.dispose();
    _detailController.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkStoragePermission();
    }
  }

  Future<void> _checkStoragePermission() async {
    if (!Platform.isAndroid) return;
    final status = await Permission.manageExternalStorage.status;
    if (mounted && status.isGranted != _storagePermissionGranted) {
      setState(() => _storagePermissionGranted = status.isGranted);
    }
  }

  @override
  Widget build(BuildContext context) {
    final showStorageRow = Platform.isAndroid;

    return Scaffold(
      appBar: AppBar(
        title: Text(context.l10n.webInterface),
        actions: [
          PageActionMenu(
            enabled: !_isInstalling,
            tooltip: context.l10n.skinActions,
            checkingLabel: context.l10n.checkingForSkinUpdates,
            onCheckForUpdates: () => _checkForSkinUpdates(context),
            updateCheck: widget.webUIStorage.updateCheck,
            onUpdatesChecked: () => setState(() {}),
            installLabel: context.l10n.installSkin,
            onInstall: (action) => _handleInstallAction(context, action),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: ShadCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildHeader(),
                const SizedBox(height: 16),
                _buildSkinSelector(),
                if (supportsSkinCamera &&
                    _selectedSkinId != null &&
                    widget.webUIStorage.getSkin(_selectedSkinId!) != null) ...[
                  const SizedBox(height: 12),
                  SkinCameraConsentSetting(skinId: _selectedSkinId!),
                ],
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerLeft,
                  child: _ActionButton(
                    label: Platform.isLinux
                        ? context.l10n.openInBrowser
                        : context.l10n.goToSkin,
                    icon: Platform.isLinux ? Icons.open_in_browser : Icons.web,
                    onPressed: _goToSkin,
                  ),
                ),
                if (showStorageRow) ...[
                  const SizedBox(height: 16),
                  _buildStoragePermissionRow(),
                ],
                const SizedBox(height: 16),
                const Divider(height: 1),
                const SizedBox(height: 12),
                _buildServerFooter(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.web_outlined, size: 20),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                context.l10n.activeSkin,
                style: Theme.of(context).textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 4),
              Text(
                context.l10n.chooseAndManageYourSkins,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurface
                      .withValues(alpha: 0.7),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildServerFooter() {
    final serving = widget.webUIService.isServing;
    final muted = Theme.of(context).colorScheme.onSurface
        .withValues(alpha: 0.7);

    final status = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: serving ? Colors.green : muted,
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            serving
                ? context.l10n.skinServerRunning
                : context.l10n.skinServerStopped,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: muted),
          ),
        ),
      ],
    );

    final actions = <Widget>[];
    if (serving) {
      if (!Platform.isLinux) {
        actions.add(
          _ActionButton.ghost(
            label: context.l10n.openInBrowser2,
            icon: Icons.open_in_browser,
            size: ShadButtonSize.sm,
            foregroundColor: muted,
            onPressed: () async {
              await _openWebUIInBrowser();
            },
          ),
        );
      }
      actions.add(
        _ActionButton.ghost(
          label: context.l10n.stopServer,
          icon: Icons.stop,
          size: ShadButtonSize.sm,
          foregroundColor: ShadTheme.of(context).colorScheme.destructive,
          onPressed: () async {
            await widget.webUIService.stopServing();
            if (mounted) setState(() {});
          },
        ),
      );
    } else {
      actions.add(
        _ActionButton.ghost(
          label: context.l10n.startServer,
          icon: Icons.play_arrow,
          size: ShadButtonSize.sm,
          foregroundColor: muted,
          onPressed: _startSelectedSkin,
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final controls = Wrap(spacing: 8, runSpacing: 8, children: actions);
        if (constraints.maxWidth < 600) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [status, const SizedBox(height: 8), controls],
          );
        }
        return Row(
          children: [
            Expanded(child: status),
            const SizedBox(width: 12),
            controls,
          ],
        );
      },
    );
  }

  Widget _buildSkinSelector() {
    final installedSkins = widget.webUIStorage.installedSkins;

    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          border: Border.all(color: ShadTheme.of(context).colorScheme.border),
          borderRadius: BorderRadius.circular(8),
        ),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            borderRadius: BorderRadius.circular(8),
            isExpanded: true,
            itemHeight: null,
            value: _selectedSkinId,
            onChanged: (value) async {
              if (value == null) return;

              setState(() => _selectedSkinId = value);

              if (value == _liveEditSkinId) {
                await _pickLiveEditFolder(context);
              } else if (widget.webUIService.isServing) {
                await _restartServerWithSkin(value);
              } else {
                await _persistSelectedSkin(value);
              }
            },
            items: [
              ...installedSkins.map((skin) {
                final detail = _installationDetail(
                  context.l10n,
                  skin,
                  installedSkins,
                );
                return DropdownMenuItem(
                  value: skin.id,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        skin.isBundled ? Icons.verified : Icons.folder,
                        size: 16,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: Text(
                                    skin.name,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (skin.version != null) ...[
                                  const SizedBox(width: 6),
                                  Padding(
                                    padding: const EdgeInsets.only(top: 2),
                                    child: Text(
                                      'v${skin.version}',
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            Text(
                              detail,
                              style: Theme.of(context).textTheme.bodySmall,
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                            ),
                          ],
                        ),
                      ),
                      if (!skin.isBundled) ...[
                        const SizedBox(width: 8),
                        SizedBox(
                          width: 24,
                          height: 24,
                          child: IconButton(
                            padding: EdgeInsets.zero,
                            iconSize: 16,
                            tooltip: context.l10n.remove(skin.name),
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () async {
                              Navigator.of(context).pop();
                              await _removeSkin(skin);
                            },
                          ),
                        ),
                      ],
                    ],
                  ),
                );
              }),
              if (Platform.isMacOS ||
                  Platform.isLinux ||
                  Platform.isWindows ||
                  (Platform.isAndroid &&
                      (_storagePermissionGranted ||
                          _selectedSkinId == _liveEditSkinId)))
                DropdownMenuItem(
                  value: _liveEditSkinId,
                  child: Row(
                    children: [
                      Icon(Icons.folder_open, size: 16),
                      SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          context.l10n.liveEditFromFolder,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _persistSelectedSkin(String skinId) async {
    final skin = widget.webUIStorage.getSkin(skinId);
    if (skin == null) {
      if (mounted) {
        setState(() => _selectedSkinId = widget.webUIStorage.defaultSkin?.id);
      }
      return;
    }
    try {
      await widget.webUIStorage.setDefaultSkin(skinId);
      _log.info('Set default skin to: ${skin.id}');
    } catch (e) {
      _log.warning('Failed to set default skin: $e');
      if (mounted) {
        setState(() => _selectedSkinId = widget.webUIStorage.defaultSkin?.id);
        ScaffoldMessenger.of(context).showSnackBar(
          remoteErrorSnackBar(e, action: 'save the selected skin'),
        );
      }
      return;
    }
    if (mounted) setState(() {});
  }

  Future<void> _removeSkin(WebUISkin skin) async {
    final detail = _installationDetail(
      context.l10n,
      skin,
      widget.webUIStorage.installedSkins,
    );
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(dialogContext.l10n.removeSkin),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(dialogContext.l10n.removeThisCannotBeUndone(skin.name)),
            const SizedBox(height: 8),
            Text(detail),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(dialogContext.l10n.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(dialogContext.l10n.remove2),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await widget.webUIStorage.removeSkin(skin.id);

      final selectedRemoved = _selectedSkinId == skin.id;
      final selectedMissing =
          _selectedSkinId != null &&
          _selectedSkinId != _liveEditSkinId &&
          widget.webUIStorage.getSkin(_selectedSkinId!) == null;
      if (selectedRemoved || selectedMissing) {
        final fallback = widget.webUIStorage.defaultSkin;
        if (fallback == null) {
          _selectedSkinId = null;
          if (widget.webUIService.isServing) {
            await widget.webUIService.stopServing();
          }
        } else {
          _selectedSkinId = fallback.id;
          try {
            await widget.webUIStorage.setDefaultSkin(fallback.id);
            _log.info('Set default skin to: ${fallback.id}');
          } catch (e) {
            _log.warning('Failed to persist fallback skin: $e');
          }
          if (widget.webUIService.isServing) {
            try {
              await widget.webUIService.stopServing();
              await widget.webUIService.serveFolderAtPath(fallback.path);
              _log.info(
                'Skin server restarted with fallback skin: ${fallback.id}',
              );
            } catch (e) {
              _log.warning(
                'Failed to restart skin server with fallback skin: $e',
              );
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      context.l10n.skinRemovedButTheSkinServerCould,
                    ),
                  ),
                );
              }
            }
          }
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.l10n.failedToRemoveSkin(e))),
        );
      }
    }

    if (mounted) setState(() {});
  }

  Widget _buildStoragePermissionRow() {
    if (!Platform.isAndroid) {
      return const SizedBox.shrink();
    }

    if (_storagePermissionGranted) {
      return Row(
        children: [
          Icon(Icons.check_circle, color: Colors.green, size: 20),
          const SizedBox(width: 8),
          Text(context.l10n.fullStorageAccessGranted),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.l10n.grantFullStorageAccessToLiveEdit,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        _ActionButton.outline(
          label: context.l10n.grantStorageAccess,
          icon: Icons.folder_open,
          onPressed: () async {
            final result = await Permission.manageExternalStorage.request();
            if (result.isPermanentlyDenied) {
              await openAppSettings();
            }
            await _checkStoragePermission();
          },
        ),
      ],
    );
  }

  Future<void> _saveServedSkin(
    WebUISkin skin, {
    required String servedMessage,
  }) async {
    try {
      await widget.webUIStorage.setDefaultSkin(skin.id);
      _log.info('Set default skin to: ${skin.id}');
    } catch (e) {
      _log.warning('Failed to set default skin: $e');
      if (mounted) {
        final savedDefault = widget.webUIStorage.defaultSkin;
        final savedState = savedDefault == null
            ? context.l10n.noDefaultSkinIsSaved
            : context.l10n.isStillTheSavedDefault(savedDefault.name);
        setState(() => _selectedSkinId = savedDefault?.id);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.l10n.butSavingItAsTheDefaultSkin(
                servedMessage,
                savedState,
              ),
            ),
          ),
        );
      }
      return;
    }
    if (mounted) {
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(servedMessage), backgroundColor: Colors.green),
      );
    }
  }

  Future<void> _restartServerWithSkin(String skinId) async {
    final l10n = context.l10n;
    try {
      final skin = widget.webUIStorage.getSkin(skinId);
      if (skin == null) throw Exception('Selected skin not found');

      _log.info('Restarting WebUI server with skin: ${skin.name}');

      await widget.webUIService.stopServing();
      await widget.webUIService.serveFolderAtPath(skin.path);

      await _saveServedSkin(
        skin,
        servedMessage: l10n.skinServerRestartedWith(skin.name),
      );
    } catch (e) {
      _log.severe('Failed to restart WebUI server', e);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.l10n.failedToRestartSkinServer(e))),
        );
      }
    }
  }

  Future<void> _startSelectedSkin() async {
    final l10n = context.l10n;
    if (_selectedSkinId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.pleaseSelectASkinFirst)),
      );
      return;
    }

    if (_selectedSkinId == _liveEditSkinId) {
      await _pickLiveEditFolder(context);
      return;
    }

    try {
      final skin = widget.webUIStorage.getSkin(_selectedSkinId!);
      if (skin == null) throw Exception('Selected skin not found');

      await widget.webUIService.serveFolderAtPath(skin.path);

      await _saveServedSkin(
        skin,
        servedMessage: l10n.skinServerStartedWith(skin.name),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.l10n.failedToStartSkinServer(e))),
        );
      }
    }
  }

  Future<void> _pickCustomSkinZip(BuildContext context) async {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['zip'],
    );

    if (result == null || result.files.isEmpty) {
      return;
    }

    final filePath = result.files.single.path;
    if (filePath == null) {
      return;
    }

    final previousSkinIds = widget.webUIStorage.installedSkins
        .map((skin) => skin.id)
        .toSet();
    try {
      final skinId = await widget.webUIStorage.installFromPath(filePath);
      final skin = widget.webUIStorage.getSkin(skinId);
      if (skin == null) {
        throw Exception('Installed skin not found: $skinId');
      }
      final isNewCopy =
          previousSkinIds.isNotEmpty && !previousSkinIds.contains(skinId);
      if (!isNewCopy) {
        await widget.webUIService.serveFolderAtPath(skin.path);
        await widget.webUIStorage.setDefaultSkin(skinId);
        if (mounted) setState(() => _selectedSkinId = skinId);
      } else if (mounted) {
        setState(() {});
      }

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: isNewCopy
                ? Text(context.l10n.customSkinInstalled)
                : Row(
                    children: [
                      Expanded(
                        child: Text(context.l10n.customSkinInstalledAndLoaded),
                      ),
                      ShadButton.outline(
                        onPressed: () async {
                          await _openWebUIInBrowser();
                        },
                        child: Text(context.l10n.open),
                      ),
                    ],
                  ),
          ),
        );
      }
    } catch (e, st) {
      _log.warning('Failed to install skin', e, st);
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(remoteErrorSnackBar(e, action: 'install the skin'));
      }
    }
  }

  Future<void> _handleInstallAction(BuildContext context, String action) async {
    switch (action) {
      case 'github-release':
        await _installFromGitHub(context, release: true);
      case 'github-branch':
        await _installFromGitHub(context, release: false);
      case 'zip':
        await _pickCustomSkinZip(context);
    }
  }

  Future<void> _installFromGitHub(
    BuildContext context, {
    required bool release,
  }) async {
    _repoController.clear();
    _detailController.text = release ? '' : 'main';
    final adoptionTargets = widget.webUIStorage.installedSkins
        .where(_isAdoptableLocalSkin)
        .toList();
    String? adoptInstallationId;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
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
                  hintText: release ? 'skin.zip' : 'main',
                ),
              ),
              if (adoptionTargets.isNotEmpty) ...[
                const SizedBox(height: 12),
                InputDecorator(
                  decoration: InputDecoration(
                    labelText: context.l10n.installationTarget,
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      isExpanded: true,
                      value: adoptInstallationId ?? _newCopyTarget,
                      items: [
                        DropdownMenuItem(
                          value: _newCopyTarget,
                          child: Text(context.l10n.installAsANewCopy),
                        ),
                        ...adoptionTargets.map(
                          (skin) => DropdownMenuItem(
                            value: skin.id,
                            child: Text(
                              context.l10n.adopt(skin.name, skin.id),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ],
                      onChanged: (value) => setDialogState(() {
                        adoptInstallationId = value == _newCopyTarget
                            ? null
                            : value;
                      }),
                    ),
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(context.l10n.cancel),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(context.l10n.install),
            ),
          ],
        ),
      ),
    );

    if (!mounted || !context.mounted) return;
    final repo = _repoController.text.trim();
    final detail = _detailController.text.trim();
    if (confirmed != true || repo.isEmpty) return;
    if (!context.mounted) return;

    await _installSkin(
      () => release
          ? widget.webUIStorage.installFromGitHubRelease(
              repo,
              assetName: detail.isEmpty ? null : detail,
              adoptInstallationId: adoptInstallationId,
              installAsNewCopy: adoptInstallationId == null,
            )
          : widget.webUIStorage.installFromGitHub(
              repo,
              branch: detail.isEmpty ? 'main' : detail,
              adoptInstallationId: adoptInstallationId,
              installAsNewCopy: adoptInstallationId == null,
            ),
    );
  }

  Future<void> _installSkin(Future<void> Function() install) async {
    if (!mounted || _isInstalling) return;
    setState(() => _isInstalling = true);
    ScaffoldMessenger.of(context).clearSnackBars();
    try {
      await install();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.l10n.skinInstalledFromGithub),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e, st) {
      _log.warning('Skin installation failed', e, st);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          remoteErrorSnackBar(
            e,
            action: 'install the skin',
            onRetry: () => _installSkin(install),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isInstalling = false);
    }
  }

  Future<void> _pickLiveEditFolder(BuildContext context) async {
    final selectedDirectory = await FilePicker.getDirectoryPath();

    if (selectedDirectory != null) {
      if (Platform.isIOS) {
        await SecurityScopedFileService.startAccessing(selectedDirectory);
      }
      final indexFile = File('$selectedDirectory/index.html');
      final itExists = await indexFile.exists();

      if (itExists) {
        await widget.webUIService.serveFolderAtPath(selectedDirectory);
        setState(() {});

        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Row(
                children: [
                  Expanded(
                    child: Text(
                      context.l10n.liveEditingFrom(selectedDirectory),
                    ),
                  ),
                  ShadButton.outline(
                    onPressed: () async {
                      await _openWebUIInBrowser();
                    },
                    child: Text(context.l10n.open),
                  ),
                ],
              ),
            ),
          );
        }
      } else {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(context.l10n.indexHtmlNotFoundInSelectedFolder),
            ),
          );
        }
        setState(() => _selectedSkinId = widget.webUIStorage.defaultSkin?.id);
      }
    } else {
      setState(() => _selectedSkinId = widget.webUIStorage.defaultSkin?.id);
    }
  }

  Future<bool> _openWebUIInBrowser() async {
    return await launchUrl(
      Uri.parse(
        'http://localhost:3000?_=${DateTime.now().millisecondsSinceEpoch}',
      ),
    );
  }

  Future<void> _goToSkin() async {
    if (!widget.webUIService.isServing) {
      await _startSelectedSkin();
    }
    if (!widget.webUIService.isServing) return;
    if (!mounted) return;

    if (Platform.isLinux) {
      await _openWebUIInBrowser();
    } else {
      await SkinView.open(Navigator.of(context));
    }
  }

  Future<void> _checkForSkinUpdates(BuildContext context) async {
    if (!mounted || !context.mounted || _isCheckingUpdates) return;
    _isCheckingUpdates = true;
    ScaffoldMessenger.of(context).clearSnackBars();
    try {
      if (!context.mounted) return;
      await widget.webUIStorage.updateAllSkins();

      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.l10n.skinUpdatesCompleted),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e, stackTrace) {
      _log.severe('Error checking for skin updates', e, stackTrace);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        remoteErrorSnackBar(
          e,
          action: 'check for skin updates',
          onRetry: () => _checkForSkinUpdates(context),
        ),
      );
    } finally {
      _isCheckingUpdates = false;
    }
  }
}

enum _ActionButtonVariant { primary, outline, ghost }

bool _isAdoptableLocalSkin(WebUISkin skin) =>
    !skin.isBundled && skin.reaMetadata == null;

final RegExp _githubReleaseSource = RegExp(
  r'^github_release:([^/\s]+)/([^@/\s]+)(?:@(.+))?$',
);

final RegExp _githubBranchSource = RegExp(
  r'^github_branch:([^/\s]+)/([^@/\s]+)(?:@(.+))?$',
);

final RegExp _githubBranchArchiveSource = RegExp(
  r'^https://github\.com/([^/\s]+)/([^/\s]+)/archive/refs/heads/(.+)\.zip$',
);

String _redactedSourceUrl(String sourceUrl) {
  final uri = Uri.tryParse(sourceUrl);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) return '';
  if (uri.scheme != 'http' && uri.scheme != 'https') return '';
  final port = uri.hasPort ? ':${uri.port}' : '';
  return '${uri.scheme}://${uri.host}$port${uri.path}';
}

String _sourceLabel(WebUISkin skin) {
  final sourceUrl = skin.reaMetadata?.sourceUrl;
  if (sourceUrl == null || sourceUrl.isEmpty) return 'Local';
  final release = _githubReleaseSource.firstMatch(sourceUrl);
  if (release != null) {
    return 'GitHub release ${release.group(1)}/${release.group(2)}';
  }
  final branch =
      _githubBranchSource.firstMatch(sourceUrl) ??
      _githubBranchArchiveSource.firstMatch(sourceUrl);
  if (branch != null) {
    return 'GitHub branch ${branch.group(1)}/${branch.group(2)}@${branch.group(3) ?? 'main'}';
  }
  final redacted = _redactedSourceUrl(sourceUrl);
  return redacted.isEmpty ? 'URL' : 'URL $redacted';
}

String _installationDetail(
  AppLocalizations l10n,
  WebUISkin skin,
  List<WebUISkin> installedSkins,
) {
  final duplicate = installedSkins.any(
    (other) =>
        other.id != skin.id &&
        (other.name == skin.name || other.manifestId == skin.manifestId),
  );
  final status = skin.isBundled ? 'Bundled' : 'User-installed';
  final parts = <String>[
    l10n.message(_sourceLabel(skin)),
    l10n.message(status),
  ];
  if (duplicate) parts.add(skin.id);
  return parts.join(' · ');
}

class _ActionButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback onPressed;
  final _ActionButtonVariant variant;
  final ShadButtonSize? size;

  final Color? foregroundColor;

  const _ActionButton({
    required this.label,
    required this.icon,
    required this.onPressed,
    this.variant = _ActionButtonVariant.primary,
    this.size,
    this.foregroundColor,
  });

  factory _ActionButton.outline({
    required String label,
    required IconData icon,
    required VoidCallback onPressed,
    ShadButtonSize? size,
  }) {
    return _ActionButton(
      label: label,
      icon: icon,
      onPressed: onPressed,
      variant: _ActionButtonVariant.outline,
      size: size,
    );
  }

  factory _ActionButton.ghost({
    required String label,
    required IconData icon,
    required VoidCallback onPressed,
    ShadButtonSize? size,
    Color? foregroundColor,
  }) {
    return _ActionButton(
      label: label,
      icon: icon,
      onPressed: onPressed,
      variant: _ActionButtonVariant.ghost,
      size: size,
      foregroundColor: foregroundColor,
    );
  }

  @override
  Widget build(BuildContext context) {
    final leading = Icon(icon, size: 16, color: foregroundColor);
    final child = Flexible(
      child: Text(
        label,
        style: foregroundColor != null
            ? TextStyle(color: foregroundColor)
            : null,
      ),
    );

    final ShadButton button = switch (variant) {
      _ActionButtonVariant.outline => ShadButton.outline(
        leading: leading,
        onPressed: onPressed,
        size: size,
        child: child,
      ),
      _ActionButtonVariant.ghost => ShadButton.ghost(
        leading: leading,
        onPressed: onPressed,
        size: size,
        child: child,
      ),
      _ActionButtonVariant.primary => ShadButton(
        leading: leading,
        onPressed: onPressed,
        size: size,
        child: child,
      ),
    };

    return Semantics(
      button: true,
      label: label,
      child: ExcludeSemantics(child: button),
    );
  }
}
