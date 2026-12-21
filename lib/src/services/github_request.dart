import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:reaprime/src/services/github_credentials.dart';
import 'package:reaprime/src/services/github_rate_limit.dart';
import 'package:reaprime/src/services/release_request.dart';
import 'package:reaprime/src/util/remote_error.dart';

class GithubRequestException extends RemoteServiceException {
  final String message;
  final bool rateLimited;
  final DateTime? resetAt;
  final bool credentialRejected;

  /// Server-requested wait from a `Retry-After` header, if the response carried
  /// one. Secondary limits report it without exhausting the primary quota.
  final Duration? retryAfter;

  GithubRequestException(
    this.message, {
    int statusCode = 0,
    this.rateLimited = false,
    this.resetAt,
    this.credentialRejected = false,
    this.retryAfter,
    String? userMessageOverride,
  }) : super(
         statusCode,
         userMessageOverride ??
             (credentialRejected
                 ? _credentialMessage
                 : rateLimited
                 ? _cooldownMessage(resetAt)
                 : statusCode == 304
                 ? 'GitHub returned an unexpected not-modified response. Try again.'
                 : remoteHttpError(statusCode).userMessage),
       );

  @override
  String toString() => message;
}

const _credentialMessage =
    'GitHub rejected the configured credential. Open Advanced Settings to replace or remove it.';
const _credentialReflectedMessage =
    'GitHub response rejected for security reasons.';

String _cooldownMessage(DateTime? resetAt) {
  if (resetAt == null) {
    return 'GitHub updates are temporarily unavailable. Try again later.';
  }
  final utc = resetAt.toUtc();
  final hour = utc.hour.toString().padLeft(2, '0');
  final minute = utc.minute.toString().padLeft(2, '0');
  return 'GitHub updates are temporarily unavailable until $hour:$minute UTC. '
      'Try again later.';
}

bool _isGithubApiOrigin(Uri uri) =>
    uri.scheme == 'https' &&
    uri.host == 'api.github.com' &&
    uri.port == 443 &&
    uri.userInfo.isEmpty;

Map<String, String> githubRequestHeaders(
  Uri uri, {
  Map<String, String> headers = const {},
  GithubCredentialSnapshot? authorization,
}) {
  final requestHeaders = <String, String>{
    'Accept': 'application/vnd.github.v3+json',
    'User-Agent': releaseUserAgent(),
    ...headers,
  };
  if (_isGithubApiOrigin(uri) && authorization?.authorizationHeader != null) {
    requestHeaders['Authorization'] = authorization!.authorizationHeader!;
  } else {
    requestHeaders.removeWhere(
      (key, _) => key.toLowerCase() == 'authorization',
    );
  }
  return requestHeaders;
}

Future<http.Response> githubGet(
  String url, {
  required GithubRateLimit rateLimit,
  http.Client? client,
  Map<String, String> headers = const {},
  bool allowNotModified = false,
  GithubCredentialProvider? credentials,
  ReleaseResponseLimits? bounds,
}) async {
  final provider = credentials;
  final authorization = provider == null
      ? const GithubCredentialSnapshot.anonymous()
      : await provider.currentForRequest();
  final identityKey = authorization.identityKey;
  final resetAt = rateLimit.resetAtFor(identityKey);
  if (resetAt != null) {
    throw GithubRequestException(
      'GitHub rate limit active; update checks resume at '
      '${resetAt.toIso8601String()}',
      statusCode: 429,
      rateLimited: true,
      resetAt: resetAt,
    );
  }
  final ownedClient = client == null ? http.Client() : null;
  try {
    final response = bounds == null
        ? await _sendFollowingApiRedirects(
            client ?? ownedClient!,
            Uri.parse(url),
            headers: headers,
            authorization: authorization,
          )
        : await _sendBoundedApiRequest(
            client ?? ownedClient!,
            Uri.parse(url),
            headers: headers,
            authorization: authorization,
            bounds: bounds,
          );
    if (response.statusCode == 200 ||
        (allowNotModified && response.statusCode == 304)) {
      if (authorization.containsSecret(response.body)) {
        throw GithubRequestException(
          _credentialReflectedMessage,
          statusCode: response.statusCode,
          userMessageOverride: _credentialReflectedMessage,
        );
      }
      return response;
    }
    final limited = rateLimit.recordIfLimited(
      response,
      identityKey: identityKey,
    );
    final credentialRejected =
        authorization.isUser &&
        !limited &&
        (response.statusCode == 401 ||
            response.statusCode == 403 ||
            response.statusCode == 404);
    var message = credentialRejected
        ? _credentialMessage
        : 'GitHub request failed: HTTP ${response.statusCode}';
    if (limited) {
      final reset = rateLimit.resetAtFor(identityKey);
      final context = reset == null
          ? 'reset time unavailable'
          : 'resets at ${reset.toIso8601String()}';
      message = '$message (rate limit remaining: 0; $context)';
    }
    throw GithubRequestException(
      message,
      statusCode: response.statusCode,
      rateLimited: limited,
      resetAt: limited ? rateLimit.resetAtFor(identityKey) : null,
      credentialRejected: credentialRejected,
      retryAfter: _retryAfterOf(response),
    );
  } catch (error) {
    if (error is GithubRequestException) rethrow;
    if (error is RemoteServiceException) rethrow;
    if (authorization.isUser) {
      throw GithubRequestException(
        'Could not connect to GitHub. Check your connection and try again.',
        userMessageOverride: 'Check your internet connection and try again.',
      );
    }
    rethrow;
  } finally {
    ownedClient?.close();
  }
}

const _maxApiRedirects = 5;
const _redirectStatuses = {301, 302, 307, 308};

Duration? _retryAfterOf(http.Response response) {
  final seconds = int.tryParse(response.headers['retry-after']?.trim() ?? '');
  if (seconds == null || seconds <= 0 || seconds > 86400) return null;
  return Duration(seconds: seconds);
}

/// Reads one API response under [bounds] without following redirects, so a
/// bounded caller cannot be handed an unbounded or off-origin body.
///
/// Headers and body share one [ReleaseResponseLimits.timeout] budget, and
/// cleanup waits at most [releaseCleanupBound], so this returns even when the
/// injected client never completes [http.Client.send] and ignores the abort
/// signal.
Future<http.Response> _sendBoundedApiRequest(
  http.Client client,
  Uri uri, {
  required Map<String, String> headers,
  required GithubCredentialSnapshot authorization,
  required ReleaseResponseLimits bounds,
}) async {
  final abort = Completer<void>();
  final timer = Timer(bounds.timeout, () {
    if (!abort.isCompleted) abort.complete();
  });
  final stopwatch = Stopwatch()..start();
  try {
    final request =
        http.AbortableRequest('GET', uri, abortTrigger: abort.future)
          ..headers.addAll(
            githubRequestHeaders(
              uri,
              headers: headers,
              authorization: authorization,
            ),
          )
          ..followRedirects = false;
    final http.StreamedResponse response;
    try {
      final left = bounds.timeout - stopwatch.elapsed;
      if (left <= Duration.zero) {
        throw ReleaseResponseBoundsException(ReleaseResponseBound.timedOut);
      }
      response = await client
          .send(request)
          .timeout(
            left,
            onTimeout: () => throw ReleaseResponseBoundsException(
              ReleaseResponseBound.timedOut,
            ),
          );
    } on http.RequestAbortedException {
      throw ReleaseResponseBoundsException(ReleaseResponseBound.timedOut);
    }
    if (_redirectStatuses.contains(response.statusCode)) {
      await cancelBoundedStream(response.stream);
      throw GithubRequestException(
        'GitHub returned an unexpected redirect.',
        statusCode: response.statusCode,
      );
    }
    final bounded = await readBoundedResponse(
      response,
      limits: bounds,
      abort: abort,
      request: request,
      remaining: bounds.timeout - stopwatch.elapsed,
    );
    if (abort.isCompleted) {
      throw ReleaseResponseBoundsException(ReleaseResponseBound.timedOut);
    }
    return bounded;
  } finally {
    timer.cancel();
  }
}

Future<http.Response> _sendFollowingApiRedirects(
  http.Client client,
  Uri uri, {
  required Map<String, String> headers,
  required GithubCredentialSnapshot authorization,
}) async {
  for (var hop = 0; ; hop++) {
    final manual = authorization.isUser && _isGithubApiOrigin(uri);
    final request = http.Request('GET', uri)
      ..headers.addAll(
        githubRequestHeaders(
          uri,
          headers: headers,
          authorization: authorization,
        ),
      )
      ..followRedirects = !manual;
    final response = await http.Response.fromStream(await client.send(request));
    final location = response.headers['location'];
    if (!manual ||
        hop >= _maxApiRedirects ||
        !_redirectStatuses.contains(response.statusCode) ||
        location == null) {
      return response;
    }
    final next = uri.resolve(location);
    if (!_isGithubApiOrigin(next)) return response;
    uri = next;
  }
}
