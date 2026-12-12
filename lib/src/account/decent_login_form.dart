import 'dart:async';

import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart';
import 'package:reaprime/src/services/account/decent_oauth_client.dart';
import 'package:reaprime/src/services/account/decent_oauth_session_provider.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

class DecentLoginForm extends StatefulWidget {
  const DecentLoginForm({
    super.key,
    required this.accountService,
    required this.onSuccess,
    this.secondaryLabel,
    this.onSecondary,
    this.onLoginStart,
    this.onLoginEnd,
  });

  final DecentAccountService accountService;

  final FutureOr<void> Function() onSuccess;

  final String? secondaryLabel;
  final VoidCallback? onSecondary;

  final bool Function()? onLoginStart;

  final VoidCallback? onLoginEnd;

  @override
  State<DecentLoginForm> createState() => _DecentLoginFormState();
}

class _DecentLoginFormState extends State<DecentLoginForm> {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _loading = false;
  bool _oauthAttemptActive = false;
  int _oauthAttempt = 0;
  String? _error;
  String? _notice;
  DecentLegacySignInAvailability? _legacyAvailability;

  final Logger _log = Logger('DecentLoginForm');

  @override
  void initState() {
    super.initState();
    if (!widget.accountService.oauthEnabled) unawaited(_resolveLegacy());
  }

  Future<void> _resolveLegacy() async {
    final availability = await widget.accountService.legacySignInAvailability();
    if (!mounted) return;
    setState(() => _legacyAvailability = availability);
  }

  @override
  void dispose() {
    if (_oauthAttemptActive) {
      widget.accountService.cancelDecentSignIn();
      widget.onLoginEnd?.call();
    }
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.accountService.oauthEnabled) return _buildOAuth(context);
    switch (_legacyAvailability) {
      case null:
        return const SizedBox.shrink();
      case DecentLegacySignInAvailability.retired:
        return _legacyUnavailable(
          context,
          'Password sign-in is no longer available for this account.',
        );
      case DecentLegacySignInAvailability.unverified:
        return _legacyUnavailable(
          context,
          'Sign-in is temporarily unavailable. Restart Decaid and try again.',
        );
      case DecentLegacySignInAvailability.available:
        break;
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ShadInput(
          controller: _emailController,
          placeholder: const Text('Email'),
          keyboardType: TextInputType.emailAddress,
          textInputAction: TextInputAction.next,
        ),
        const SizedBox(height: 12),
        ShadInput(
          controller: _passwordController,
          placeholder: const Text('Password'),
          obscureText: true,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _login(),
        ),
        if (_error != null) ...[
          const SizedBox(height: 12),
          _errorText(context, _error!),
        ],
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            if (widget.secondaryLabel != null) ...[
              ShadButton.outline(
                onPressed: _loading ? null : widget.onSecondary,
                child: Text(widget.secondaryLabel!),
              ),
              const SizedBox(width: 8),
            ],
            ShadButton(
              onPressed: _loading ? null : _login,
              child: _loading
                  ? SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: ShadTheme.of(context)
                            .colorScheme
                            .primaryForeground,
                      ),
                    )
                  : const Text('Login'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _legacyUnavailable(BuildContext context, String message) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _errorText(context, message),
      if (widget.secondaryLabel != null) ...[
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            ShadButton.outline(
              onPressed: widget.onSecondary,
              child: Text(widget.secondaryLabel!),
            ),
          ],
        ),
      ],
    ],
  );

  Widget _buildOAuth(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_notice != null) ...[
          Text(_notice!, textAlign: TextAlign.center),
          const SizedBox(height: 12),
        ],
        if (_error != null) ...[
          _errorText(context, _error!),
          const SizedBox(height: 12),
        ],
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            if (widget.secondaryLabel != null) ...[
              ShadButton.outline(
                key: const Key('decent-login-secondary'),
                onPressed: _loading ? _cancelOAuth : widget.onSecondary,
                child: Text(widget.secondaryLabel!),
              ),
              const SizedBox(width: 8),
            ],
            ShadButton(
              key: const Key('decent-oauth-sign-in'),
              onPressed: _loading ? null : _signInWithDecent,
              child: _loading
                  ? SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: ShadTheme.of(context)
                            .colorScheme
                            .primaryForeground,
                      ),
                    )
                  : const Text('Sign in with Decent'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _errorText(BuildContext context, String message) => Text(
    message,
    style: TextStyle(color: Theme.of(context).colorScheme.error),
    textAlign: TextAlign.center,
  );

  void _cancelOAuth() {
    widget.accountService.cancelDecentSignIn();
    _oauthAttempt++;
    setState(() {
      _loading = false;
      _oauthAttemptActive = false;
      _error = null;
      _notice = null;
    });
    widget.onLoginEnd?.call();
  }

  Future<void> _signInWithDecent() async {
    final start = widget.onLoginStart;
    if (start != null && !start()) return;

    final attempt = ++_oauthAttempt;
    setState(() {
      _loading = true;
      _oauthAttemptActive = true;
      _error = null;
      _notice = null;
    });

    DecentSignInOutcome? outcome;
    String? failure;
    try {
      outcome = await widget.accountService.signInWithDecent();
    } on DecentOAuthException catch (e) {
      _log.warning('Decent sign-in failed (${e.kind.name})');
      failure = _oauthErrorMessage(e.kind);
    } on DecentOAuthSessionException catch (e) {
      _log.warning('Decent sign-in failed (session.${e.kind.name})');
      failure = switch (e.kind) {
        DecentOAuthSessionErrorKind.storageFailure => 'Decaid could not securely save your sign-in. Check the app installation.',
        DecentOAuthSessionErrorKind.superseded => _oauthErrorMessage(
          DecentOAuthErrorKind.superseded,
        ),
        _ => _oauthErrorMessage(null),
      };
    } on Object catch (e) {
      _log.warning('Decent sign-in failed (${e.runtimeType})');
      failure = _oauthErrorMessage(null);
    }

    if (!mounted || attempt != _oauthAttempt) return;

    final succeeded =
        outcome == DecentSignInOutcome.signedIn ||
        outcome == DecentSignInOutcome.migratedLegacyAccount ||
        outcome == DecentSignInOutcome.signedInWithPendingLegacyCleanup;
    final cancelled = outcome == DecentSignInOutcome.cancelled;
    final pendingCleanup =
        outcome == DecentSignInOutcome.signedInWithPendingLegacyCleanup;
    setState(() {
      _loading = false;
      _oauthAttemptActive = false;
      _error = succeeded || cancelled
          ? null
          : (failure ?? _oauthOutcomeMessage(outcome!));
      _notice = pendingCleanup
          ? 'Signed in. Some previous account credentials could not be removed '
                'yet, so Decaid retries this the next time it starts.'
          : null;
    });
    widget.onLoginEnd?.call();

    if (succeeded && mounted) await widget.onSuccess();
  }

  static String _oauthErrorMessage(DecentOAuthErrorKind? kind) {
    switch (kind) {
      case DecentOAuthErrorKind.browserUnavailable:
        return 'No web browser is available. Install or open a browser, then try again.';
      case DecentOAuthErrorKind.portUnavailable:
        return 'Port 8721 is used by another app. Close it, then try again.';
      case DecentOAuthErrorKind.callbackTimeout:
        return 'Sign-in timed out. Try again.';
      case DecentOAuthErrorKind.transportAmbiguous:
        return 'Sign-in may not have completed. Check your account before trying again.';
      case DecentOAuthErrorKind.cancelled:
      case DecentOAuthErrorKind.superseded:
        return 'Sign-in was cancelled. Try again.';
      case DecentOAuthErrorKind.callbackRejected:
      case DecentOAuthErrorKind.accessDenied:
      case DecentOAuthErrorKind.tokenRejected:
      case DecentOAuthErrorKind.unauthorized:
      case DecentOAuthErrorKind.identityUnavailable:
      case DecentOAuthErrorKind.invalidServerResponse:
      case DecentOAuthErrorKind.serverError:
      case DecentOAuthErrorKind.transportPreDispatch:
      case DecentOAuthErrorKind.adapterFailure:
      case null:
        return 'Sign-in could not be completed. Try again.';
    }
  }

  static String _oauthOutcomeMessage(DecentSignInOutcome outcome) {
    switch (outcome) {
      case DecentSignInOutcome.differentAccount:
        return 'Another Decent account is linked. Unlink it before signing in again.';
      case DecentSignInOutcome.identityUnverifiable:
        return 'Your linked account could not be verified, so nothing changed. '
            'Try again or unlink the account.';
      case DecentSignInOutcome.cancelled:
      case DecentSignInOutcome.signedIn:
      case DecentSignInOutcome.migratedLegacyAccount:
      case DecentSignInOutcome.signedInWithPendingLegacyCleanup:
        return 'Sign-in could not be completed. Try again.';
    }
  }

  Future<void> _login() async {
    final start = widget.onLoginStart;
    if (start != null && !start()) return;

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final ok = await widget.accountService.login(
        _emailController.text.trim(),
        _passwordController.text,
      );

      if (ok && mounted) {
        await widget.onSuccess();
      } else if (mounted) {
        setState(() {
          _error = 'Login failed. Check your email and password.';
          _loading = false;
        });
      }
    } catch (e, st) {
      _log.warning('failed to perform login', e, st);
      if (mounted) {
        setState(() {
          _error = 'Network error. Check your connection and try again.';
          _loading = false;
        });
      }
    } finally {
      widget.onLoginEnd?.call();
    }
  }
}
