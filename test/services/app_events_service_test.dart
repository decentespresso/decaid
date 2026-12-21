import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/app_events_service.dart';

String _eventOf(String frame) =>
    (jsonDecode(frame) as Map<String, dynamic>)['event'] as String;

void main() {
  test('a nested publish keeps one frame order for every subscriber', () {
    final service = AppEventsService();
    final first = <String>[];
    final second = <String>[];
    final detachFirst = service.subscribe((frame) {
      first.add(_eventOf(frame));
      if (_eventOf(frame) == AppEventNames.webuiServerReady) {
        service.publish(event: AppEventNames.workflowUpdated);
      }
    });
    final detachSecond = service.subscribe(
      (frame) => second.add(_eventOf(frame)),
    );
    addTearDown(detachFirst);
    addTearDown(detachSecond);

    service.publish(event: AppEventNames.webuiServerReady);

    expect(first, [
      AppEventNames.webuiServerReady,
      AppEventNames.workflowUpdated,
    ]);
    expect(second, [
      AppEventNames.webuiServerReady,
      AppEventNames.workflowUpdated,
    ]);
  });

  test('a nested publish from a later subscriber shares one occurrence', () {
    final service = AppEventsService();
    final first = <String>[];
    final second = <String>[];
    final frames = <String>[];
    final detachFirst = service.subscribe((frame) {
      first.add(frame);
    });
    final detachSecond = service.subscribe((frame) {
      second.add(_eventOf(frame));
      frames.add(frame);
      if (_eventOf(frame) == AppEventNames.webuiServerReady) {
        service.publish(event: AppEventNames.workflowUpdated);
      }
    });
    addTearDown(detachFirst);
    addTearDown(detachSecond);

    service.publish(event: AppEventNames.webuiServerReady);

    expect(second, [
      AppEventNames.webuiServerReady,
      AppEventNames.workflowUpdated,
    ]);
    expect(first.map(_eventOf), second);
    expect(frames.first, isNot(frames.last));
  });
}
