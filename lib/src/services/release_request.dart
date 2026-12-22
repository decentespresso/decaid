import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:reaprime/build_info.dart';
import 'package:reaprime/src/util/remote_error.dart';

const releaseRedirectLimit = 5;

const _redirectStatuses = {301, 302, 303, 307, 308};

const _ownedHeaders = {
  'user-agent',
  'authorization',
  'proxy-authorization',
  'cookie',
};

final class ReleaseRedirectRejectedException extends http.ClientException {
  ReleaseRedirectRejectedException(Uri target)
    : super('Release redirect destination is not allowed', target);
}

final class ReleaseResponseSizeException extends http.ClientException {
  ReleaseResponseSizeException(Uri target, {this.statusCode})
    : super('Release response body exceeds the configured limit', target);

  final int? statusCode;
}

final class ReleaseResponseHeaderSizeException extends http.ClientException {
  ReleaseResponseHeaderSizeException(Uri target, {this.statusCode})
    : super('Release response headers exceed the configured limit', target);

  final int? statusCode;
}

final class ReleaseRequestCancelledException implements Exception {
  const ReleaseRequestCancelledException();

  @override
  String toString() => 'ReleaseRequestCancelledException';
}

String releaseUserAgent({String version = BuildInfo.version}) {
  final trimmed = version.trim();
  return 'Decaid/${trimmed.isEmpty ? 'unknown' : trimmed}';
}

Map<String, String> releaseRequestHeaders({
  Map<String, String> headers = const {},
  String version = BuildInfo.version,
}) => {
  for (final entry in headers.entries)
    if (!_ownedHeaders.contains(entry.key.toLowerCase()))
      entry.key: entry.value,
  'User-Agent': releaseUserAgent(version: version),
};

Future<http.StreamedResponse> releaseStreamRequest(
  http.Client client,
  Uri url, {
  String method = 'GET',
  Map<String, String> headers = const {},
  int maxRedirects = releaseRedirectLimit,
  String version = BuildInfo.version,
  bool Function(Uri current, Uri next)? redirectValidator,
  bool Function(String location)? rawRedirectValidator,
  Duration? requestTimeout,
  Duration? bodyIdleTimeout,
  int? maxResponseHeaderBytes,
  int? maxResponseBodyBytes,
  Duration? totalTimeout,
  Future<void>? totalTimeoutTrigger,
  bool cancelResponseBodyOnRejection = false,
  bool strictRedirectRejection = false,
  Future<void>? abortTrigger,
}) async {
  var target = url;
  final deadline = Completer<void>();
  var deadlineExpired = false;
  Timer? deadlineTimer;
  void expireDeadline() {
    if (deadlineExpired) return;
    deadlineExpired = true;
    if (!deadline.isCompleted) deadline.complete();
  }

  final hasDeadline = totalTimeout != null || totalTimeoutTrigger != null;
  if (totalTimeout != null) {
    if (totalTimeout <= Duration.zero) {
      expireDeadline();
    } else {
      deadlineTimer = Timer(totalTimeout, expireDeadline);
    }
  }
  if (totalTimeoutTrigger != null) {
    totalTimeoutTrigger.then<void>(
      (_) => expireDeadline(),
      onError: (Object _) => expireDeadline(),
    );
  }
  void checkDeadline() {
    if (deadlineExpired) {
      throw TimeoutException('release response total timeout');
    }
  }

  final cancellation = Completer<void>();
  if (abortTrigger != null) {
    void cancelNow() {
      if (!cancellation.isCompleted) cancellation.complete();
    }

    abortTrigger.then<void>(
      (_) => cancelNow(),
      onError: (Object _) => cancelNow(),
    );
  }
  if (abortTrigger != null || totalTimeoutTrigger != null) {
    await Future<void>.value();
    if (cancellation.isCompleted) {
      throw const ReleaseRequestCancelledException();
    }
  }
  void checkCancelled() {
    if (cancellation.isCompleted) {
      throw const ReleaseRequestCancelledException();
    }
  }

  var bodyOwnsDeadline = false;
  try {
    for (var hop = 0; ; hop++) {
      checkDeadline();
      checkCancelled();
      final requestAbort = Completer<void>();
      void abort() {
        if (!requestAbort.isCompleted) requestAbort.complete();
      }

      final request =
          http.AbortableRequest(
              method,
              target,
              abortTrigger: requestAbort.future,
            )
            ..followRedirects = false
            ..headers.addAll(
              releaseRequestHeaders(headers: headers, version: version),
            );
      var expired = false;
      try {
        final pending = client.send(request).then((response) {
          if (expired) unawaited(_cancelResponseStream(response.stream));
          return response;
        });
        final headers = requestTimeout == null
            ? pending
            : pending.timeout(
                requestTimeout,
                onTimeout: () {
                  expired = true;
                  abort();
                  throw TimeoutException('release request headers timeout');
                },
              );
        final races = <Future<http.StreamedResponse>>[headers];
        if (hasDeadline) {
          races.add(
            deadline.future.then<http.StreamedResponse>((_) {
              expired = true;
              abort();
              throw TimeoutException('release response total timeout');
            }),
          );
        }
        if (abortTrigger != null) {
          races.add(
            cancellation.future.then<http.StreamedResponse>((_) {
              expired = true;
              abort();
              throw const ReleaseRequestCancelledException();
            }),
          );
        }
        final response = races.length == 1
            ? await races.single
            : await Future.any(races);
        final headerBytes = response.headers.entries.fold<int>(
          0,
          (total, entry) => total + entry.key.length + entry.value.length,
        );
        if (maxResponseHeaderBytes != null &&
            headerBytes > maxResponseHeaderBytes) {
          await _rejectResponseStream(
            response.stream,
            cancel: cancelResponseBodyOnRejection,
          );
          throw ReleaseResponseHeaderSizeException(
            target,
            statusCode: response.statusCode,
          );
        }
        final location = response.headers['location'];
        final isRedirectStatus = _redirectStatuses.contains(
          response.statusCode,
        );
        final isRedirect = location != null && isRedirectStatus;
        if (strictRedirectRejection &&
            isRedirectStatus &&
            (location == null || location.trim().isEmpty)) {
          await _rejectResponseStream(response.stream, cancel: true);
          throw ReleaseRedirectRejectedException(target);
        }
        Uri? next;
        var mayFollowRedirect = false;
        if (isRedirect && hop < maxRedirects) {
          if (rawRedirectValidator != null && !rawRedirectValidator(location)) {
            await _rejectResponseStream(
              response.stream,
              cancel: cancelResponseBodyOnRejection,
            );
            throw ReleaseRedirectRejectedException(target);
          }
          try {
            next = target.resolve(location);
          } on FormatException {
            await _rejectResponseStream(response.stream, cancel: true);
            if (strictRedirectRejection) {
              throw ReleaseRedirectRejectedException(target);
            }
            rethrow;
          }
          if (redirectValidator != null && !redirectValidator(target, next)) {
            await _rejectResponseStream(
              response.stream,
              cancel: cancelResponseBodyOnRejection,
            );
            throw ReleaseRedirectRejectedException(target);
          }
          mayFollowRedirect =
              (next.scheme == 'http' || next.scheme == 'https') &&
              cancelResponseBodyOnRejection;
        }
        if (maxResponseBodyBytes != null &&
            !mayFollowRedirect &&
            response.contentLength != null &&
            response.contentLength! > maxResponseBodyBytes) {
          await _rejectResponseStream(
            response.stream,
            cancel: cancelResponseBodyOnRejection,
          );
          throw ReleaseResponseSizeException(
            target,
            statusCode: response.statusCode,
          );
        }
        final unsupportedScheme =
            next != null && next.scheme != 'http' && next.scheme != 'https';
        if (!isRedirect ||
            hop >= maxRedirects ||
            next == null ||
            unsupportedScheme) {
          if (!hasDeadline &&
              maxResponseBodyBytes == null &&
              bodyIdleTimeout == null) {
            return response;
          }
          bodyOwnsDeadline = true;
          return http.StreamedResponse(
            _boundedResponseStream(
              response.stream,
              target,
              deadline: hasDeadline ? deadline.future : null,
              deadlineTimer: deadlineTimer,
              maxBytes: maxResponseBodyBytes,
              idleTimeout: bodyIdleTimeout,
              statusCode: response.statusCode,
              abort: abort,
            ),
            response.statusCode,
            contentLength: response.contentLength,
            request: response.request,
            headers: response.headers,
            isRedirect: response.isRedirect,
            persistentConnection: response.persistentConnection,
            reasonPhrase: response.reasonPhrase,
          );
        }
        final rejected = _rejectResponseStream(
          response.stream,
          cancel: cancelResponseBodyOnRejection,
        );
        if (!hasDeadline) {
          await rejected;
        } else {
          await Future.any<void>([
            rejected,
            deadline.future.then<void>((_) {
              throw TimeoutException('release response total timeout');
            }),
          ]);
        }
        checkDeadline();
        checkCancelled();
        if (target.scheme == 'https' && next.scheme != 'https') {
          throw http.ClientException(
            'Refusing to follow an insecure redirect to $next',
            target,
          );
        }
        target = next;
      } catch (_) {
        abort();
        rethrow;
      }
    }
  } finally {
    if (!bodyOwnsDeadline) deadlineTimer?.cancel();
  }
}

Stream<List<int>> _boundedResponseStream(
  Stream<List<int>> stream,
  Uri target, {
  required Future<void>? deadline,
  required Timer? deadlineTimer,
  required int? maxBytes,
  Duration? idleTimeout,
  required int statusCode,
  required void Function() abort,
}) {
  late final StreamController<List<int>> controller;
  StreamSubscription<List<int>>? subscription;
  var finished = false;
  var length = 0;
  Timer? idleTimer;
  Future<void>? cancellation;
  Future<void> cancelBody() => cancellation ??= subscription == null
      ? _cancelResponseStream(stream)
      : _cancelSubscription(subscription!);

  void stopTimers() {
    deadlineTimer?.cancel();
    idleTimer?.cancel();
    idleTimer = null;
  }

  void fail(Object error, [StackTrace? stack]) {
    if (finished) return;
    finished = true;
    stopTimers();
    abort();
    unawaited(cancelBody());
    controller.addError(error, stack);
    unawaited(controller.close());
  }

  void resetIdle() {
    final timeout = idleTimeout;
    if (timeout == null || finished) return;
    idleTimer?.cancel();
    idleTimer = Timer(timeout, () {
      if (!finished) fail(TimeoutException('release response idle timeout'));
    });
  }

  controller = StreamController<List<int>>(
    onListen: () {
      if (finished) return;
      resetIdle();
      subscription = stream.listen(
        (chunk) {
          if (finished) return;
          length += chunk.length;
          if (maxBytes != null && length > maxBytes) {
            fail(ReleaseResponseSizeException(target, statusCode: statusCode));
            return;
          }
          if (chunk.isNotEmpty) resetIdle();
          controller.add(chunk);
        },
        onError: (Object error, StackTrace stack) => fail(error, stack),
        onDone: () {
          if (finished) return;
          finished = true;
          stopTimers();
          unawaited(controller.close());
        },
      );
    },
    onPause: () {
      idleTimer?.cancel();
      idleTimer = null;
      subscription?.pause();
    },
    onResume: () {
      resetIdle();
      subscription?.resume();
    },
    onCancel: () {
      finished = true;
      stopTimers();
      return cancelBody();
    },
  );
  if (deadline != null) {
    unawaited(
      deadline.then<void>((_) {
        if (!finished) {
          fail(TimeoutException('release response total timeout'));
        }
      }),
    );
  }
  return controller.stream;
}

Future<void> _cancelSubscription(
  StreamSubscription<List<int>> subscription,
) async {
  try {
    await subscription.cancel().timeout(const Duration(milliseconds: 100));
  } catch (_) {}
}

Future<void> _cancelResponseStream(Stream<List<int>> stream) async {
  await _cancelSubscription(stream.listen(null, onError: (Object _) {}));
}

Future<void> _rejectResponseStream(
  Stream<List<int>> stream, {
  required bool cancel,
}) async {
  if (cancel) {
    await _cancelResponseStream(stream);
  } else {
    await stream.drain<void>();
  }
}

Future<http.Response> releaseGet(
  String url, {
  http.Client? client,
  Map<String, String> headers = const {},
  int maxRedirects = releaseRedirectLimit,
}) => _bufferedReleaseRequest(
  url,
  method: 'GET',
  client: client,
  headers: headers,
  maxRedirects: maxRedirects,
);

Future<http.Response> releaseHead(
  String url, {
  http.Client? client,
  Map<String, String> headers = const {},
  int maxRedirects = releaseRedirectLimit,
}) => _bufferedReleaseRequest(
  url,
  method: 'HEAD',
  client: client,
  headers: headers,
  maxRedirects: maxRedirects,
);

Future<http.Response> _bufferedReleaseRequest(
  String url, {
  required String method,
  required int maxRedirects,
  http.Client? client,
  Map<String, String> headers = const {},
}) async {
  final ownedClient = client == null ? http.Client() : null;
  try {
    final response = await releaseStreamRequest(
      ownedClient ?? client!,
      Uri.parse(url),
      method: method,
      headers: headers,
      maxRedirects: maxRedirects,
    );
    return await http.Response.fromStream(response);
  } finally {
    ownedClient?.close();
  }
}

/// Byte and time bounds for a caller that cannot buffer an arbitrary response.
final class ReleaseResponseLimits {
  const ReleaseResponseLimits({required this.maxBytes, required this.timeout})
    : assert(maxBytes > 0),
      assert(timeout > Duration.zero);

  final int maxBytes;
  final Duration timeout;
}

enum ReleaseResponseBound { bodyTooLarge, timedOut }

/// Longest a cleanup step (cancelling a stalled stream) may wait after a
/// request's own bound is used up, so a transport that ignores cancellation
/// cannot hold a bounded caller past its documented return bound.
const Duration releaseCleanupBound = Duration(milliseconds: 200);

/// A bounded read stopped before the response was complete.
final class ReleaseResponseBoundsException extends RemoteServiceException {
  ReleaseResponseBoundsException(this.reason)
    : super(
        0,
        reason == ReleaseResponseBound.timedOut
            ? 'GitHub took too long to respond. Try again later.'
            : 'GitHub returned more data than expected. Try again later.',
      );

  final ReleaseResponseBound reason;

  @override
  String toString() => 'ReleaseResponseBoundsException(${reason.name})';
}

/// Reads a streamed response without buffering past [limits], cancelling the
/// read on the byte or time bound instead of finishing it.
///
/// [remaining] is the time left in the caller's request budget, so a body is
/// not given a second full timeout after headers have been acquired; it
/// defaults to [ReleaseResponseLimits.timeout]. Cleanup after the read waits at
/// most [releaseCleanupBound].
Future<http.Response> readBoundedResponse(
  http.StreamedResponse response, {
  required ReleaseResponseLimits limits,
  required Completer<void> abort,
  required http.BaseRequest request,
  Duration? remaining,
}) async {
  final budget = remaining ?? limits.timeout;
  final declaredLength = response.contentLength;
  if (declaredLength != null && declaredLength > limits.maxBytes) {
    await cancelBoundedStream(response.stream);
    throw ReleaseResponseBoundsException(ReleaseResponseBound.bodyTooLarge);
  }

  final stopwatch = Stopwatch()..start();
  final bytes = BytesBuilder(copy: false);
  final iterator = StreamIterator<List<int>>(response.stream);
  final stop = abort.future.then<(bool, bool)>((_) => (true, false));
  try {
    while (true) {
      final left = budget - stopwatch.elapsed;
      if (left <= Duration.zero || abort.isCompleted) {
        throw ReleaseResponseBoundsException(ReleaseResponseBound.timedOut);
      }
      final (
        stopped,
        hasNext,
      ) = await Future.any<(bool, bool)>([
        iterator.moveNext().then<(bool, bool)>((value) => (false, value)),
        stop,
      ]).timeout(
        left,
        onTimeout: () =>
            throw ReleaseResponseBoundsException(ReleaseResponseBound.timedOut),
      );
      if (stopped) {
        throw ReleaseResponseBoundsException(ReleaseResponseBound.timedOut);
      }
      if (!hasNext) break;
      final chunk = iterator.current;
      if (bytes.length + chunk.length > limits.maxBytes) {
        throw ReleaseResponseBoundsException(ReleaseResponseBound.bodyTooLarge);
      }
      bytes.add(chunk);
    }
  } on http.RequestAbortedException {
    _abortNow(abort);
    throw ReleaseResponseBoundsException(ReleaseResponseBound.timedOut);
  } on TimeoutException {
    _abortNow(abort);
    throw ReleaseResponseBoundsException(ReleaseResponseBound.timedOut);
  } on ReleaseResponseBoundsException {
    _abortNow(abort);
    rethrow;
  } finally {
    final left = budget - stopwatch.elapsed;
    await _cancelIterator(
      iterator,
      left <= Duration.zero || left > releaseCleanupBound
          ? releaseCleanupBound
          : left,
    );
  }

  return http.Response.bytes(
    bytes.takeBytes(),
    response.statusCode,
    headers: response.headers,
    request: request,
  );
}

/// Fetches a public release asset anonymously, following only bounded HTTPS
/// redirects to [allowedHosts] and reading at most [limits.maxBytes].
///
/// Credentials are stripped from every hop, matching [releaseStreamRequest].
///
/// [abortTrigger] is the opt-in caller cancellation: completing it aborts the
/// request and the bounded read exactly as the timeout does, so a caller that
/// passes one must tell its own cancellation apart from
/// [ReleaseResponseBound.timedOut]. Callers that pass none keep the previous
/// behaviour, where only the timeout aborts. Cancellation also ends a request
/// whose headers have not arrived yet, even when the client ignores the abort
/// carried by the [http.AbortableRequest], so a stalled response header cannot
/// hold a cancelled caller.
Future<http.Response> releaseBoundedGet(
  http.Client client,
  Uri url, {
  Map<String, String> headers = const {},
  required Set<String> allowedHosts,
  required ReleaseResponseLimits limits,
  int maxRedirects = releaseRedirectLimit,
  Future<void>? abortTrigger,
}) async {
  final abort = Completer<void>();
  final timer = Timer(limits.timeout, () {
    if (!abort.isCompleted) abort.complete();
  });
  abortTrigger?.then<void>(
    (_) => _abortNow(abort),
    onError: (Object _) => _abortNow(abort),
  );
  final stopwatch = Stopwatch()..start();
  try {
    var target = url;
    for (var hop = 0; ; hop++) {
      _requireAllowedUrl(target, allowedHosts);
      final left = limits.timeout - stopwatch.elapsed;
      if (left <= Duration.zero) {
        throw ReleaseResponseBoundsException(ReleaseResponseBound.timedOut);
      }
      final request =
          http.AbortableRequest('GET', target, abortTrigger: abort.future)
            ..followRedirects = false
            ..headers.addAll(releaseRequestHeaders(headers: headers));
      final http.StreamedResponse response;
      try {
        response =
            await Future.any<http.StreamedResponse>([
              client.send(request),
              abort.future.then<http.StreamedResponse>(
                (_) => throw ReleaseResponseBoundsException(
                  ReleaseResponseBound.timedOut,
                ),
              ),
            ]).timeout(
              left,
              onTimeout: () => throw ReleaseResponseBoundsException(
                ReleaseResponseBound.timedOut,
              ),
            );
      } on http.RequestAbortedException {
        throw ReleaseResponseBoundsException(ReleaseResponseBound.timedOut);
      }
      final location = response.headers['location'];
      if (hop >= maxRedirects ||
          location == null ||
          !_redirectStatuses.contains(response.statusCode)) {
        return await readBoundedResponse(
          response,
          limits: limits,
          abort: abort,
          request: request,
          remaining: limits.timeout - stopwatch.elapsed,
        );
      }
      final Uri next;
      try {
        next = target.resolve(location);
      } on FormatException {
        await cancelBoundedStream(response.stream);
        throw http.ClientException(
          'Refusing to follow an unparsable asset redirect',
          target,
        );
      }
      await cancelBoundedStream(response.stream);
      _requireAllowedUrl(next, allowedHosts);
      target = next;
    }
  } finally {
    timer.cancel();
  }
}

void _requireAllowedUrl(Uri uri, Set<String> allowedHosts) {
  final allowed =
      uri.scheme == 'https' &&
      uri.port == 443 &&
      uri.userInfo.isEmpty &&
      allowedHosts.contains(uri.host.toLowerCase());
  if (!allowed) {
    throw http.ClientException('Refusing to request $uri', uri);
  }
}

/// Cancels [stream] without letting a transport that ignores cancellation hold
/// the caller longer than [releaseCleanupBound].
///
/// Cancelling needs a subscription: a [StreamIterator] that never read would
/// leave the transport running, so this subscribes once and cancels it at once.
Future<void> cancelBoundedStream(http.ByteStream stream) async {
  try {
    await stream
        .listen(null, onError: (Object _) {}, cancelOnError: false)
        .cancel()
        .timeout(releaseCleanupBound);
  } catch (_) {
    // A read that cannot be cancelled promptly must not fail the caller with a
    // transport error it has no way to act on.
  }
}

Future<void> _cancelIterator(
  StreamIterator<List<int>> iterator,
  Duration wait,
) async {
  try {
    await iterator.cancel().timeout(wait);
  } catch (_) {
    // The read is already finished or aborted; cancelling it cannot fail the
    // caller with a transport error it has no way to act on.
  }
}

void _abortNow(Completer<void> abort) {
  if (!abort.isCompleted) abort.complete();
}
