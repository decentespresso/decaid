import 'package:flutter/material.dart';
import 'package:reaprime/src/services/account/shot_publication_grant_store.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

class ShotPublicationGrantsSection extends StatelessWidget {
  const ShotPublicationGrantsSection({
    super.key,
    required this.store,
    required this.currentAccountId,
  });

  final ShotPublicationGrantStore store;
  final Future<String?> Function() currentAccountId;

  Future<(String?, List<ShotPublicationGrant>)> _load() async {
    final accountId = await currentAccountId();
    if (accountId == null) return (null, const <ShotPublicationGrant>[]);
    return (accountId, await store.list(accountId));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) =>
          FutureBuilder<(String?, List<ShotPublicationGrant>)>(
            future: _load(),
            builder: (context, snapshot) {
              final (accountId, grants) =
                  snapshot.data ?? (null, const <ShotPublicationGrant>[]);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Shot publishing', style: theme.titleMedium),
                  const SizedBox(height: 4),
                  Text(
                    grants.isEmpty
                        ? 'No skin can publish shots without asking. Each '
                              'publication asks for confirmation.'
                        : 'These skins can make your shots public on '
                              'decentespresso.com without asking.',
                    style: theme.bodySmall,
                  ),
                  for (final grant in grants)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Row(
                        children: [
                          Expanded(child: Text(grant.skinLabel)),
                          ShadButton.outline(
                            size: ShadButtonSize.sm,
                            onPressed: accountId == null
                                ? null
                                : () => store.revoke(grant.skinKey, accountId),
                            child: const Text('Revoke'),
                          ),
                        ],
                      ),
                    ),
                ],
              );
            },
          ),
    );
  }
}
