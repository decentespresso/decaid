import 'dart:convert';

import 'package:logging/logging.dart';
import 'package:uuid/uuid.dart';

abstract final class AppEventNames {
  static const String workflowSnapshot = 'workflow.snapshot';
  static const String workflowUpdated = 'workflow.updated';
  static const String webuiServerReady = 'webui.server.ready';
  static const String webuiServerStopped = 'webui.server.stopped';

  static const List<String> values = [
    workflowSnapshot,
    workflowUpdated,
    webuiServerReady,
    webuiServerStopped,
  ];
}

final class AppEventsService {
  static const int envelopeVersion = 1;

  static final Uuid _uuid = Uuid();

  final Logger _log = Logger('AppEventsService');
  final Set<void Function(String frame)> _subscribers = {};
  final List<String> _pendingFrames = [];
  bool _draining = false;

  int get subscriberCount => _subscribers.length;

  bool get hasSubscribers => _subscribers.isNotEmpty;

  void Function() subscribe(void Function(String frame) send) {
    _subscribers.add(send);
    var attached = true;
    return () {
      if (!attached) return;
      attached = false;
      _subscribers.remove(send);
    };
  }

  void publish({required String event, Map<String, Object?>? data}) {
    if (_subscribers.isEmpty) return;
    _pendingFrames.add(encodeEvent(event: event, data: data));
    if (_draining) return;
    _draining = true;
    try {
      while (_pendingFrames.isNotEmpty) {
        final frame = _pendingFrames.removeAt(0);
        for (final send in List<void Function(String)>.of(_subscribers)) {
          try {
            send(frame);
          } catch (error, stackTrace) {
            _log.warning(
              'App event subscriber failed; detaching it',
              error,
              stackTrace,
            );
            _subscribers.remove(send);
          }
        }
      }
    } finally {
      _draining = false;
    }
  }

  static String encodeEvent({
    required String event,
    Map<String, Object?>? data,
  }) => jsonEncode({
    'version': envelopeVersion,
    'id': _uuid.v4(),
    'event': event,
    'timestamp': DateTime.now().toUtc().toIso8601String(),
    'data': ?data,
  });
}
