import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/account/account_page.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/services/webserver/request_host.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:url_launcher/url_launcher.dart';

class SecurityPage extends StatefulWidget {
  const SecurityPage({super.key, required this.controller});

  static const cafeHardeningGuideUrl =
      'https://github.com/decentespresso/decaid/blob/main/doc/deployment/cafe-provisioning.md';

  final SettingsController controller;

  @override
  State<SecurityPage> createState() => _SecurityPageState();
}

class _SecurityPageState extends State<SecurityPage> {
  final _log = Logger('Security Page');
  bool _saving = false;
  late final _hostNames = TextEditingController(
    text: widget.controller.allowedHostNames.join(', '),
  );

  @override
  void dispose() {
    _hostNames.dispose();
    super.dispose();
  }

  Future<void> _saveAllowedHostNames() async {
    final entries = _hostNames.text
        .split(RegExp(r'[\s,]+'))
        .where((entry) => entry.isNotEmpty)
        .toList();
    final names = entries.map(normalizeHostName).toList();
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    if (names.contains(null) || names.length > maxAllowedHostNames) {
      messenger.showSnackBar(
        SnackBar(content: Text(context.l10n.enterUpTo32HostNamesSuch)),
      );
      return;
    }
    try {
      await widget.controller.setAllowedHostNames({...names.nonNulls}.toList());
      _hostNames.text = widget.controller.allowedHostNames.join(', ');
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.allowedHostNamesSaved)),
      );
    } catch (error, stackTrace) {
      _log.warning('Saving allowed host names failed', error, stackTrace);
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.couldNotSaveTheHostNames)),
      );
    }
  }

  Future<void> _setRequireExtensionManagementAuthorization(bool value) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await widget.controller.setRequireExtensionManagementAuthorization(value);
    } catch (error, stackTrace) {
      _log.warning(
        'Saving extension management policy failed',
        error,
        stackTrace,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.couldNotSaveTheSecuritySettingTry)),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _openCafeHardeningGuide() async {
    await launchUrl(
      Uri.parse(SecurityPage.cafeHardeningGuideUrl),
      mode: LaunchMode.externalApplication,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(context.l10n.security)),
      body: ListenableBuilder(
        listenable: widget.controller,
        builder: (context, _) {
          final protected =
              widget.controller.requireExtensionManagementAuthorization;
          return SafeArea(
            top: false,
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 16,
                children: [
                  _buildModeCard(protected),
                  if (protected)
                    _buildProtectedScopeCard()
                  else ...[
                    _buildCompatibilityWarningCard(),
                    _buildUpgradeNoticeCard(),
                  ],
                  _buildHostNamesCard(),
                  _buildLinksCard(),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildModeCard(bool protected) {
    final scheme = Theme.of(context).colorScheme;
    return ShadCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          Text(
            protected
                ? context.l10n.protectedModeOn
                : context.l10n.compatibilityModeOff,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.bold,
              color: protected ? scheme.primary : scheme.error,
            ),
          ),
          ShadSwitch(
            value: protected,
            enabled: !_saving,
            onChanged: _saving
                ? null
                : (value) => _setRequireExtensionManagementAuthorization(value),
            label: Text(
              context.l10n.requireAuthorizationForExtensionManagement,
            ),
            sublabel: Text(context.l10n.requireAnExtensionsManageApiTokenOr),
          ),
        ],
      ),
    );
  }

  Widget _buildCompatibilityWarningCard() {
    final scheme = Theme.of(context).colorScheme;
    return ShadCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          _cardHeading(
            icon: Icons.warning_amber_outlined,
            color: scheme.error,
            text: context.l10n.anyoneCanManageExtensions,
          ),
          Text(context.l10n.whileProtectionIsOffAnyoneWhoCan),
          Text(context.l10n.compatibilityModeKeepsHomeAssistantMcpClients),
        ],
      ),
    );
  }

  Widget _buildUpgradeNoticeCard() {
    final scheme = Theme.of(context).colorScheme;
    return ShadCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          _cardHeading(
            icon: Icons.system_update_alt_outlined,
            color: scheme.error,
            text: context.l10n.upgradeNotice,
          ),
          Text(context.l10n.decaid093RemovesTheAlways),
        ],
      ),
    );
  }

  Widget _buildProtectedScopeCard() {
    return ShadCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          _cardHeading(
            icon: Icons.lock_outline,
            color: Theme.of(context).colorScheme.primary,
            text: context.l10n.whatProtectedModeCovers,
          ),
          Text(
            context
                .l10n
                .installingUpdatingRemovingApprovingPermissionEscalationsAnd,
          ),
          Text(context.l10n.theSameTokenIsRequiredForRaw),
          Text(context.l10n.tokensAreBearerCredentialsSentOverPlain),
        ],
      ),
    );
  }

  Widget _buildHostNamesCard() {
    return ShadCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          _cardHeading(
            icon: Icons.dns_outlined,
            color: Theme.of(context).colorScheme.primary,
            text: context.l10n.allowedHostNames,
          ),
          Text(context.l10n.theApiAndSkinsAnswerTheDevice),
          TextField(
            key: const Key('allowedHostNames'),
            controller: _hostNames,
            decoration: const InputDecoration(hintText: 'decent.lan'),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: ShadButton(
              onPressed: _saveAllowedHostNames,
              child: Text(context.l10n.saveHostNames),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLinksCard() {
    return ShadCard(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          children: [
            ListTile(
              leading: const Icon(Icons.key_outlined),
              title: Text(context.l10n.apiTokens),
              subtitle: Text(
                context.l10n.createAndRevokeExtensionsManageTokens,
              ),
              trailing: const Icon(Icons.chevron_right, size: 20),
              onTap: () =>
                  Navigator.of(context).pushNamed(AccountPage.routeName),
            ),
            const Divider(height: 1, indent: 56),
            ListTile(
              leading: const Icon(Icons.menu_book_outlined),
              title: Text(context.l10n.cafAndCommercialDeviceProvisioning),
              subtitle: Text(context.l10n.securingATabletOnASharedOr),
              trailing: const Icon(Icons.open_in_new, size: 20),
              onTap: _openCafeHardeningGuide,
            ),
          ],
        ),
      ),
    );
  }

  Widget _cardHeading({
    required IconData icon,
    required Color color,
    required String text,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: color, size: 20),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: Theme.of(context).textTheme.titleSmall
                ?.copyWith(fontWeight: FontWeight.bold),
          ),
        ),
      ],
    );
  }
}
