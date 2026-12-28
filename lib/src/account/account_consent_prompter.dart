import 'dart:async';

import 'package:flutter/material.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/services/account/account_consent_store.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

class AccountConsentPrompter {
  final GlobalKey<NavigatorState> _navigatorKey;
  final Duration timeout;

  AccountConsentPrompter({
    required this._navigatorKey,
    this.timeout = const Duration(seconds: 30),
  });

  Future<AccountConsentDecision?> prompt(String callerLabel) {
    final context = _navigatorKey.currentContext;
    if (context == null || !context.mounted) return Future.value();
    final navigator = _navigatorKey.currentState;
    if (navigator == null) return Future.value();
    final route = ShadDialogRoute<AccountConsentDecision>(
      pageBuilder: (context) => _AccountConsentDialog(callerLabel: callerLabel),
      barrierDismissible: false,
    );
    final result = navigator.push(route);
    final timer = Timer(timeout, () {
      if (route.isActive && navigator.mounted) navigator.removeRoute(route);
    });
    return result.whenComplete(timer.cancel);
  }
}

class _AccountConsentDialog extends StatelessWidget {
  final String callerLabel;

  const _AccountConsentDialog({required this.callerLabel});

  @override
  Widget build(BuildContext context) {
    return ShadDialog(
      title: Text(context.l10n.decentAccountAccess),
      description: Text(
        context.l10n.wantsToUseYourLinkedDecentAccount(callerLabel),
      ),
      actions: [
        ShadButton.outline(
          onPressed: () =>
              Navigator.of(context).pop(AccountConsentDecision.denied),
          child: Text(context.l10n.deny),
        ),
        ShadButton(
          onPressed: () =>
              Navigator.of(context).pop(AccountConsentDecision.allowed),
          child: Text(context.l10n.allow),
        ),
      ],
      child: Text(context.l10n.thisRequestMayComeFromAnotherDevice),
    );
  }
}
