import 'dart:async';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:reaprime/build_info.dart';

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
  int? maxResponseHeaderBytes,
  int? maxResponseBodyBytes,
  Duration? totalTimeout,
  bool cancelResponseBodyOnRejection = false,
}) async {
  var target = url;
  final deadline = totalTimeout == null ? null : clock.now().add(totalTimeout);
  void checkDeadline() {
    if (deadline != null && !clock.now().isBefore(deadline)) {
      throw TimeoutException('release response total timeout');
    }
  }

  for (var hop = 0; ; hop++) {
    checkDeadline();
    final requestAbort = Completer<void>();
    void abort() {
      if (!requestAbort.isCompleted) requestAbort.complete();
    }

    final request =
        http.AbortableRequest(method, target, abortTrigger: requestAbort.future)
          ..followRedirects = false
          ..headers.addAll(
            releaseRequestHeaders(headers: headers, version: version),
          );
    final remaining = deadline?.difference(clock.now());
    final timeout = remaining == null || requestTimeout == null
        ? remaining ?? requestTimeout
        : remaining < requestTimeout
        ? remaining
        : requestTimeout;
    var expired = false;
    try {
      final pending = client.send(request).then((response) {
        if (expired) unawaited(_cancelResponseStream(response.stream));
        return response;
      });
      final response = timeout == null
          ? await pending
          : await pending.timeout(
              timeout,
              onTimeout: () {
                expired = true;
                abort();
                throw TimeoutException('release request headers timeout');
              },
            );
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
        throw http.ClientException(
          'Release response headers exceed the configured limit',
          target,
        );
      }
      final location = response.headers['location'];
      final isRedirect =
          location != null && _redirectStatuses.contains(response.statusCode);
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
        next = target.resolve(location);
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
      if (!isRedirect || hop >= maxRedirects || next == null) {
        if (deadline == null && maxResponseBodyBytes == null) return response;
        return http.StreamedResponse(
          _boundedResponseStream(
            response.stream,
            target,
            deadline: deadline,
            maxBytes: maxResponseBodyBytes,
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
      if (next.scheme != 'http' && next.scheme != 'https') return response;
      final rejected = _rejectResponseStream(
        response.stream,
        cancel: cancelResponseBodyOnRejection,
      );
      if (deadline == null) {
        await rejected;
      } else {
        await rejected.timeout(deadline.difference(clock.now()));
      }
      checkDeadline();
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
}

Stream<List<int>> _boundedResponseStream(
  Stream<List<int>> stream,
  Uri target, {
  required DateTime? deadline,
  required int? maxBytes,
  required int statusCode,
  required void Function() abort,
}) {
  late final StreamController<List<int>> controller;
  StreamSubscription<List<int>>? subscription;
  Timer? timer;
  var finished = false;
  var length = 0;
  Future<void>? cancellation;
  Future<void> cancelBody() => cancellation ??= subscription == null
      ? _cancelResponseStream(stream)
      : _cancelSubscription(subscription!);

  void fail(Object error, [StackTrace? stack]) {
    if (finished) return;
    finished = true;
    timer?.cancel();
    abort();
    unawaited(cancelBody());
    controller.addError(error, stack);
    unawaited(controller.close());
  }

  controller = StreamController<List<int>>(
    onListen: () {
      if (finished) return;
      subscription = stream.listen(
        (chunk) {
          if (finished) return;
          length += chunk.length;
          if (maxBytes != null && length > maxBytes) {
            fail(ReleaseResponseSizeException(target, statusCode: statusCode));
            return;
          }
          controller.add(chunk);
        },
        onError: (Object error, StackTrace stack) => fail(error, stack),
        onDone: () {
          if (finished) return;
          finished = true;
          timer?.cancel();
          unawaited(controller.close());
        },
      );
    },
    onPause: () => subscription?.pause(),
    onResume: () => subscription?.resume(),
    onCancel: () {
      finished = true;
      timer?.cancel();
      return cancelBody();
    },
  );
  if (deadline != null) {
    timer = Timer(deadline.difference(clock.now()), () {
      fail(TimeoutException('release response total timeout'));
    });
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
