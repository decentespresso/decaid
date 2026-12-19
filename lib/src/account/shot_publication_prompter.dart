import 'dart:async';

import 'package:flutter/material.dart';
import 'package:reaprime/src/services/account/shot_publication_authorizer.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

class ShotPublicationPrompter {
  final GlobalKey<NavigatorState> _navigatorKey;
  final Duration timeout;

  ShotPublicationPrompter({
    required this._navigatorKey,
    this.timeout = const Duration(seconds: 30),
  });

  Future<ShotPublicationChoice?> prompt(ShotPublicationPromptDetails details) {
    final context = _navigatorKey.currentContext;
    final navigator = _navigatorKey.currentState;
    if (context == null || !context.mounted || navigator == null) {
      return Future.error(ShotPublicationUnavailableException());
    }
    final route = ShadDialogRoute<ShotPublicationChoice>(
      pageBuilder: (context) => _ShotPublicationDialog(details: details),
      barrierDismissible: false,
    );
    final result = navigator.push(route);
    final timer = Timer(timeout, () {
      if (route.isActive && navigator.mounted) navigator.removeRoute(route);
    });
    return result.whenComplete(timer.cancel);
  }
}

class _ShotPublicationDialog extends StatelessWidget {
  final ShotPublicationPromptDetails details;

  const _ShotPublicationDialog({required this.details});

  @override
  Widget build(BuildContext context) {
    void choose(ShotPublicationChoice choice) =>
        Navigator.of(context).pop(choice);
    return ShadDialog(
      title: const Text('Publish shot?'),
      description: Text(
        '${details.skinLabel} wants to make a shot public on '
        'decentespresso.com.',
      ),
      actions: [
        ShadButton.outline(
          onPressed: () => choose(ShotPublicationChoice.deny),
          child: const Text('Deny'),
        ),
        if (details.offerAlwaysAllow)
          ShadButton.secondary(
            onPressed: () => choose(ShotPublicationChoice.alwaysAllow),
            child: const Text('Always allow'),
          ),
        ShadButton(
          onPressed: () => choose(ShotPublicationChoice.publishOnce),
          child: const Text('Publish'),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          Text('Machine ${details.serial}, shot ${details.shotId}'),
          const Text('Anyone with the link will be able to view this shot.'),
          if (details.offerAlwaysAllow)
            Text(
              '"Always allow" lets ${details.skinLabel} publish future shots '
              'without asking. You can revoke this on the Account page.',
            ),
        ],
      ),
    );
  }
}
