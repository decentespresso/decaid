import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:reaprime/src/controllers/account_tokens_controller.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/services/account/proxy_token_service.dart';

const _extensionManagementWarning =
    'This token can install, replace, configure and remove plugins and skins, '
    'and approve new plugin permissions. Anyone who holds it can run code on '
    'this device. It is sent unencrypted over HTTP, so use it only on a '
    'network you trust.';

String _scopeSummary(Set<String> scopes) {
  if (scopes.contains(ProxyTokenService.scopeExtensionsManage)) {
    return 'plugin and skin management';
  }
  return scopes.contains(ProxyTokenService.scopeAccountProxyWrite)
      ? 'read + write'
      : 'read';
}

class AccountTokensSection extends StatefulWidget {
  const AccountTokensSection({super.key, required this.controller});

  final AccountTokensController controller;

  @override
  State<AccountTokensSection> createState() => _AccountTokensSectionState();
}

class _AccountTokensSectionState extends State<AccountTokensSection> {
  Future<void> _createToken() async {
    final controllerText = TextEditingController();
    var write = false;
    var manageExtensions = false;
    final result =
        await showDialog<({String label, bool write, bool manageExtensions})>(
          context: context,
          builder: (ctx) => StatefulBuilder(
            builder: (ctx, setDialogState) => AlertDialog(
              title: Text(ctx.l10n.newApiToken),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: controllerText,
                    autofocus: true,
                    decoration: InputDecoration(
                      labelText: ctx.l10n.name,
                      hintText: ctx.l10n.eGMyLaptop,
                    ),
                  ),
                  SwitchListTile(
                    key: const Key('token-extensions-toggle'),
                    contentPadding: EdgeInsets.zero,
                    title: Text(ctx.l10n.managePluginsAndSkins),
                    subtitle: Text(
                      ctx.l10n.insteadOfAccountProxyAccessExtensionsManage,
                    ),
                    value: manageExtensions,
                    onChanged: (v) =>
                        setDialogState(() => manageExtensions = v),
                  ),
                  if (manageExtensions)
                    Text(
                      context.l10n.message(_extensionManagementWarning),
                      key: const Key('token-extensions-warning'),
                      style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                    )
                  else
                    SwitchListTile(
                      key: const Key('token-write-toggle'),
                      contentPadding: EdgeInsets.zero,
                      title: Text(ctx.l10n.allowWriteAccess),
                      subtitle: Text(ctx.l10n.permitPostPutThroughTheProxy),
                      value: write,
                      onChanged: (v) => setDialogState(() => write = v),
                    ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: Text(ctx.l10n.cancel),
                ),
                TextButton(
                  onPressed: () {
                    final text = controllerText.text.trim();
                    if (text.isNotEmpty) {
                      Navigator.of(ctx).pop((
                        label: text,
                        write: write,
                        manageExtensions: manageExtensions,
                      ));
                    }
                  },
                  child: Text(ctx.l10n.create),
                ),
              ],
            ),
          ),
        );
    if (result == null || result.label.isEmpty) return;

    final token = result.manageExtensions
        ? await widget.controller.createExtensionManager(label: result.label)
        : await widget.controller.create(
            label: result.label,
            write: result.write,
          );
    if (!mounted) return;
    setState(() {});
    await _showTokenOnce(token);
  }

  Future<void> _showTokenOnce(String token) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.l10n.copyYourTokenNow),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(ctx.l10n.thisIsTheOnlyTimeTheToken),
            const SizedBox(height: 12),
            SelectableText(
              token,
              key: const Key('token-value'),
              style: const TextStyle(fontFamily: 'monospace'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: token));
            },
            child: Text(ctx.l10n.copy),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(ctx.l10n.done),
          ),
        ],
      ),
    );
  }

  Future<void> _revoke(String token, String label) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.l10n.revoke2(label)),
        content: Text(ctx.l10n.clientsUsingThisTokenWillStopWorking),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(ctx.l10n.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(ctx.l10n.revoke),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await widget.controller.revoke(token);
    if (!mounted) return;
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final tokens = widget.controller.tokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                context.l10n.apiAccessTokens,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            TextButton.icon(
              key: const Key('create-token'),
              onPressed: _createToken,
              icon: const Icon(Icons.add),
              label: Text(context.l10n.create),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          context.l10n.namedTokensLetScriptsAndExternalTools,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        if (tokens.isEmpty)
          Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text(context.l10n.noTokensYet),
          )
        else
          ...tokens.map(
            (t) => ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(t.label),
              subtitle: Text(context.l10n.message(_scopeSummary(t.scopes))),
              trailing: IconButton(
                key: Key('revoke-${t.label}'),
                icon: const Icon(Icons.delete_outline),
                onPressed: () => _revoke(t.token, t.label),
              ),
            ),
          ),
      ],
    );
  }
}
