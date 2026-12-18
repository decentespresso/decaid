import 'package:flutter/material.dart';
import 'package:reaprime/src/account/app_log_upload_section.dart';
import 'package:reaprime/src/account/decent_login_form.dart';
import 'package:reaprime/src/account/account_tokens_section.dart';
import 'package:reaprime/src/account/shot_publication_grants_section.dart';
import 'package:reaprime/src/controllers/account_tokens_controller.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart';
import 'package:reaprime/src/services/account/shot_publication_grant_store.dart';
import 'package:reaprime/src/services/app_log_upload_service.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

class AccountPage extends StatefulWidget {
  const AccountPage({
    super.key,
    required this.accountService,
    this.tokensController,
    this.appLogUploadService,
    this.shotPublicationGrants,
  });

  static const routeName = '/account';

  final DecentAccountService accountService;
  final AccountTokensController? tokensController;
  final AppLogUploadService? appLogUploadService;
  final ShotPublicationGrantStore? shotPublicationGrants;

  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  DecentWebsiteSignOut? _websiteSignOut;
  bool _unlinkIncomplete = false;
  bool _unlinkBusy = false;
  bool _unlinked = false;

  void _onLinked() {
    if (!mounted) return;
    setState(() {
      _unlinked = false;
      _unlinkIncomplete = false;
      _websiteSignOut = null;
    });
  }

  Future<void> _unlink() async {
    if (_unlinkBusy) return;
    setState(() {
      _unlinkBusy = true;
      _unlinkIncomplete = false;
      _unlinked = false;
      _websiteSignOut = null;
    });
    final uploadService = widget.appLogUploadService;
    if (uploadService != null) await _disableLogUpload(uploadService);
    var incomplete = false;
    try {
      await widget.accountService.logout();
    } on Object {
      incomplete = true;
    }
    if (!mounted) return;
    setState(() {
      _unlinkBusy = false;
      _unlinkIncomplete = incomplete;
      _unlinked = !incomplete;
    });
  }

  Future<void> _disableLogUpload(AppLogUploadService service) async {
    try {
      await service.setEnabled(false);
    } on Object {
      return;
    }
  }

  Future<void> _openWebsiteSignOut() async {
    if (_unlinkBusy || !_unlinked) return;
    setState(() => _unlinkBusy = true);
    final websiteSignOut = await widget.accountService.openWebsiteSignOut();
    if (!mounted) return;
    setState(() {
      _unlinkBusy = false;
      _websiteSignOut = websiteSignOut;
    });
  }

  Widget? _unlinkNotice(BuildContext context) {
    final incomplete = _unlinkIncomplete;
    final websiteSignOut = _websiteSignOut;
    if (!incomplete && !_unlinked) return null;
    final message = incomplete
        ? 'Decaid could not confirm this account was removed from the device. '
              'Try again before linking an account.'
        : websiteSignOut == DecentWebsiteSignOut.opened
        ? 'Account unlinked from Decaid. Sign out of the Decent website in the '
              'browser Decaid opened, then return here. Decaid cannot confirm '
              'the website sign-out.'
        : websiteSignOut == DecentWebsiteSignOut.unavailable
        ? 'Account unlinked from Decaid, but no browser opened the Decent '
              'website sign-out page, so the website may still be signed in.'
        : widget.accountService.oauthEnabled
        ? 'Account unlinked from Decaid. Your Decent website session has not '
              'been changed. You can sign out of the website separately. '
              'Your next Decaid sign-in will require fresh authentication.'
        : 'Account unlinked from Decaid.';
    return ShadCard(
      key: const Key('account-unlink-notice'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(message, style: Theme.of(context).textTheme.bodySmall),
            if (incomplete) ...[
              const SizedBox(height: 12),
              ShadButton.outline(
                key: const Key('account-unlink-retry'),
                onPressed: _unlinkBusy ? null : _unlink,
                child: const Text('Retry unlink'),
              ),
            ] else if (widget.accountService.oauthEnabled) ...[
              const SizedBox(height: 12),
              ShadButton.outline(
                key: const Key('account-website-sign-out'),
                onPressed: _unlinkBusy ? null : _openWebsiteSignOut,
                child: const Text('Sign out of Decent website'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _retainedAccountCard(BuildContext context, String email) {
    return ShadCard(
      key: const Key('account-retained'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Account needs signing in again',
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 4),
            Text(email, style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 16),
            ShadButton.destructive(
              key: const Key('account-retained-unlink'),
              onPressed: _unlinkBusy ? null : _unlink,
              child: const Text('Unlink Account'),
            ),
          ],
        ),
      ),
    );
  }

  Future<({String? retainedEmail, bool linked})> _signedOutState({
    required bool withLinked,
  }) async {
    final retained = await widget.accountService.retainedAccountEmail();
    if (!withLinked) return (retainedEmail: retained, linked: false);
    return (
      retainedEmail: retained,
      linked: await widget.accountService.hasLinkedAccount(),
    );
  }

  Widget _appLogUploadCard(AppLogUploadService service) {
    return ShadCard(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: AppLogUploadSection(service: service),
      ),
    );
  }

  Widget _migrationCard(BuildContext context) {
    return ShadCard(
      key: const Key('account-migration-card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Browser sign-in',
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 4),
            Text(
              'Move this account to browser sign-in. Signing in for the same '
              'account keeps your registered machines. Until then your '
              'existing session keeps working.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurface
                    .withValues(alpha: 0.7),
              ),
            ),
            const SizedBox(height: 16),
            DecentLoginForm(
              key: const Key('account-migration-form'),
              accountService: widget.accountService,
              onSuccess: _onLinked,
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _shotPublicationCard() {
    final store = widget.shotPublicationGrants;
    if (store == null) return const [];
    return [
      const SizedBox(height: 16),
      ShadCard(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: ShotPublicationGrantsSection(
            store: store,
            currentAccountId: widget.accountService.currentAccountId,
          ),
        ),
      ),
    ];
  }

  List<Widget> _tokensCard() {
    final controller = widget.tokensController;
    if (controller == null) return const [];
    return [
      const SizedBox(height: 16),
      ShadCard(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: AccountTokensSection(controller: controller),
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Decent Account')),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: FutureBuilder<bool>(
            future: widget.accountService.isLoggedIn(),
            builder: (context, snapshot) {
              final loggedIn = snapshot.data ?? false;

              if (loggedIn) {
                return FutureBuilder<String?>(
                  future: widget.accountService.getEmail(),
                  builder: (context, emailSnap) {
                    return FutureBuilder<bool>(
                      future: widget.accountService.legacyAccountMigratable(),
                      builder: (context, migratableSnap) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            ShadCard(
                              child: Padding(
                                padding: const EdgeInsets.all(16),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        const Icon(
                                          Icons.account_circle,
                                          size: 40,
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                'Logged In',
                                                style: Theme.of(context)
                                                    .textTheme
                                                    .titleMedium,
                                              ),
                                              Text(
                                                emailSnap.data ?? '',
                                                style: Theme.of(context)
                                                    .textTheme
                                                    .bodySmall,
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 16),
                                    ShadButton.destructive(
                                      key: const Key('account-unlink'),
                                      onPressed: _unlinkBusy ? null : _unlink,
                                      child: const Text('Unlink Account'),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            if (migratableSnap.data == true) ...[
                              const SizedBox(height: 16),
                              _migrationCard(context),
                            ],
                            if (widget.appLogUploadService != null) ...[
                              const SizedBox(height: 16),
                              _appLogUploadCard(widget.appLogUploadService!),
                            ],
                            ..._shotPublicationCard(),
                            ..._tokensCard(),
                          ],
                        );
                      },
                    );
                  },
                );
              }

              final loginCard = ShadCard(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Link Your Account',
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Link your Decent Espresso account to verify your machine serial number and access additional features.',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurface
                              .withValues(alpha: 0.7),
                        ),
                      ),
                      const SizedBox(height: 16),
                      DecentLoginForm(
                        accountService: widget.accountService,
                        onSuccess: _onLinked,
                        onLoginStart: () => !_unlinkBusy && !_unlinkIncomplete,
                        secondaryLabel: 'Cancel',
                        onSecondary: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                ),
              );
              final unlinkNotice = _unlinkNotice(context);
              final uploadService = widget.appLogUploadService;
              return FutureBuilder<({String? retainedEmail, bool linked})>(
                future: _signedOutState(withLinked: uploadService != null),
                builder: (context, snapshot) {
                  final state = snapshot.data;
                  final retainedEmail = state?.retainedEmail;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (unlinkNotice != null) ...[
                        unlinkNotice,
                        const SizedBox(height: 16),
                      ],
                      if (retainedEmail != null) ...[
                        _retainedAccountCard(context, retainedEmail),
                        const SizedBox(height: 16),
                      ],
                      loginCard,
                      if (uploadService != null && state?.linked == true) ...[
                        const SizedBox(height: 16),
                        _appLogUploadCard(uploadService),
                      ],
                      ..._tokensCard(),
                    ],
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }
}
