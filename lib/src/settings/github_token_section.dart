import 'package:flutter/material.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:reaprime/src/services/github_credentials.dart';
import 'package:reaprime/src/services/github_token_verifier.dart';
import 'package:url_launcher/url_launcher.dart';

class GithubTokenSection extends StatefulWidget {
  const GithubTokenSection({
    super.key,
    required this.credentials,
    this.verifier = const GithubTokenVerifier(),
  });

  final GithubCredentialProvider credentials;
  final GithubTokenVerifier verifier;

  @override
  State<GithubTokenSection> createState() => _GithubTokenSectionState();
}

class _GithubTokenSectionState extends State<GithubTokenSection> {
  final _tokenController = TextEditingController();
  bool _loading = true;
  bool _configured = false;
  bool _storageAvailable = false;
  bool _unreadable = false;
  bool _testing = false;
  int _verificationGeneration = 0;
  String? _verificationMessage;
  String? _error;

  @override
  void initState() {
    super.initState();
    _tokenController.addListener(_invalidateVerification);
    _load();
  }

  @override
  void dispose() {
    _tokenController.removeListener(_invalidateVerification);
    _tokenController.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(GithubTokenSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.credentials, widget.credentials)) _load();
  }

  void _invalidateVerification() {
    _verificationGeneration++;
    setState(() => _verificationMessage = null);
  }

  Future<void> _load() async {
    _invalidateVerification();
    final credentials = widget.credentials;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await credentials.load();
      if (!mounted || !identical(credentials, widget.credentials)) return;
      setState(() {
        _configured = widget.credentials.current.isUser;
        _unreadable = false;
        _storageAvailable = true;
        _loading = false;
      });
    } on GithubCredentialException catch (error) {
      if (!mounted || !identical(credentials, widget.credentials)) return;
      setState(() {
        _loading = false;
        _unreadable = widget.credentials.isUnreadable;
        _storageAvailable = false;
        _error = error.message;
      });
    }
  }

  Future<void> _save() async {
    _invalidateVerification();
    final token = _tokenController.text.trim();
    if (token.isEmpty) {
      setState(() {
        _error = context.l10n.enterAGithubPersonalAccessTokenBefore;
      });
      return;
    }
    final wasConfigured = _configured;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await widget.credentials.save(token);
      if (!mounted) return;
      _tokenController.clear();
      setState(() {
        _configured = true;
        _unreadable = false;
        _storageAvailable = true;
        _loading = false;
      });
    } on GithubCredentialException catch (error) {
      if (!mounted) return;
      setState(() {
        _configured = wasConfigured;
        _loading = false;
        _error = error.message;
      });
    }
  }

  Future<void> _remove() async {
    _invalidateVerification();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await widget.credentials.remove();
      if (!mounted) return;
      _tokenController.clear();
      setState(() {
        _configured = false;
        _unreadable = false;
        _storageAvailable = true;
        _loading = false;
      });
    } on GithubCredentialException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error.message;
      });
    }
  }

  Future<void> _testToken() async {
    if (_loading || _testing) return;
    _invalidateVerification();
    final generation = _verificationGeneration;
    final credentials = widget.credentials;
    final draft = _tokenController.text.trim();
    setState(() => _testing = true);
    try {
      final authorization = draft.isNotEmpty
          ? GithubCredentialSnapshot.user(draft)
          : await credentials.currentForRequest();
      if (!mounted || generation != _verificationGeneration) return;
      final result = await widget.verifier.verify(authorization);
      if (!mounted ||
          generation != _verificationGeneration ||
          !identical(credentials, widget.credentials) ||
          (draft.isEmpty &&
              credentials.current.identityKey != authorization.identityKey)) {
        return;
      }
      final source = draft.isNotEmpty
          ? context.l10n.pastedTokenNotSaved
          : context.l10n.savedToken;
      setState(
        () => _verificationMessage =
            '$source: ${context.l10n.message(result.message)}',
      );
    } catch (_) {
      if (mounted && generation == _verificationGeneration) {
        setState(() {
          _verificationMessage = context.l10n.couldNotTestTokenTryAgain;
        });
      }
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _open(String url) async {
    await launchUrl(Uri.parse(url));
  }

  @override
  Widget build(BuildContext context) {
    final status = _loading
        ? context.l10n.checkingSecureStorage
        : _unreadable
        ? context.l10n.storedTokenCannotBeRead
        : !_storageAvailable
        ? context.l10n.unknownStorageUnavailable
        : (_configured ? context.l10n.configured : context.l10n.notConfigured);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                context.l10n.githubPersonalAccessToken,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Text(context.l10n.optionalStoredSecurelyOnThisDeviceAnd),
              const SizedBox(height: 8),
              Text(context.l10n.status(status)),
              const SizedBox(height: 12),
              TextField(
                controller: _tokenController,
                obscureText: true,
                enableSuggestions: false,
                autocorrect: false,
                keyboardType: TextInputType.visiblePassword,
                enableIMEPersonalizedLearning: false,
                enabled: !_loading && !_testing,
                decoration: InputDecoration(
                  labelText: context.l10n.personalAccessToken,
                  hintText: context.l10n.pasteATokenItWillNotBe,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton(
                    onPressed: _loading || _testing ? null : _save,
                    child: Text(
                      _configured || _unreadable
                          ? context.l10n.replace
                          : context.l10n.save,
                    ),
                  ),
                  if (_configured || _unreadable)
                    OutlinedButton(
                      onPressed: _loading || _testing ? null : _remove,
                      child: Text(context.l10n.remove2),
                    ),
                  OutlinedButton.icon(
                    onPressed:
                        _loading ||
                            _testing ||
                            (_tokenController.text.trim().isEmpty &&
                                (!_configured || !_storageAvailable))
                        ? null
                        : _testToken,
                    icon: _testing
                        ? const SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.verified_user_outlined),
                    label: Text(
                      _testing
                          ? context.l10n.testingToken
                          : context.l10n.testToken,
                    ),
                  ),
                ],
              ),
              if (_verificationMessage != null) ...[
                const SizedBox(height: 8),
                Semantics(liveRegion: true, child: Text(_verificationMessage!)),
              ],
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  context.l10n.message(_error!),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
                if (_loading == false &&
                    _error ==
                        'GitHub credential storage failed. Check device secure storage and try again.')
                  TextButton(onPressed: _load, child: Text(context.l10n.retry)),
              ],
              const SizedBox(height: 8),
              Text(
                context.l10n.forDecaidFeedbackCreateAPersonalAccess,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              Wrap(
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: () =>
                        _open('https://github.com/settings/tokens/new'),
                    child: Text(context.l10n.createClassicToken),
                  ),
                  TextButton(
                    onPressed: () => _open(
                      'https://docs.github.com/authentication/keeping-your-account-and-data-secure/creating-a-personal-access-token',
                    ),
                    child: Text(context.l10n.tokenDocumentation),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
