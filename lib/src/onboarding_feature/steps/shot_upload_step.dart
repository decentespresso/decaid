import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_controller.dart';
import 'package:reaprime/src/onboarding_feature/widgets/onboarding_scaffold.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/services/account/account_consent_store.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/widgets/accessible_button.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

final _log = Logger('ShotUploadStep');

const shotUploadPluginId = 'shot-upload.reaplugin';
const shotUploadConsentKey = 'plugin:$shotUploadPluginId';
const shotUploadCopy =
    'Upload your shot history to your account at decentespresso.com. Look '
    'back, compare and share them with ease.';
const shotUploadReversibleCopy = 'You can change this later in Settings.';

OnboardingStep createShotUploadStep({
  required DecentAccountService accountService,
  required SettingsController settingsController,
  Future<bool?> Function() persistedAutoUpload =
      persistedShotUploadAutoUploadSetting,
}) {
  return OnboardingStep(
    id: 'shot-upload',
    shouldShow: () async {
      if (settingsController.onboardingCompleted ||
          settingsController.shotUploadStepSeen) {
        return false;
      }
      try {
        return await accountService.hasLinkedAccount();
      } catch (e) {
        _log.warning('failed to check linked account', e);
        return true;
      }
    },
    builder: (controller) => _ShotUploadStepView(
      onboardingController: controller,
      accountService: accountService,
      settingsController: settingsController,
      persistedAutoUpload: persistedAutoUpload,
    ),
  );
}

/// Applies the onboarding answer to the bundled plugin settings.
///
/// Runs from [PluginLoaderService.initialize] between the manifest scan and the
/// autoload pass, so the plugin never loads with a stale `AutoUpload` value. It
/// fails closed: when the answer cannot be recorded the plugin is suppressed for
/// the rest of the session instead of loading with whatever was stored before.
Future<void> applyShotUploadIntent(
  SettingsController settings,
  PluginLoaderService plugins, {
  AccountConsentStore? consentStore,
}) async {
  final desired = settings.shotUploadPendingDecision;
  if (desired == null) return;
  try {
    final current = await plugins.pluginSettings(shotUploadPluginId);
    if (current['AutoUpload'] != desired) {
      await plugins.savePluginSettings(shotUploadPluginId, {
        'AutoUpload': desired,
      });
    }
    if (desired) {
      if (consentStore == null) throw StateError('account consent unavailable');
      await consentStore.write(
        shotUploadConsentKey,
        AccountConsentDecision.allowed,
      );
    }
    await settings.clearShotUploadPendingDecision();
  } catch (e) {
    plugins.suppressLoad(shotUploadPluginId);
    _log.warning('shot upload intent not applied; plugin not loaded', e);
  }
}

class _ShotUploadStepView extends StatefulWidget {
  final OnboardingController onboardingController;
  final DecentAccountService accountService;
  final SettingsController settingsController;
  final Future<bool?> Function() persistedAutoUpload;
  const _ShotUploadStepView({
    required this.onboardingController,
    required this.accountService,
    required this.settingsController,
    required this.persistedAutoUpload,
  });

  @override
  State<_ShotUploadStepView> createState() => _ShotUploadStepViewState();
}

class _ShotUploadStepViewState extends State<_ShotUploadStepView> {
  bool _optedIn = false;
  bool? _priorAnswer;
  bool? _linkedAccount;
  bool _committing = false;
  String? _error;
  late final StepVisit _visit;

  @override
  void initState() {
    super.initState();
    _visit = widget.onboardingController.currentVisit;
    _initialize();
  }

  Future<void> _initialize() async {
    final bool linked;
    try {
      linked = await widget.accountService.hasLinkedAccount();
    } catch (e) {
      _log.warning('failed to check linked account', e);
      if (mounted) {
        setState(() => _error = context.l10n.couldNotCheckYourAccountTryAgain);
      }
      return;
    }
    if (!mounted) return;
    if (!linked) {
      widget.onboardingController.advance(visit: _visit);
      return;
    }
    bool? prior;
    try {
      prior = await _resolvePriorAnswer();
    } catch (e) {
      _log.warning('failed to read the stored shot upload setting', e);
      if (mounted) {
        setState(() => _error = context.l10n.couldNotLoadYourShotUploadSetting);
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      _priorAnswer = prior;
      _optedIn = prior ?? false;
      _linkedAccount = true;
    });
  }

  Future<bool?> _resolvePriorAnswer() async {
    final pending = widget.settingsController.shotUploadPendingDecision;
    if (pending != null) return pending;
    final persisted = await widget.persistedAutoUpload();
    if (persisted != null) return persisted;
    return widget.settingsController.shotUploadRecordedAnswer;
  }

  Future<void> _retry() async {
    if (_committing) return;
    setState(() {
      _error = null;
      _linkedAccount = null;
      _priorAnswer = null;
    });
    await _initialize();
  }

  Future<void> _continue() async {
    if (_committing) return;
    final visit = _visit;
    final controller = widget.onboardingController;
    if (!controller.beginStepAction(visit)) return;
    setState(() {
      _committing = true;
      _error = null;
    });
    final prior = _priorAnswer;
    try {
      if (prior != null && _optedIn == prior) {
        await widget.settingsController.setShotUploadStepSeen(true);
      } else {
        await widget.settingsController.setShotUploadDecision(_optedIn);
      }
      if (!mounted) return;
      controller.advance(visit: visit);
    } catch (e) {
      _log.warning('shot upload onboarding failed to commit', e);
      if (!mounted) return;
      setState(() {
        _committing = false;
        _error = context.l10n.couldNotSaveYourChoiceTryAgain;
      });
    } finally {
      controller.endStepAction(visit);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = ShadTheme.of(context);
    final primaryLabel = _optedIn
        ? context.l10n.continueLabel
        : context.l10n.notNow;
    if (_linkedAccount != true) {
      if (_error == null) return const SizedBox.shrink();
      return OnboardingScaffold(
        title: context.l10n.shotUpload,
        semanticsLabel: context.l10n.shotUpload,
        body: [
          Text(_error!, style: theme.textTheme.p, textAlign: TextAlign.center),
        ],
        primaryAction: AccessibleButton(
          label: context.l10n.retry,
          onTap: _retry,
          child: ShadButton(onPressed: _retry, child: Text(context.l10n.retry)),
        ),
      );
    }

    return OnboardingScaffold(
      title: context.l10n.shotUpload,
      semanticsLabel: context.l10n.shotUpload,
      body: [
        Text(
          context.l10n.message(shotUploadCopy),
          style: theme.textTheme.p,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 24),
        Row(
          children: [
            Expanded(
              child: Text(context.l10n.uploadMyShots, style: theme.textTheme.p),
            ),
            const SizedBox(width: 12),
            Semantics(
              toggled: _optedIn,
              label: context.l10n.uploadMyShots,
              onTap: _committing
                  ? null
                  : () => setState(() => _optedIn = !_optedIn),
              child: ExcludeSemantics(
                child: ShadSwitch(
                  value: _optedIn,
                  onChanged: _committing
                      ? null
                      : (value) => setState(() => _optedIn = value),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          context.l10n.message(shotUploadReversibleCopy),
          style: theme.textTheme.muted,
          textAlign: TextAlign.center,
        ),
        if (_error case final message?) ...[
          const SizedBox(height: 16),
          Semantics(
            liveRegion: true,
            child: Text(
              message,
              style: theme.textTheme.muted,
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ],
      primaryAction: AccessibleButton(
        label: primaryLabel,
        onTap: _committing ? null : _continue,
        child: ShadButton(
          onPressed: _committing ? null : _continue,
          child: Text(primaryLabel),
        ),
      ),
    );
  }
}
