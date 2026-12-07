import 'dart:async';
import 'dart:io' show File;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_controller.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_system_ui.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_view.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

final _popScopeFinder = find.byWidgetPredicate((widget) => widget is PopScope);

class _RecordingChannel extends OnboardingSystemUiChannel {
  final List<String> methods = <String>[];
  final List<int> tokens = <int>[];
  final List<String> order = <String>[];
  Completer<void>? pending;
  Object? failure;

  List<String> get calls => methods;

  @override
  Future<void> begin(int token) => _record('begin', token);

  @override
  Future<void> end(int token) => _record('end', token);

  @override
  Future<void> reapply(int token) => _record('reapply', token);

  Future<void> _record(String method, int token) {
    methods.add(method);
    tokens.add(token);
    order.add(method);
    final error = failure;
    if (error != null) return Future<void>.error(error);
    final gate = pending;
    if (gate != null) return gate.future;
    return Future<void>.value();
  }
}

class _PolicyPort extends OnboardingSystemUiChannel {
  _PolicyPort(this.events);

  final List<String> events;
  final List<int> tokens = <int>[];
  bool hidden = false;

  @override
  Future<void> begin(int token) async {
    hidden = true;
    tokens.add(token);
    events.add('begin');
  }

  @override
  Future<void> end(int token) async {
    hidden = false;
    tokens.add(token);
    events.add('end');
  }

  @override
  Future<void> reapply(int token) async {
    hidden = true;
    tokens.add(token);
    events.add('reapply');
  }
}

Route<void> _coverRoute() =>
    MaterialPageRoute<void>(builder: (context) => const Scaffold());

class _FakeElapsedClock {
  _FakeElapsedClock(WidgetTester tester)
    : _binding = tester.binding,
      _origin = tester.binding.clock.now();

  final TestWidgetsFlutterBinding _binding;
  final DateTime _origin;

  Duration get elapsed => _binding.clock.now().difference(_origin);

  Duration read() => elapsed;
}

class _CooldownAndroidChannel extends OnboardingSystemUiChannel {
  _CooldownAndroidChannel(this.clock);

  final _FakeElapsedClock clock;

  final List<String> methods = <String>[];
  final List<String> applied = <String>[];
  final List<String> rejected = <String>[];
  int? token;
  Duration? imeDismissedAt;
  bool hidden = false;

  void imeDismissed() => imeDismissedAt = clock.elapsed;

  @override
  Future<void> begin(int token) async {
    methods.add('begin');
    this.token = token;
    _requestHide('begin');
  }

  @override
  Future<void> end(int token) async {
    methods.add('end');
    if (this.token != token) return;
    this.token = null;
    hidden = false;
    applied.add('end');
  }

  @override
  Future<void> reapply(int token) async {
    methods.add('reapply');
    if (this.token != token) return;
    _requestHide('reapply');
  }

  void _requestHide(String method) {
    final dismissed = imeDismissedAt;
    final inCooldown =
        dismissed != null &&
        clock.elapsed - dismissed < OnboardingSystemUi.keyboardReapplyFloor;
    if (inCooldown) {
      rejected.add(method);
      return;
    }
    hidden = true;
    applied.add(method);
  }
}

void _recordSystemChromeMode(
  List<String> events,
  void Function(String mode) onMode,
) {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method != 'SystemChrome.setEnabledSystemUIMode') return null;
    final mode = call.arguments! as String;
    events.add(mode);
    onMode(mode);
    return null;
  });
  addTearDown(() {
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });
}

class _SkinPolicyRoute extends StatefulWidget {
  const _SkinPolicyRoute();

  @override
  State<_SkinPolicyRoute> createState() => _SkinPolicyRouteState();
}

class _SkinPolicyRouteState extends State<_SkinPolicyRoute> {
  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  @override
  void dispose() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: Text('skin policy route'));
}

OnboardingStep _step({
  String id = 'welcome',
  String label = 'welcome step',
  bool failVisibility = false,
}) => OnboardingStep(
  id: id,
  shouldShow: () async {
    if (failVisibility) throw StateError('visibility unavailable');
    return true;
  },
  builder: (_) => Text(label),
);

OnboardingStep _legacyStep() => OnboardingStep(
  id: 'legacy',
  shouldShow: () async => true,
  builder: (_) => const Scaffold(
    body: TextField(decoration: InputDecoration(labelText: 'legacy step')),
  ),
);

Future<OnboardingController> _mounted(
  WidgetTester tester, {
  required OnboardingSystemUi systemUi,
  OnboardingController? controller,
  VoidCallback? onComplete,
}) async {
  final active =
      controller ?? OnboardingController(steps: <OnboardingStep>[_step()]);
  addTearDown(active.dispose);
  await active.initialize();
  await tester.pumpWidget(
    ShadApp(
      home: OnboardingView(
        controller: active,
        systemUi: systemUi,
        onComplete: onComplete,
      ),
    ),
  );
  await tester.pump();
  return active;
}

class _PlatformRecorder {
  final List<MethodCall> calls = <MethodCall>[];

  List<String> get systemChromeCalls => calls
      .map((call) => call.method)
      .where((method) => method.startsWith('SystemChrome.setEnabled'))
      .toList();
}

_PlatformRecorder _recordPlatform(WidgetTester tester) {
  final recorder = _PlatformRecorder();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    recorder.calls.add(call);
    return null;
  });
  addTearDown(() {
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });
  return recorder;
}

void main() {
  testWidgets('a non-Android host issues no system-UI call', (tester) async {
    final channel = _RecordingChannel();
    final systemUi = OnboardingSystemUi(channel: channel, isAndroid: false);
    final controller = await _mounted(tester, systemUi: systemUi);

    expect(channel.calls, isEmpty);
    expect(systemUi.begin(), isNull);

    await controller.advance();
    await tester.pump();
    expect(channel.calls, isEmpty);
  });

  testWidgets('the host default platform is inert', (tester) async {
    final systemUi = OnboardingSystemUi();
    addTearDown(systemUi.dispose);

    expect(systemUi.begin(), isNull);
  });

  testWidgets('entering onboarding asks for the bar once and not via Dart '
      'SystemChrome', (tester) async {
    final platform = _recordPlatform(tester);
    final channel = _RecordingChannel();
    final systemUi = OnboardingSystemUi(channel: channel, isAndroid: true);
    await _mounted(tester, systemUi: systemUi);

    expect(channel.calls, <String>['begin']);
    expect(channel.tokens.single, greaterThan(0));
    expect(platform.systemChromeCalls, isEmpty);
  });

  testWidgets('every onboarding branch acquires once and step changes do not '
      're-acquire', (tester) async {
    final channel = _RecordingChannel();
    final systemUi = OnboardingSystemUi(channel: channel, isAndroid: true);
    final controller = OnboardingController(
      steps: <OnboardingStep>[_legacyStep(), _step()],
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      ShadApp(
        home: OnboardingView(controller: controller, systemUi: systemUi),
      ),
    );
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(channel.calls, <String>['begin']);

    await controller.initialize();
    await tester.pump();
    expect(find.text('legacy step'), findsOneWidget);
    expect(channel.calls, <String>['begin']);

    await controller.advance();
    await tester.pump();
    expect(find.text('welcome step'), findsOneWidget);
    expect(channel.calls, <String>['begin']);
  });

  testWidgets('the recovery branch keeps the acquisition and Back ownership', (
    tester,
  ) async {
    final channel = _RecordingChannel();
    final systemUi = OnboardingSystemUi(channel: channel, isAndroid: true);
    final controller = OnboardingController(
      steps: <OnboardingStep>[_step(failVisibility: true)],
    );
    addTearDown(controller.dispose);
    await controller.initialize();

    await tester.pumpWidget(
      ShadApp(
        home: OnboardingView(controller: controller, systemUi: systemUi),
      ),
    );
    await tester.pump();

    expect(find.byKey(OnboardingView.retryButtonKey), findsOneWidget);
    expect(channel.calls, <String>['begin']);
    expect(_popScopeFinder, findsOneWidget);
  });

  testWidgets('a user reveal and its auto-hide are left to the OS', (
    tester,
  ) async {
    final channel = _RecordingChannel();
    final systemUi = OnboardingSystemUi(channel: channel, isAndroid: true);
    await _mounted(tester, systemUi: systemUi);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(seconds: 5));

    expect(channel.calls, <String>['begin']);
  });

  testWidgets('dismissing the keyboard re-applies once after the cooldown', (
    tester,
  ) async {
    final channel = _RecordingChannel();
    final systemUi = OnboardingSystemUi(channel: channel, isAndroid: true);
    await _mounted(tester, systemUi: systemUi);

    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await tester.pump();
    expect(channel.calls, <String>['begin']);

    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    expect(channel.calls, <String>['begin']);

    await tester.pump(const Duration(milliseconds: 1099));
    expect(channel.calls, <String>['begin']);

    await tester.pump(const Duration(milliseconds: 2));
    expect(channel.calls, <String>['begin', 'reapply']);
    expect(channel.tokens.last, channel.tokens.first);

    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump(const Duration(seconds: 2));
    expect(channel.calls, <String>['begin', 'reapply']);
  });

  testWidgets('a keyboard already visible at mount re-applies once after it is '
      'dismissed', (tester) async {
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    addTearDown(tester.view.resetViewInsets);
    final channel = _RecordingChannel();
    final systemUi = OnboardingSystemUi(channel: channel, isAndroid: true);
    await _mounted(tester, systemUi: systemUi);

    expect(channel.calls, <String>['begin']);
    await tester.pump(const Duration(seconds: 3));
    expect(channel.calls, <String>['begin']);

    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1099));
    expect(channel.calls, <String>['begin']);

    await tester.pump(const Duration(milliseconds: 2));
    expect(channel.calls, <String>['begin', 'reapply']);
    expect(channel.tokens.last, channel.tokens.first);

    await tester.pump(const Duration(seconds: 2));
    expect(channel.calls, <String>['begin', 'reapply']);
  });

  testWidgets('a covering route cancels the re-apply of an initial keyboard', (
    tester,
  ) async {
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    addTearDown(tester.view.resetViewInsets);
    final channel = _RecordingChannel();
    final systemUi = OnboardingSystemUi(channel: channel, isAndroid: true);
    await _mounted(tester, systemUi: systemUi);

    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push(MaterialPageRoute<void>(builder: (_) => const Scaffold()));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));

    expect(channel.calls, <String>['begin', 'end']);
  });

  testWidgets('a keyboard that is still up after the cooldown is not fought', (
    tester,
  ) async {
    final channel = _RecordingChannel();
    final systemUi = OnboardingSystemUi(channel: channel, isAndroid: true);
    await _mounted(tester, systemUi: systemUi);

    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(channel.calls, <String>['begin']);

    systemUi.setKeyboardVisible(true);
    await tester.pump(const Duration(seconds: 3));
    expect(channel.calls, <String>['begin']);
  });

  testWidgets(
    'a pause suspends the pending keyboard re-apply and the resume recovers it',
    (tester) async {
      final clock = _FakeElapsedClock(tester);
      final channel = _CooldownAndroidChannel(clock);
      final systemUi = OnboardingSystemUi(
        channel: channel,
        isAndroid: true,
        clock: clock.read,
      );
      await _mounted(tester, systemUi: systemUi);

      tester.view.viewInsets = const FakeViewPadding(bottom: 320);
      addTearDown(tester.view.resetViewInsets);
      await tester.pump();
      channel.imeDismissed();
      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pump();
      expect(channel.methods, <String>['begin']);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 3));
      expect(channel.methods, <String>[
        'begin',
      ], reason: 'a paused view must not attempt a hide ${channel.rejected}');

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(
        channel.methods,
        <String>['begin', 'reapply'],
        reason:
            'the retained cooldown must recover on resume ${channel.rejected}',
      );
      expect(channel.hidden, isTrue);
    },
  );

  testWidgets('a covering route releases the bar and the return re-acquires', (
    tester,
  ) async {
    final channel = _RecordingChannel();
    final systemUi = OnboardingSystemUi(channel: channel, isAndroid: true);
    await _mounted(tester, systemUi: systemUi);
    expect(channel.calls, <String>['begin']);

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push(MaterialPageRoute<void>(builder: (_) => const Scaffold()));
    await tester.pumpAndSettle();
    expect(channel.calls, <String>['begin', 'end']);

    navigator.pop();
    await tester.pumpAndSettle();
    expect(channel.calls, <String>['begin', 'end', 'begin', 'reapply']);
    expect(channel.tokens.last, channel.tokens[2]);
    expect(channel.tokens[2], isNot(channel.tokens.first));
  });

  testWidgets('a covering route cancels the pending keyboard re-apply', (
    tester,
  ) async {
    final channel = _RecordingChannel();
    final systemUi = OnboardingSystemUi(channel: channel, isAndroid: true);
    await _mounted(tester, systemUi: systemUi);

    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await tester.pump();
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push(MaterialPageRoute<void>(builder: (_) => const Scaffold()));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));

    expect(channel.calls, <String>['begin', 'end']);
  });

  testWidgets(
    'a rapid cover and return recovers the keyboard hide after the cooldown',
    (tester) async {
      final clock = _FakeElapsedClock(tester);
      final channel = _CooldownAndroidChannel(clock);
      final systemUi = OnboardingSystemUi(
        channel: channel,
        isAndroid: true,
        clock: clock.read,
      );
      await _mounted(tester, systemUi: systemUi);
      expect(channel.hidden, isTrue, reason: 'entering ${channel.methods}');

      tester.view.viewInsets = const FakeViewPadding(bottom: 320);
      addTearDown(tester.view.resetViewInsets);
      await tester.pump(const Duration(milliseconds: 50));

      final dismissed = clock.elapsed;
      channel.imeDismissed();
      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pump();

      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      navigator.push(_coverRoute());
      await tester.pump(const Duration(milliseconds: 50));
      expect(channel.hidden, isFalse, reason: 'covered ${channel.methods}');

      navigator.pop();
      await tester.pumpAndSettle();

      final deadline = dismissed + OnboardingSystemUi.keyboardReapplyFloor;
      expect(
        clock.elapsed,
        lessThan(deadline),
        reason: 'the return must land inside the cooldown',
      );
      expect(
        channel.hidden,
        isFalse,
        reason: 'an early hide inside the cooldown ${channel.applied}',
      );

      await tester.pump(
        deadline - clock.elapsed - const Duration(milliseconds: 1),
      );
      expect(
        channel.hidden,
        isFalse,
        reason: 'hidden before the cooldown expired ${channel.applied}',
      );

      await tester.pump(const Duration(milliseconds: 1));
      expect(
        channel.hidden,
        isTrue,
        reason:
            'no hide once the cooldown expired ${channel.methods} ${channel.rejected}',
      );
      expect(
        channel.methods,
        <String>['begin', 'end', 'begin', 'reapply'],
        reason:
            'one request, none of it inside the cooldown ${channel.rejected}',
      );
      expect(channel.applied.last, 'reapply');

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 3));
      expect(channel.methods, <String>[
        'begin',
        'end',
        'begin',
        'reapply',
        'end',
      ]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a return after the cooldown hides immediately and only once', (
    tester,
  ) async {
    final clock = _FakeElapsedClock(tester);
    final channel = _CooldownAndroidChannel(clock);
    final systemUi = OnboardingSystemUi(
      channel: channel,
      isAndroid: true,
      clock: clock.read,
    );
    await _mounted(tester, systemUi: systemUi);

    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    channel.imeDismissed();
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push(_coverRoute());
    await tester.pumpAndSettle();

    await tester.pump(OnboardingSystemUi.keyboardReapplyFloor);
    expect(channel.methods, <String>[
      'begin',
      'end',
    ], reason: 'a covered view must not attempt a hide ${channel.rejected}');
    expect(channel.hidden, isFalse);

    navigator.pop();
    await tester.pumpAndSettle();
    expect(channel.methods, <String>[
      'begin',
      'end',
      'begin',
      'reapply',
    ], reason: 'a lapsed cooldown hides on return ${channel.rejected}');
    expect(channel.hidden, isTrue);
    expect(channel.rejected, <String>[]);
  });

  testWidgets('a returning onboarding re-applies after the covering skin route '
      'disposes its own policy', (tester) async {
    final events = <String>[];
    final port = _PolicyPort(events);
    _recordSystemChromeMode(
      events,
      (mode) => port.hidden = mode != SystemUiMode.edgeToEdge.toString(),
    );
    final systemUi = OnboardingSystemUi(channel: port, isAndroid: true);
    await _mounted(tester, systemUi: systemUi);
    expect(events, <String>['begin']);

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push(
      MaterialPageRoute<void>(builder: (_) => const _SkinPolicyRoute()),
    );
    await tester.pumpAndSettle();
    expect(events, <String>['begin', 'SystemUiMode.immersiveSticky', 'end']);

    navigator.pop();
    await tester.pumpAndSettle();

    expect(events, <String>[
      'begin',
      'SystemUiMode.immersiveSticky',
      'end',
      'begin',
      'SystemUiMode.edgeToEdge',
      'reapply',
    ], reason: 'LATE_POLICY_OVERRODE_CURRENT_ONBOARDING $events');
    expect(port.hidden, isTrue);
    expect(port.tokens.last, port.tokens[2]);
  });

  testWidgets('a replacement onboarding re-applies after a stale owner '
      'disposes its own policy', (tester) async {
    final events = <String>[];
    final port = _PolicyPort(events);
    _recordSystemChromeMode(
      events,
      (mode) => port.hidden = mode != SystemUiMode.edgeToEdge.toString(),
    );
    final systemUi = OnboardingSystemUi(channel: port, isAndroid: true);
    final controller = OnboardingController(steps: <OnboardingStep>[_step()]);
    addTearDown(controller.dispose);
    await controller.initialize();

    await tester.pumpWidget(ShadApp(home: const _SkinPolicyRoute()));
    await tester.pump();
    expect(events, <String>['SystemUiMode.immersiveSticky']);

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) =>
            OnboardingView(controller: controller, systemUi: systemUi),
      ),
    );
    await tester.pumpAndSettle();

    expect(events, <String>[
      'SystemUiMode.immersiveSticky',
      'begin',
      'SystemUiMode.edgeToEdge',
      'reapply',
    ]);
    expect(port.hidden, isTrue);
  });

  testWidgets('a return that completes during the transition issues no late '
      're-apply', (tester) async {
    final events = <String>[];
    final port = _PolicyPort(events);
    _recordSystemChromeMode(
      events,
      (mode) => port.hidden = mode != SystemUiMode.edgeToEdge.toString(),
    );
    final systemUi = OnboardingSystemUi(channel: port, isAndroid: true);
    final controller = await _mounted(tester, systemUi: systemUi);

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push(
      MaterialPageRoute<void>(builder: (_) => const _SkinPolicyRoute()),
    );
    await tester.pumpAndSettle();

    navigator.pop();
    await tester.pump(const Duration(milliseconds: 100));
    await controller.advance();
    await controller.whenIdle;
    await tester.pumpAndSettle();

    expect(events, <String>[
      'begin',
      'SystemUiMode.immersiveSticky',
      'end',
      'begin',
      'end',
      'SystemUiMode.edgeToEdge',
    ]);
    expect(port.hidden, isFalse, reason: '$events');
  });

  testWidgets('a return that is covered again before the post-frame issues no '
      're-apply', (tester) async {
    final events = <String>[];
    final port = _PolicyPort(events);
    _recordSystemChromeMode(
      events,
      (mode) => port.hidden = mode != SystemUiMode.edgeToEdge.toString(),
    );
    final systemUi = OnboardingSystemUi(channel: port, isAndroid: true);
    await _mounted(tester, systemUi: systemUi);

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push(
      MaterialPageRoute<void>(builder: (_) => const _SkinPolicyRoute()),
    );
    await tester.pumpAndSettle();

    navigator.pop();
    await tester.pump(const Duration(milliseconds: 100));
    navigator.push(MaterialPageRoute<void>(builder: (_) => const Scaffold()));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));

    expect(events, isNot(contains('reapply')));
    expect(port.hidden, isFalse, reason: '$events');
  });

  testWidgets('a return whose view is disposed before the post-frame issues no '
      're-apply', (tester) async {
    final events = <String>[];
    final port = _PolicyPort(events);
    _recordSystemChromeMode(
      events,
      (mode) => port.hidden = mode != SystemUiMode.edgeToEdge.toString(),
    );
    final systemUi = OnboardingSystemUi(channel: port, isAndroid: true);
    await _mounted(tester, systemUi: systemUi);

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push(
      MaterialPageRoute<void>(builder: (_) => const _SkinPolicyRoute()),
    );
    await tester.pumpAndSettle();

    navigator.pop();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));

    expect(events, isNot(contains('reapply')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('completion releases the bar before the successor is pushed', (
    tester,
  ) async {
    final channel = _RecordingChannel();
    final systemUi = OnboardingSystemUi(channel: channel, isAndroid: true);
    final controller = OnboardingController(steps: <OnboardingStep>[_step()]);
    addTearDown(controller.dispose);
    await controller.initialize();

    await tester.pumpWidget(
      ShadApp(
        home: OnboardingView(
          controller: controller,
          systemUi: systemUi,
          onComplete: () => channel.order.add('navigate'),
        ),
      ),
    );
    await tester.pump();
    expect(channel.order, <String>['begin']);

    await controller.advance();
    await controller.whenIdle;
    await tester.pump();

    expect(channel.order, <String>['begin', 'end', 'navigate']);
  });

  testWidgets('mounting an already completed flow acquires nothing', (
    tester,
  ) async {
    final channel = _RecordingChannel();
    final systemUi = OnboardingSystemUi(channel: channel, isAndroid: true);
    final controller = OnboardingController(steps: <OnboardingStep>[_step()]);
    addTearDown(controller.dispose);
    await controller.initialize();
    await controller.advance();
    await controller.whenIdle;
    expect(controller.isCompleted, isTrue);

    await tester.pumpWidget(
      ShadApp(
        home: OnboardingView(controller: controller, systemUi: systemUi),
      ),
    );
    await tester.pump();
    expect(channel.calls, isEmpty);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(channel.calls, isEmpty);
  });

  testWidgets('disposal releases once even with a pending platform call', (
    tester,
  ) async {
    final channel = _RecordingChannel();
    final gate = Completer<void>();
    channel.pending = gate;
    final systemUi = OnboardingSystemUi(channel: channel, isAndroid: true);
    await _mounted(tester, systemUi: systemUi);
    expect(channel.calls, <String>['begin']);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(channel.calls, <String>['begin', 'end']);

    systemUi.dispose();
    await tester.pump();
    expect(channel.calls, <String>['begin', 'end']);

    gate.complete();
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(channel.calls, <String>['begin', 'end']);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'platform failures are logged, not thrown, and Back still works',
    (tester) async {
      final channel = _RecordingChannel()..failure = StateError('channel down');
      final systemUi = OnboardingSystemUi(channel: channel, isAndroid: true);
      final controller = OnboardingController(
        steps: <OnboardingStep>[_legacyStep(), _step()],
      );
      addTearDown(controller.dispose);
      await controller.initialize();

      await tester.pumpWidget(
        ShadApp(
          home: OnboardingView(controller: controller, systemUi: systemUi),
        ),
      );
      await tester.pump();
      expect(find.text('legacy step'), findsOneWidget);

      await controller.advance();
      await tester.pump();
      expect(find.text('welcome step'), findsOneWidget);
      expect(find.byKey(OnboardingView.backButtonKey), findsOneWidget);

      await tester.tap(find.byKey(OnboardingView.backButtonKey));
      await tester.pump();
      expect(find.text('legacy step'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a completed flow with a failing channel still notifies', (
    tester,
  ) async {
    final channel = _RecordingChannel()..failure = StateError('channel down');
    final systemUi = OnboardingSystemUi(channel: channel, isAndroid: true);
    final controller = OnboardingController(steps: <OnboardingStep>[_step()]);
    addTearDown(controller.dispose);
    await controller.initialize();
    var navigated = 0;

    await tester.pumpWidget(
      ShadApp(
        home: OnboardingView(
          controller: controller,
          systemUi: systemUi,
          onComplete: () => navigated++,
        ),
      ),
    );
    await tester.pump();

    await controller.advance();
    await controller.whenIdle;
    await tester.pump();

    expect(navigated, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the view keeps a single Back owner in every state', (
    tester,
  ) async {
    final channel = _RecordingChannel();
    final systemUi = OnboardingSystemUi(channel: channel, isAndroid: true);
    await _mounted(tester, systemUi: systemUi);

    expect(_popScopeFinder, findsOneWidget);
  });

  test(
    'a re-apply needs an active, foreground, resumed, IME-free lease',
    () async {
      final channel = _RecordingChannel();
      final systemUi = OnboardingSystemUi(channel: channel, isAndroid: true);

      systemUi.reapply();
      expect(channel.calls, isEmpty);

      final lease = systemUi.begin()!;
      systemUi.reapply();
      expect(channel.calls, <String>['begin', 'reapply']);
      expect(channel.tokens.last, channel.tokens.first);

      systemUi.setForeground(false);
      systemUi.reapply();
      expect(channel.calls, <String>['begin', 'reapply', 'end']);

      systemUi.setForeground(true);
      expect(channel.calls, <String>['begin', 'reapply', 'end', 'begin']);

      systemUi.setLifecycleState(AppLifecycleState.paused);
      systemUi.reapply();
      expect(channel.calls, <String>['begin', 'reapply', 'end', 'begin']);

      systemUi.setLifecycleState(AppLifecycleState.resumed);
      systemUi.setKeyboardVisible(true);
      systemUi.reapply();
      expect(channel.calls, <String>['begin', 'reapply', 'end', 'begin']);

      systemUi.setKeyboardVisible(false);
      systemUi.end(lease);
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(channel.calls, <String>[
        'begin',
        'reapply',
        'end',
        'begin',
        'end',
      ]);

      systemUi.dispose();
      systemUi.reapply();
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(channel.calls, <String>[
        'begin',
        'reapply',
        'end',
        'begin',
        'end',
      ]);
    },
  );

  test('owners never share a token and release is idempotent', () async {
    final first = _RecordingChannel();
    final second = _RecordingChannel();
    final a = OnboardingSystemUi(channel: first, isAndroid: true);
    final b = OnboardingSystemUi(channel: second, isAndroid: true);

    final leaseA = a.begin();
    final leaseB = b.begin();
    expect(leaseA, isNotNull);
    expect(leaseB, isNotNull);
    expect(leaseA!.id, isNot(leaseB!.id));
    expect(first.tokens.single, isNot(second.tokens.single));

    a.end(leaseA);
    a.end(leaseA);
    expect(first.calls, <String>['begin', 'end']);
    expect(second.calls, <String>['begin']);

    b.dispose();
    expect(second.calls, <String>['begin', 'end']);
    b.dispose();
    expect(second.calls, <String>['begin', 'end']);
  });

  test('a finished session cannot be resurrected', () async {
    final channel = _RecordingChannel();
    final systemUi = OnboardingSystemUi(channel: channel, isAndroid: true);
    final lease = systemUi.begin()!;
    systemUi.end(lease);

    systemUi.setForeground(false);
    systemUi.setForeground(true);
    systemUi.setKeyboardVisible(true);
    systemUi.setKeyboardVisible(false);
    systemUi.end(lease);
    await Future<void>.delayed(const Duration(seconds: 2));

    expect(channel.calls, <String>['begin', 'end']);
  });

  test('the owner never uses SystemChrome or an unbounded timer', () {
    final source = File('lib/src/onboarding_feature/onboarding_system_ui.dart')
        .readAsStringSync();
    final viewSource = File('lib/src/onboarding_feature/onboarding_view.dart')
        .readAsStringSync();
    final mainSource = File('lib/main.dart').readAsStringSync();

    expect(source.contains('SystemChrome'), isFalse);
    expect(source.contains('SystemUiMode'), isFalse);
    expect(source.contains('setEnabledSystemUIMode'), isFalse);
    expect(source.contains('Timer.periodic'), isFalse);
    expect(source.contains('addPostFrameCallback'), isFalse);
    expect(source.contains('SystemUIChangeCallback'), isFalse);

    expect(viewSource.contains('Timer.periodic'), isFalse);
    expect(viewSource.contains('addPostFrameCallback'), isTrue);
    expect(viewSource.contains('secondaryAnimation'), isTrue);

    expect(mainSource.contains('SystemUiMode.manual'), isTrue);
    expect(mainSource.contains('overlays: [SystemUiOverlay.top]'), isTrue);
  });
}
