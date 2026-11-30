part of '../webserver_service.dart';

final class AppEventsHandler {
  AppEventsHandler({required this.controller, required this.events}) {
    controller.addCommitListener(_onCommit);
  }

  static const String path = '/ws/v1/app/events';

  final WorkflowController controller;
  final AppEventsService events;
  final Set<void Function({bool closeSocket})> _connections = {};
  bool _disposed = false;

  @visibleForTesting
  void Function()? onDetached;

  void addRoutes(RouterPlus app) {
    app.get(path, (Request request) {
      return admittedWebSocketHandler(handleConnection)(request);
    });
  }

  void _onCommit(WorkflowCommit commit) {
    if (_disposed || !events.hasSubscribers) return;
    events.publish(
      event: AppEventNames.workflowUpdated,
      data: {'revision': commit.revision, 'workflow': commit.workflow.toJson()},
    );
  }

  @visibleForTesting
  void handleConnection(WebSocketChannel socket, String? protocol) {
    if (_disposed) {
      unawaited(socket.sink.close());
      return;
    }

    StreamSubscription<dynamic>? inbound;
    void Function()? detach;
    late final void Function({bool closeSocket}) teardown;
    var closed = false;

    void send(String frame) {
      if (closed) return;
      try {
        socket.sink.add(frame);
      } catch (error, stackTrace) {
        log.warning('App events socket write failed', error, stackTrace);
        teardown(closeSocket: true);
      }
    }

    teardown = ({bool closeSocket = false}) {
      if (closed) return;
      closed = true;
      detach?.call();
      detach = null;
      _connections.remove(teardown);
      final subscription = inbound;
      inbound = null;
      subscription?.cancel();
      onDetached?.call();
      if (!closeSocket) return;
      try {
        unawaited(socket.sink.close());
      } catch (error, stackTrace) {
        log.fine('App events socket already closed', error, stackTrace);
      }
    };

    detach = events.subscribe(send);
    _connections.add(teardown);
    try {
      send(_snapshotFrame());
      if (closed) return;
      inbound = socket.stream.listen(
        (_) {},
        onDone: teardown,
        onError: (Object error, StackTrace stackTrace) {
          log.fine('App events socket error', error, stackTrace);
          teardown(closeSocket: true);
        },
      );
    } catch (error, stackTrace) {
      log.warning(
        'App events setup failed; closing the socket',
        error,
        stackTrace,
      );
      teardown(closeSocket: true);
    }
  }

  String _snapshotFrame() => AppEventsService.encodeEvent(
    event: AppEventNames.workflowSnapshot,
    data: {
      'revision': controller.revision,
      'workflow': controller.currentWorkflow.toJson(),
    },
  );

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    controller.removeCommitListener(_onCommit);
    for (final teardown in List.of(_connections)) {
      teardown(closeSocket: true);
    }
    _connections.clear();
  }
}
