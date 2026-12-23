import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart' hide ConnectionState;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/controllers/connection_manager.dart';
import 'package:reaprime/src/controllers/profile_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/data/profile_record.dart' as records;
import 'package:reaprime/src/models/data/shot_annotations.dart';
import 'package:reaprime/src/models/data/shot_record.dart' as domain;
import 'package:reaprime/src/models/data/workflow_context.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/services/mcp/mcp_server_service.dart';
import 'package:reaprime/src/services/photos/google_photos_picker_service.dart';
import 'package:reaprime/src/services/storage/storage_service.dart';
import 'package:reaprime/src/services/weather/weather_service.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:reaprime/src/tablet_ui/ambient_photo_frame_view.dart';
import 'package:reaprime/src/tablet_ui/dial_home_view.dart';
import 'package:reaprime/src/tablet_ui/dial_instrument.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/dial_widgets.dart';
import 'package:reaprime/src/tablet_ui/live_brew_view.dart';
import 'package:reaprime/src/tablet_ui/machine_readiness.dart';
import 'package:reaprime/src/tablet_ui/panels/qr_code_view.dart';
import 'package:reaprime/src/tablet_ui/panels/settings_panel.dart';
import 'package:reaprime/src/tablet_ui/shot_summary_view.dart';
import 'package:reaprime/src/tablet_ui/tablet_display_controller.dart';
import 'package:reaprime/src/tablet_ui/tablet_shell_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_connection_manager.dart';
import '../helpers/mock_de1_controller.dart';
import '../helpers/mock_scale_controller.dart';
import '../helpers/mock_settings_service.dart';
import '../helpers/test_de1.dart';

const _portland = WeatherLocation(
  name: 'Portland',
  admin1: 'Oregon',
  country: 'United States',
  latitude: 45.52,
  longitude: -122.68,
);

final DateTime _morning = DateTime(2026, 12, 20, 10, 0);
final DateTime _evening = DateTime(2026, 12, 20, 22, 0);

Map<String, dynamic> _forecastJson() => {
  'current': {
    'time': '2026-12-20T09:15',
    'temperature_2m': 48.2,
    'apparent_temperature': 44.0,
    'weather_code': 2,
    'wind_speed_10m': 7.4,
    'relative_humidity_2m': 81,
    'is_day': 1,
  },
  'hourly': {
    'time': [
      for (var h = 0; h < 48; h++)
        DateTime(2026, 12, 20, h).toIso8601String().substring(0, 16),
    ],
    'temperature_2m': [for (var h = 0; h < 48; h++) 40.0 + h / 2],
    'weather_code': [for (var h = 0; h < 48; h++) h.isEven ? 61 : 3],
    'precipitation_probability': [for (var h = 0; h < 48; h++) h],
  },
  'daily': {
    'time': [
      '2026-12-20',
      '2026-12-21',
      '2026-12-22',
      '2026-12-23',
      '2026-12-24',
    ],
    'temperature_2m_max': [50.1, 52.0, 47.3, 45.0, 44.2],
    'temperature_2m_min': [39.0, 41.2, 38.8, 35.5, 33.0],
    'weather_code': [2, 61, 63, 71, 95],
    'sunrise': [for (var d = 20; d < 25; d++) '2026-12-${d}T07:49'],
    'sunset': [for (var d = 20; d < 25; d++) '2026-12-${d}T16:29'],
  },
};

class _RecordingDe1Controller extends MockDe1Controller {
  final List<MachineState> requested = [];
  final List<double?> targetYieldAtRequest = [];
  double? Function()? targetYieldProbe;
  De1Interface? connectedOverride;

  _RecordingDe1Controller() : super(controller: DeviceController([]));

  @override
  De1Interface? get connectedDe1OrNull => connectedOverride;

  @override
  Future<void> requestMachineState(MachineState state) async {
    requested.add(state);
    targetYieldAtRequest.add(targetYieldProbe?.call());
  }
}

class _Harness {
  final settings = SettingsController(MockSettingsService());
  final de1 = _RecordingDe1Controller();
  final scale = MockScaleController();
  final workflow = WorkflowController();
  final machine = TestDe1();
  final display = TabletDisplayController();
  DateTime now = _morning;

  double get targetYield => workflow.currentWorkflow.context!.targetYield!;
}

Future<void> _pumpShell(
  WidgetTester tester,
  _Harness harness, {
  bool photoFrame = false,
  WeatherService? weather,
  StorageService? shotStorage,
  ProfileController? profileController,
  GooglePhotosPickerService? photos,
  McpServerService? mcp,
  Duration? idleTimeout,
  ConnectionManager? connectionManager,
  bool? use24Hour,
}) async {
  tester.view.physicalSize = const Size(962, 601);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      builder: use24Hour == null
          ? null
          : (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(alwaysUse24HourFormat: use24Hour),
              child: child!,
            ),
      home: TabletShellView(
        settingsController: harness.settings,
        de1Controller: harness.de1,
        scaleController: harness.scale,
        workflowController: harness.workflow,
        shotStorage: shotStorage,
        profileController: profileController,
        weatherService: weather,
        photosService: photos,
        mcpServerService: mcp,
        displayController: harness.display,
        connectionManager: connectionManager,
        clock: () => harness.now,
        idleTimeout: idleTimeout,
        startInPhotoFrame: photoFrame,
      ),
    ),
  );
  await tester.pump();
}

Future<void> _connectMachine(WidgetTester tester, _Harness harness) async {
  harness.de1.de1Subject.add(harness.machine);
  await tester.pump();
  await tester.pump();
}

String _textOf(WidgetTester tester, Key key) =>
    tester.widget<Text>(find.byKey(key)).data!;

DialFinish _activeFinish(WidgetTester tester) =>
    tester.widget<DialThemeScope>(find.byType(DialThemeScope)).theme.finish;

const String _longWordy =
    'The Extraordinarily Long Seasonal Ethiopian Yirgacheffe Washed '
    'Anaerobic Natural Blooming Lever Declining Pressure Recipe';

final String _longUnbroken = 'Unbroken${'X' * 112}';

class _LongConditionSnapshot extends WeatherSnapshot {
  final String label;

  _LongConditionSnapshot(WeatherSnapshot source, this.label)
    : super(
        fetchedAt: source.fetchedAt,
        location: source.location,
        unit: source.unit,
        temperature: source.temperature,
        feelsLike: source.feelsLike,
        weatherCode: source.weatherCode,
        isDay: source.isDay,
        humidityPercent: source.humidityPercent,
        windSpeed: source.windSpeed,
        hourlyForecast: source.hourlyForecast,
        dailyForecast: source.dailyForecast,
      );

  @override
  WeatherCondition get condition => WeatherCondition(label, WeatherIcon.storm);
}

class _LongConditionWeatherService extends WeatherService {
  final String label;

  _LongConditionWeatherService({
    required super.preferences,
    required super.client,
    required super.clock,
    required this.label,
  });

  @override
  WeatherSnapshot? get snapshot {
    final source = super.snapshot;
    return source == null ? null : _LongConditionSnapshot(source, label);
  }
}

class _FakeShotStorage implements StorageService {
  final List<domain.ShotRecord> shots;

  _FakeShotStorage(this.shots);

  @override
  Future<domain.ShotRecord?> getLatestShotMeta() async => shots.firstOrNull;

  @override
  Future<domain.ShotRecord?> getShot(String id) async =>
      shots.where((shot) => shot.id == id).firstOrNull;

  @override
  Future<List<domain.ShotRecord>> getShotsPaginated({
    int limit = 20,
    int offset = 0,
    String? grinderId,
    String? grinderModel,
    String? beanBatchId,
    List<String>? beanBatchIds,
    String? coffeeName,
    String? coffeeRoaster,
    String? profileTitle,
    String? search,
    double? minEnjoyment,
    bool ascending = false,
  }) async => shots.skip(offset).take(limit).toList();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeProfileController implements ProfileController {
  final List<records.ProfileRecord> profiles;

  _FakeProfileController(this.profiles);

  @override
  Future<List<records.ProfileRecord>> getAll({
    records.Visibility? visibility,
    bool includeHidden = false,
  }) async => profiles;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _expectNoLayoutErrors(
  WidgetTester tester,
  String screen,
  Future<void> Function() body,
) async {
  final errors = <FlutterErrorDetails>[];
  final previous = FlutterError.onError;
  FlutterError.onError = errors.add;
  try {
    await body();
  } finally {
    FlutterError.onError = previous;
  }
  expect(
    errors.map((error) => error.exceptionAsString()).toList(),
    isEmpty,
    reason: '$screen raised Flutter errors',
  );
  expect(tester.takeException(), isNull, reason: screen);
}

void main() {
  late WeatherService weather;
  late GooglePhotosPickerService photos;
  late Directory photoCache;

  setUp(() async {
    final snapshot = parseForecast(
      _forecastJson(),
      location: _portland,
      unit: WeatherUnit.fahrenheit,
      fetchedAt: _morning,
    );
    SharedPreferences.setMockInitialValues({
      weatherLocationPrefKey: jsonEncode(_portland.toJson()),
      weatherUnitPrefKey: WeatherUnit.fahrenheit.name,
      weatherSnapshotPrefKey: jsonEncode(snapshot.toJson()),
    });
    final preferences = await SharedPreferences.getInstance();
    weather = WeatherService(
      preferences: preferences,
      client: MockClient((_) async => http.Response('{}', 500)),
      clock: () => _morning,
    );
    await weather.initialize();
    photoCache = await Directory.systemTemp.createTemp('tablet_dial_photos');
    photos = GooglePhotosPickerService(
      preferences: preferences,
      cacheRoot: photoCache,
      client: MockClient((_) async => http.Response('{}', 500)),
      autoPoll: false,
      autoAdvance: false,
    );
    await photos.initialize();
  });

  tearDown(() async {
    weather.dispose();
    photos.dispose();
    if (await photoCache.exists()) await photoCache.delete(recursive: true);
  });

  testWidgets(
    'dial home shows yield, brew controls, clock and weather without Nest or Spotify',
    (tester) async {
      final harness = _Harness();
      await _pumpShell(tester, harness, weather: weather);
      await _connectMachine(tester, harness);

      expect(_textOf(tester, const Key('dial-target-yield')), '36');
      expect(find.byKey(const Key('dial-brew')), findsOneWidget);
      expect(find.text('Brew'), findsOneWidget);
      expect(find.byKey(const Key('home-steam')), findsOneWidget);
      expect(find.byKey(const Key('home-hot-water')), findsOneWidget);
      expect(find.byKey(const Key('home-flush')), findsOneWidget);
      expect(find.text('Steam'), findsOneWidget);
      expect(find.text('Hot Water'), findsOneWidget);
      expect(find.text('Flush'), findsOneWidget);

      final clock = find.byKey(const Key('home-clock'));
      expect(
        find.descendant(of: clock, matching: find.text('10:00 AM')),
        findsOneWidget,
      );
      final weatherButton = find.byKey(const Key('home-weather'));
      expect(
        find.descendant(
          of: weatherButton,
          matching: find.textContaining('48°'),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('home-photo-frame')), findsOneWidget);
      expect(
        _textOf(tester, const Key('home-stop-mode')),
        'Timed stop · scale offline',
      );

      expect(find.textContaining('Nest'), findsNothing);
      expect(find.textContaining('Thermostat'), findsNothing);
      expect(find.textContaining('Spotify'), findsNothing);
      expect(find.textContaining('Now playing'), findsNothing);

      await tester.tap(weatherButton);
      await tester.pump();
      expect(find.byKey(const Key('weather-panel')), findsOneWidget);
      expect(_textOf(tester, const Key('weather-current-temp')), '48°');
      expect(find.text('Feels like'), findsOneWidget);
      expect(find.byKey(const Key('weather-search-field')), findsOneWidget);
    },
  );

  testWidgets(
    'plus, minus and dragging the ring update the workflow target yield',
    (tester) async {
      final harness = _Harness();
      await _pumpShell(tester, harness);

      await tester.tap(find.byKey(const Key('dial-yield-plus')));
      await tester.pump();
      expect(harness.targetYield, 37);
      expect(_textOf(tester, const Key('dial-target-yield')), '37');

      await tester.tap(find.byKey(const Key('dial-yield-minus')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('dial-yield-minus')));
      await tester.pump();
      expect(harness.targetYield, 35);

      const dialOrigin = Offset(19, 19);
      const topOfRing = Offset(253, 27);
      const sixtyFiveDegrees = Offset(457.8, 157.5);
      await tester.dragFrom(
        dialOrigin + topOfRing,
        sixtyFiveDegrees - topOfRing,
      );
      await tester.pump();
      expect(harness.targetYield, inInclusiveRange(58, 62));
      expect(
        _textOf(tester, const Key('dial-target-yield')),
        '${harness.targetYield.round()}',
      );
    },
  );

  test(
    'auto day/night resolves white glass by day and dark glass at night',
    () {
      expect(
        resolveDialFinish(
          storedFinish: 'frosted',
          autoDayNight: true,
          now: _morning,
        ),
        DialFinish.whiteGlass,
      );
      expect(
        resolveDialFinish(
          storedFinish: 'frosted',
          autoDayNight: true,
          now: _evening,
        ),
        DialFinish.darkGlass,
      );
      expect(
        resolveDialFinish(
          storedFinish: 'frosted',
          autoDayNight: false,
          now: _evening,
        ),
        DialFinish.frosted,
      );
      expect(DialFinish.fromWire('unknown'), DialFinish.darkGlass);
    },
  );

  testWidgets(
    'all four finishes and auto day/night render without BackdropFilter',
    (tester) async {
      final harness = _Harness();
      await _pumpShell(tester, harness, weather: weather);

      for (final finish in DialFinish.values) {
        await harness.settings.setDialThemeFinish(finish.wireName);
        await tester.pump();
        expect(_activeFinish(tester), finish, reason: finish.wireName);
        expect(
          find.byType(BackdropFilter),
          findsNothing,
          reason: finish.wireName,
        );
        expect(find.byKey(const Key('dial-target-yield')), findsOneWidget);
      }

      await harness.settings.setDialAutoDayNight(true);
      await tester.pump();
      expect(_activeFinish(tester), DialFinish.whiteGlass);

      harness.now = _evening;
      await tester.tap(find.byKey(const Key('home-settings')));
      await tester.pump();
      expect(_activeFinish(tester), DialFinish.darkGlass);
      expect(find.byType(BackdropFilter), findsNothing);
    },
  );

  testWidgets(
    'photo frame shows clock, weather and readiness, wakes on tap and snaps into live brew',
    (tester) async {
      final harness = _Harness();
      await _pumpShell(
        tester,
        harness,
        photoFrame: true,
        weather: weather,
        photos: photos,
      );

      expect(find.byKey(const Key('ambient-photo-frame')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('ambient-clock')),
          matching: find.text('10:00'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('ambient-weather')),
          matching: find.textContaining('48°'),
        ),
        findsOneWidget,
      );
      final disconnected = find.descendant(
        of: find.byKey(const Key('ambient-readiness')),
        matching: find.text('Disconnected'),
      );
      expect(disconnected, findsOneWidget);
      expect(
        tester.widget<Text>(disconnected).semanticsLabel,
        'Machine not connected',
      );
      expect(harness.display.modeName, 'photo_frame');

      await _connectMachine(tester, harness);
      expect(
        find.descendant(
          of: find.byKey(const Key('ambient-readiness')),
          matching: find.text('TestDe1 Ready · 90°C'),
        ),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('ambient-photo-frame')));
      await tester.pump();
      expect(find.byKey(const Key('ambient-photo-frame')), findsNothing);
      expect(find.byKey(const Key('dial-target-yield')), findsOneWidget);
      expect(harness.display.modeName, 'home');

      harness.display.enterPhotoFrame();
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('ambient-photo-frame')), findsOneWidget);

      harness.machine.emitStateAndSubstate(
        MachineState.espresso,
        MachineSubstate.preinfusion,
      );
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('ambient-photo-frame')), findsNothing);
      expect(find.byKey(const Key('live-brew-view')), findsOneWidget);
      expect(_textOf(tester, const Key('dial-topic')), 'Soaking');
      expect(find.byKey(const Key('dial-stop')), findsOneWidget);
      expect(find.byKey(const Key('live-skip')), findsOneWidget);
      expect(harness.display.modeName, 'live');

      harness.now = _morning.add(const Duration(seconds: 9));
      harness.machine.emitStateAndSubstate(
        MachineState.espresso,
        MachineSubstate.pouring,
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(_textOf(tester, const Key('dial-topic')), 'Pouring');
      expect(_textOf(tester, const Key('dial-subtitle')), '9.0 s');

      await tester.tap(find.byKey(const Key('dial-stop')));
      await tester.pump();
      expect(harness.de1.requested, [MachineState.idle]);

      harness.machine.emitStateAndSubstate(
        MachineState.idle,
        MachineSubstate.idle,
      );
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('shot-summary-view')), findsOneWidget);
      expect(_textOf(tester, const Key('summary-headline')), 'Stopped');

      await tester.tap(find.byKey(const Key('summary-done')));
      await tester.pump();
      expect(find.byKey(const Key('dial-target-yield')), findsOneWidget);
    },
  );

  test('brew phases map from machine substates', () {
    expect(brewPhaseFor(MachineSubstate.preinfusion), BrewPhase.soaking);
    expect(
      brewPhaseFor(MachineSubstate.preparingForShot),
      BrewPhase.gettingReady,
    );
    expect(brewPhaseFor(MachineSubstate.pouring), BrewPhase.pouring);
    expect(brewPhaseFor(MachineSubstate.pouringDone), BrewPhase.finishing);
    expect(liveModeFor(MachineState.steam), LiveMode.steam);
    expect(liveModeFor(MachineState.hotWater), LiveMode.hotWater);
    expect(liveModeFor(MachineState.flush), LiveMode.flush);
    expect(liveModeFor(MachineState.idle), isNull);
  });

  testWidgets(
    'settings panel switches tabs and reflects MCP activity and theme switches',
    (tester) async {
      final harness = _Harness();
      final mcp = McpServerService(clock: () => _morning);
      addTearDown(mcp.dispose);
      mcp.registry.register(
        McpToolDefinition(
          name: 'get_machine_status',
          description: 'Live machine status',
          inputSchema: const {'type': 'object', 'properties': {}},
          handler: (_) async => {'state': 'idle'},
        ),
      );
      await _pumpShell(
        tester,
        harness,
        weather: weather,
        photos: photos,
        mcp: mcp,
      );
      await _connectMachine(tester, harness);

      await tester.tap(find.byKey(const Key('home-settings')));
      await tester.pump();
      expect(find.byKey(const Key('settings-panel')), findsOneWidget);
      expect(find.byKey(const Key('settings-content-machine')), findsOneWidget);
      await tester.tap(find.byKey(const Key('settings-tab-googlePhotos')));
      await tester.pump();
      expect(find.byKey(const Key('photos-client-id')), findsOneWidget);

      const tabs = [
        'machine',
        'power',
        'googlePhotos',
        'appearance',
        'screensaver',
        'weather',
        'devices',
        'aiAgents',
        'system',
      ];
      for (final tab in tabs) {
        await tester.ensureVisible(find.byKey(Key('settings-tab-$tab')));
        await tester.tap(find.byKey(Key('settings-tab-$tab')));
        await tester.pump();
        expect(
          find.byKey(Key('settings-content-$tab')),
          findsOneWidget,
          reason: tab,
        );
      }
      expect(find.byKey(const Key('system-open-launcher')), findsOneWidget);
      expect(find.byKey(const Key('system-lean-mode')), findsOneWidget);
      expect(find.textContaining('next app restart'), findsOneWidget);

      await tester.tap(find.byKey(const Key('settings-tab-devices')));
      await tester.pump();
      expect(find.text('TestDe1'), findsOneWidget);
      expect(find.text('Disconnected · Timed stop only'), findsOneWidget);

      await tester.tap(find.byKey(const Key('settings-tab-appearance')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('appearance-finish-frosted')));
      await tester.pump();
      expect(harness.settings.dialThemeFinish, 'frosted');
      expect(_activeFinish(tester), DialFinish.frosted);
      await tester.tap(find.byKey(const Key('appearance-finish-white_glass')));
      await tester.pump();
      expect(_activeFinish(tester), DialFinish.whiteGlass);
      await tester.tap(find.byKey(const Key('appearance-auto-day-night')));
      await tester.pump();
      expect(harness.settings.dialAutoDayNight, isTrue);
      expect(find.byType(BackdropFilter), findsNothing);

      await tester.tap(find.byKey(const Key('settings-tab-aiAgents')));
      await tester.pump();
      expect(find.text('No agent activity yet.'), findsOneWidget);
      expect(find.text('get_machine_status'), findsOneWidget);

      await mcp.handleJsonRpcMessage({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {
          'name': 'get_machine_status',
          'arguments': <String, dynamic>{},
        },
      });
      await tester.pump();
      expect(find.text('No agent activity yet.'), findsNothing);
      expect(find.textContaining('get_machine_status ·'), findsOneWidget);

      await tester.tap(find.byKey(const Key('mcp-enabled')));
      await tester.pump();
      expect(harness.settings.mcpServerEnabled, isTrue);

      await tester.tap(find.byKey(const Key('mcp-clear')));
      await tester.pump();
      expect(find.text('No agent activity yet.'), findsOneWidget);
      expect(mcp.recentActivity, isEmpty);
    },
  );

  testWidgets(
    'Brew writes the displayed 36 g default into the workflow before starting',
    (tester) async {
      final harness = _Harness();
      harness.workflow.updateWorkflow(
        context: const WorkflowContext(targetDoseWeight: 18),
      );
      harness.de1.targetYieldProbe = () =>
          harness.workflow.currentWorkflow.context?.targetYield;
      await _pumpShell(tester, harness);
      await _connectMachine(tester, harness);
      expect(_textOf(tester, const Key('dial-target-yield')), '36');

      await tester.tap(find.byKey(const Key('dial-brew')));
      await tester.pump();

      expect(harness.de1.requested, [MachineState.espresso]);
      expect(harness.de1.targetYieldAtRequest, [defaultDialTargetYield]);
      expect(harness.targetYield, defaultDialTargetYield);
      expect(harness.workflow.currentWorkflow.context!.targetDoseWeight, 18);
    },
  );

  testWidgets('Brew keeps a target yield the user already chose', (
    tester,
  ) async {
    final harness = _Harness();
    harness.workflow.updateWorkflow(
      context: const WorkflowContext(targetDoseWeight: 18, targetYield: 42),
    );
    await _pumpShell(tester, harness);
    await _connectMachine(tester, harness);

    await tester.tap(find.byKey(const Key('dial-brew')));
    await tester.pump();

    expect(harness.de1.requested, [MachineState.espresso]);
    expect(harness.targetYield, 42);
  });

  testWidgets('idle timeout opens the photo frame from a settings panel too', (
    tester,
  ) async {
    final harness = _Harness();
    await _pumpShell(
      tester,
      harness,
      photos: photos,
      idleTimeout: const Duration(seconds: 30),
    );
    await tester.tap(find.byKey(const Key('home-settings')));
    await tester.pump();
    expect(find.byKey(const Key('settings-panel')), findsOneWidget);

    await tester.pump(const Duration(seconds: 20));
    await tester.tap(find.byKey(const Key('settings-tab-appearance')));
    await tester.pump(const Duration(seconds: 20));
    expect(find.byKey(const Key('settings-panel')), findsOneWidget);

    await tester.pump(const Duration(seconds: 11));
    expect(find.byKey(const Key('ambient-photo-frame')), findsOneWidget);
    expect(harness.display.modeName, 'photo_frame');
  });

  testWidgets(
    'Google Photos tab saves an obscured client secret and Change resets OAuth',
    (tester) async {
      final harness = _Harness();
      await _pumpShell(tester, harness, photos: photos);
      await tester.tap(find.byKey(const Key('home-settings')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('settings-tab-googlePhotos')));
      await tester.pump();

      final secretField = find.byKey(const Key('photos-client-secret'));
      expect(secretField, findsOneWidget);
      expect(
        tester
            .widget<EditableText>(
              find.descendant(
                of: secretField,
                matching: find.byType(EditableText),
              ),
            )
            .obscureText,
        isTrue,
      );

      await tester.enterText(
        find.byKey(const Key('photos-client-id')),
        'client-9.apps.googleusercontent.com',
      );
      await tester.enterText(secretField, 'GOCSPX-secret');
      await tester.tap(find.byKey(const Key('photos-save-client')));
      await tester.pump();
      await tester.pump();

      expect(photos.clientId, 'client-9.apps.googleusercontent.com');
      final stored = await tester.runAsync(
        () async => SharedPreferencesGooglePhotosTokenStore(
          await SharedPreferences.getInstance(),
        ).read(),
      );
      expect(stored!.clientSecret, 'GOCSPX-secret');

      final change = find.byKey(const Key('photos-change-client'));
      expect(change, findsOneWidget);
      await tester.tap(change);
      await tester.pump();
      await tester.pump();

      expect(photos.isConfigured, isFalse);
      expect(find.byKey(const Key('photos-client-id')), findsOneWidget);
    },
  );

  testWidgets(
    'Google Photos tab with a build-time client hides the OAuth fields behind Advanced',
    (tester) async {
      final preferences = await SharedPreferences.getInstance();
      final buildDefaultPhotos = GooglePhotosPickerService(
        preferences: preferences,
        cacheRoot: photoCache,
        client: MockClient((_) async => http.Response('{}', 500)),
        autoPoll: false,
        autoAdvance: false,
        defaultClientId: 'build-default.apps.googleusercontent.com',
      );
      addTearDown(buildDefaultPhotos.dispose);
      await tester.runAsync(buildDefaultPhotos.initialize);

      final harness = _Harness();
      await _pumpShell(tester, harness, photos: buildDefaultPhotos);
      await tester.tap(find.byKey(const Key('home-settings')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('settings-tab-googlePhotos')));
      await tester.pump();

      expect(buildDefaultPhotos.isConfigured, isTrue);
      expect(find.byKey(const Key('photos-client-id')), findsNothing);
      expect(find.byKey(const Key('photos-client-secret')), findsNothing);
      expect(find.byKey(const Key('photos-change-client')), findsNothing);
      expect(find.text('Connect Google Photos'), findsOneWidget);

      final toggle = find.byKey(const Key('photos-custom-oauth-toggle'));
      expect(toggle, findsOneWidget);
      await tester.tap(toggle);
      await tester.pump();
      expect(find.byKey(const Key('photos-client-id')), findsOneWidget);
      expect(find.byKey(const Key('photos-client-secret')), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('photos-client-id')),
        'custom.apps.googleusercontent.com',
      );
      await tester.tap(find.byKey(const Key('photos-save-client')));
      await tester.pump();
      await tester.pump();

      expect(buildDefaultPhotos.hasCustomOAuthOverride, isTrue);
      expect(buildDefaultPhotos.clientId, 'custom.apps.googleusercontent.com');
      expect(find.byKey(const Key('photos-client-id')), findsNothing);
      expect(find.text('Sign in with Google'), findsOneWidget);

      await tester.tap(find.byKey(const Key('photos-change-client')));
      await tester.pump();
      await tester.pump();

      expect(buildDefaultPhotos.hasCustomOAuthOverride, isFalse);
      expect(
        buildDefaultPhotos.clientId,
        'build-default.apps.googleusercontent.com',
      );
      expect(find.byKey(const Key('photos-change-client')), findsNothing);
      expect(find.text('Connect Google Photos'), findsOneWidget);
    },
  );

  testWidgets(
    'Google Photos tab with a relay shows one Connect & Pick Photos QR',
    (tester) async {
      final requests = <http.Request>[];
      final preferences = await SharedPreferences.getInstance();
      final relayPhotos = GooglePhotosPickerService(
        preferences: preferences,
        cacheRoot: photoCache,
        client: MockClient((request) async {
          requests.add(request);
          if (request.url.path == '/session') {
            return http.Response(
              jsonEncode({
                'sessionId': 'a' * 64,
                'claimSecret': 'b' * 64,
                'qrUrl': 'https://relay.test/start?s=${'a' * 64}',
                'pollIntervalSeconds': 2,
                'expiresInSeconds': 600,
              }),
              200,
            );
          }
          return http.Response('{"status":"pending"}', 202);
        }),
        autoPoll: false,
        autoAdvance: false,
        defaultRelayBaseUrl: 'https://relay.test',
      );
      addTearDown(relayPhotos.dispose);
      await tester.runAsync(relayPhotos.initialize);

      final harness = _Harness();
      await _pumpShell(tester, harness, photos: relayPhotos);
      await tester.tap(find.byKey(const Key('home-settings')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('settings-tab-googlePhotos')));
      await tester.pump();

      expect(relayPhotos.usesRelay, isTrue);
      expect(find.byKey(const Key('photos-client-id')), findsNothing);
      expect(find.byKey(const Key('photos-sign-in')), findsNothing);
      expect(
        find.byKey(const Key('photos-custom-oauth-toggle')),
        findsOneWidget,
      );
      final connect = find.byKey(const Key('photos-relay-connect'));
      expect(connect, findsOneWidget);
      expect(find.text('Connect & Pick Photos'), findsOneWidget);

      await tester.runAsync(() async {
        await tester.tap(connect);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();

      expect(requests.single.url.toString(), 'https://relay.test/session');
      expect(find.byKey(const Key('photos-qr')), findsOneWidget);
      expect(
        tester.widget<QrCodeView>(find.byKey(const Key('photos-qr'))).data,
        'https://relay.test/start?s=${'a' * 64}',
      );
      expect(
        find.textContaining(
          'Scan once with your phone to sign in and pick photos.',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('photos-custom-oauth-toggle')), findsNothing);

      await tester.tap(find.text('Cancel'));
      await tester.pump();
      expect(relayPhotos.pendingRelayConnect, isNull);
      expect(find.byKey(const Key('photos-qr')), findsNothing);
      expect(find.byKey(const Key('photos-relay-connect')), findsOneWidget);
    },
  );

  testWidgets(
    'AI Agents tab masks the Bearer token, reveals, copies and regenerates it',
    (tester) async {
      const token =
          '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
      final store = InMemoryMcpAuthTokenStore(token);
      final mcp = McpServerService(
        authToken: token,
        authTokenStore: store,
        clock: () => _morning,
      );
      addTearDown(mcp.dispose);
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      final harness = _Harness();
      await _pumpShell(tester, harness, mcp: mcp);
      await tester.tap(find.byKey(const Key('home-settings')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('settings-tab-aiAgents')));
      await tester.pump();

      expect(find.textContaining(token), findsNothing);
      expect(find.text(maskMcpAuthToken(token)), findsOneWidget);
      expect(
        _textOf(tester, const Key('mcp-token-usage')),
        contains('Authorization: Bearer'),
      );

      await tester.tap(find.byKey(const Key('mcp-token-reveal')));
      await tester.pump();
      expect(find.text(token), findsOneWidget);
      expect(
        _textOf(tester, const Key('mcp-token-usage')),
        endsWith('Authorization: Bearer $token'),
      );

      await tester.tap(find.byKey(const Key('mcp-token-copy')));
      await tester.pump();
      expect(copied, token);

      await tester.tap(find.byKey(const Key('mcp-token-regenerate')));
      await tester.pump();
      await tester.pump();
      expect(mcp.authToken, isNot(token));
      expect(store.token, mcp.authToken);
      expect(find.text(mcp.authToken!), findsOneWidget);
    },
  );

  testWidgets(
    'Screensaver tab picks photo duration and transition and syncs the slideshow',
    (tester) async {
      final harness = _Harness();
      await _pumpShell(tester, harness, photos: photos);
      await tester.tap(find.byKey(const Key('home-settings')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('settings-tab-screensaver')));
      await tester.pump();
      expect(
        find.byKey(const Key('settings-content-screensaver')),
        findsOneWidget,
      );

      for (final seconds in const [10, 20, 30, 60, 120, 300]) {
        expect(find.byKey(Key('photo-interval-$seconds')), findsOneWidget);
      }
      for (final style in PhotoFrameTransition.values) {
        expect(
          find.byKey(Key('photo-transition-${style.storageKey}')),
          findsOneWidget,
        );
        expect(find.text(style.label), findsOneWidget);
      }
      final chipKeys = tester
          .widgetList(
            find.byWidgetPredicate(
              (widget) =>
                  widget.key is ValueKey<String> &&
                  (widget.key! as ValueKey<String>).value.startsWith(
                    'photo-transition-',
                  ) &&
                  widget.key != const Key('photo-transition-description'),
            ),
          )
          .map((widget) => (widget.key! as ValueKey<String>).value)
          .toList();
      expect(chipKeys.first, 'photo-transition-all');
      expect(harness.settings.photoFrameTransition, 'all');
      expect(
        find.text(PhotoFrameTransition.all.shortDescription),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('photo-interval-120')));
      await tester.pump();
      await tester.pump();
      expect(harness.settings.photoFrameIntervalSeconds, 120);
      expect(photos.slideIntervalSeconds, 120);

      for (final style in PhotoFrameTransition.values.reversed) {
        await tester.ensureVisible(
          find.byKey(Key('photo-transition-${style.storageKey}')),
        );
        await tester.tap(
          find.byKey(Key('photo-transition-${style.storageKey}')),
        );
        await tester.pump();
        expect(harness.settings.photoFrameTransition, style.storageKey);
        expect(
          _textOf(tester, const Key('photo-transition-description')),
          style.shortDescription,
        );
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Screensaver tab picks photo order and framing and syncs the slideshow',
    (tester) async {
      final harness = _Harness();
      await _pumpShell(tester, harness, photos: photos);
      await tester.tap(find.byKey(const Key('home-settings')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('settings-tab-screensaver')));
      await tester.pump();

      final shuffle = find.byKey(const Key('photo-order-shuffle'));
      final sequential = find.byKey(const Key('photo-order-sequential'));
      final fill = find.byKey(const Key('photo-fill-fill'));
      final fit = find.byKey(const Key('photo-fill-fit'));
      expect(find.text('Shuffle'), findsOneWidget);
      expect(find.text('In order'), findsOneWidget);
      expect(find.text('Fill frame'), findsOneWidget);
      expect(find.text('Fit photo'), findsOneWidget);
      expect(harness.settings.photoFrameShuffle, isTrue);
      expect(photos.shuffleEnabled, isTrue);
      expect(harness.settings.photoFrameFillMode, 'fill');
      expect(tester.getSize(sequential).height, greaterThanOrEqualTo(48));

      await tester.ensureVisible(sequential);
      await tester.tap(sequential);
      await tester.pump();
      await tester.pump();
      expect(harness.settings.photoFrameShuffle, isFalse);
      expect(photos.shuffleEnabled, isFalse);

      await tester.tap(shuffle);
      await tester.pump();
      await tester.pump();
      expect(harness.settings.photoFrameShuffle, isTrue);
      expect(photos.shuffleEnabled, isTrue);

      await tester.ensureVisible(fit);
      await tester.tap(fit);
      await tester.pump();
      expect(harness.settings.photoFrameFillMode, 'fit');
      await tester.tap(fill);
      await tester.pump();
      expect(harness.settings.photoFrameFillMode, 'fill');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Dial UI theme applies bundled Lato to body text', (
    tester,
  ) async {
    await _pumpShell(tester, _Harness());
    final theme = tester.widget<Theme>(
      find.byKey(const Key('tablet-dial-theme')),
    );
    expect(dialFontFamily, 'Lato');
    expect(theme.data.textTheme.bodyMedium!.fontFamily, 'Lato');
    expect(theme.data.textTheme.displayLarge!.fontFamily, 'Lato');
    expect(theme.data.textTheme.labelLarge!.fontFamily, 'Lato');
    final homeClock = find.byKey(const Key('home-clock'));
    expect(
      DefaultTextStyle.of(tester.element(homeClock)).style.fontFamily,
      'Lato',
    );
  });

  group('photo frame transitions', () {
    Future<void> pumpFrame(
      WidgetTester tester,
      PhotoFrameTransition transition, {
      GooglePhotosPickerService? service,
      int intervalSeconds = 10,
      BoxFit fit = BoxFit.cover,
    }) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: AmbientPhotoFrameView(
            photosService: service,
            weatherService: weather,
            readiness: const MachineReadiness(
              MachineReadinessKind.ready,
              'Ready',
            ),
            now: _morning,
            onWake: () {},
            intervalSeconds: intervalSeconds,
            transition: transition,
            fit: fit,
          ),
        ),
      );
      await tester.pump();
    }

    Future<void> importPhotos(WidgetTester tester, int count) async {
      await tester.runAsync(() async {
        final source = await Directory.systemTemp.createTemp('frame_src');
        addTearDown(() => source.delete(recursive: true));
        final png = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
        );
        final files = <File>[];
        for (var i = 0; i < count; i++) {
          final file = File('${source.path}/photo-$i.png');
          await file.writeAsBytes([...png, i]);
          files.add(file);
        }
        expect(await photos.importLocalFiles(files), count);
      });
    }

    void expectCompositorOnly(WidgetTester tester) {
      final frame = find.byKey(const Key('ambient-photo-frame'));
      Finder within(Type type) =>
          find.descendant(of: frame, matching: find.byType(type));
      expect(within(BackdropFilter), findsNothing);
      expect(within(ShaderMask), findsNothing);
      expect(within(Opacity), findsNothing);
      expect(tester.takeException(), isNull);
    }

    Finder layer(String prefix) => find.byWidgetPredicate(
      (widget) =>
          widget is RepaintBoundary &&
          widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>).value.startsWith(prefix),
    );

    for (final transition in PhotoFrameTransition.values) {
      testWidgets('${transition.label} advances landscape scenes cleanly', (
        tester,
      ) async {
        await pumpFrame(tester, transition);
        expect(find.byKey(const Key('ambient-hud')), findsOneWidget);
        expect(layer('photo-frame-in-scene-'), findsOneWidget);
        expect(layer('photo-frame-out-'), findsNothing);

        await tester.pump(const Duration(seconds: 10));
        await tester.pump(transition.duration ~/ 2);
        expect(layer('photo-frame-out-scene-'), findsOneWidget);
        expect(layer('photo-frame-in-scene-'), findsOneWidget);
        expectCompositorOnly(tester);

        await tester.pump(transition.duration);
        await tester.pump();
        expect(layer('photo-frame-out-'), findsNothing);
        expectCompositorOnly(tester);

        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('${transition.label} advances cached photos cleanly', (
        tester,
      ) async {
        await tester.runAsync(() async {
          final source = await Directory.systemTemp.createTemp('frame_src');
          addTearDown(() => source.delete(recursive: true));
          final png = base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
          );
          final files = <File>[];
          for (var i = 0; i < 3; i++) {
            final file = File('${source.path}/photo-$i.png');
            await file.writeAsBytes([...png, i]);
            files.add(file);
          }
          expect(await photos.importLocalFiles(files), 3);
        });
        await pumpFrame(tester, transition, service: photos);
        expect(layer('photo-frame-in-photo-'), findsOneWidget);
        final image = tester.widget<Image>(
          find.descendant(
            of: layer('photo-frame-in-photo-'),
            matching: find.byType(Image),
          ),
        );
        expect(image.filterQuality, FilterQuality.low);
        expect(image.image, isA<ResizeImage>());
        expect((image.image as ResizeImage).width, 1280);

        photos.nextPhoto();
        await tester.pump();
        await tester.pump(transition.duration ~/ 2);
        expect(layer('photo-frame-out-photo-'), findsOneWidget);
        expect(layer('photo-frame-in-photo-'), findsOneWidget);
        expectCompositorOnly(tester);

        await tester.pump(transition.duration);
        await tester.pump();
        expect(layer('photo-frame-out-'), findsNothing);
        expectCompositorOnly(tester);

        await tester.pumpWidget(const SizedBox());
      });
    }

    String incomingStyle(WidgetTester tester) {
      final boundary = tester.widget<RepaintBoundary>(layer('photo-frame-in-'));
      final outer = boundary.child!;
      final inner = switch (outer) {
        FadeTransition(:final child) ||
        SlideTransition(:final child) ||
        ScaleTransition(:final child) => child,
        _ => null,
      };
      return switch ((outer, inner)) {
        (FadeTransition(), ScaleTransition()) => 'kenBurns',
        (FadeTransition(:final opacity), _) when opacity.value == 0 =>
          'dipToBlack',
        (FadeTransition(), _) => 'crossfade',
        (SlideTransition(), FadeTransition()) => 'smoothSlide',
        (SlideTransition(), _) => 'cardCover',
        (ScaleTransition(), _) => 'zoomDissolve',
        _ => 'unknown',
      };
    }

    testWidgets('All advances one concrete style per photo swap', (
      tester,
    ) async {
      Future<void> pumpStage(String key) => tester.pumpWidget(
        MaterialApp(
          home: PhotoFrameTransitionStage(
            transition: PhotoFrameTransition.all,
            displayDuration: const Duration(seconds: 10),
            slideKey: key,
            child: const ColoredBox(color: Colors.black),
          ),
        ),
      );

      await pumpStage('slide-0');
      final observed = <String>[];
      for (var swap = 1; swap <= 7; swap++) {
        await pumpStage('slide-$swap');
        await tester.pump(const Duration(milliseconds: 100));
        observed.add(incomingStyle(tester));
        await tester.pump(const Duration(seconds: 2));
        expect(layer('photo-frame-out-'), findsNothing);
      }
      expect(observed, [
        for (final style in PhotoFrameTransition.cycle) style.storageKey,
        'crossfade',
      ]);
      expectCompositorOnly(tester);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a concrete style is used for every swap', (tester) async {
      Future<void> pumpStage(String key) => tester.pumpWidget(
        MaterialApp(
          home: PhotoFrameTransitionStage(
            transition: PhotoFrameTransition.smoothSlide,
            displayDuration: const Duration(seconds: 10),
            slideKey: key,
            child: const ColoredBox(color: Colors.black),
          ),
        ),
      );

      await pumpStage('slide-0');
      for (var swap = 1; swap <= 3; swap++) {
        await pumpStage('slide-$swap');
        await tester.pump(const Duration(milliseconds: 100));
        expect(incomingStyle(tester), 'smoothSlide');
        await tester.pump(const Duration(seconds: 2));
      }
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Fit photo paints a shader-free ambient backdrop', (
      tester,
    ) async {
      await importPhotos(tester, 2);
      await pumpFrame(
        tester,
        PhotoFrameTransition.crossfade,
        service: photos,
        fit: BoxFit.contain,
      );
      final incoming = layer('photo-frame-in-photo-');
      Finder inside(Key key) =>
          find.descendant(of: incoming, matching: find.byKey(key));
      final backdrop = tester.widget<Image>(
        inside(const Key('ambient-photo-backdrop')),
      );
      expect(backdrop.image, isA<ResizeImage>());
      expect((backdrop.image as ResizeImage).width, 32);
      expect(backdrop.fit, BoxFit.cover);
      expect(backdrop.filterQuality, FilterQuality.medium);
      expect(backdrop.gaplessPlayback, isTrue);
      expect(
        tester
            .widget<ColoredBox>(inside(const Key('ambient-photo-scrim')))
            .color,
        const Color(0x6B000000),
      );
      final vignette = tester.widget<DecoratedBox>(
        inside(const Key('ambient-photo-vignette')),
      );
      final gradient =
          (vignette.decoration as BoxDecoration).gradient! as LinearGradient;
      expect(gradient.stops, [0, 0.28, 0.72, 1]);
      expect(inside(const Key('ambient-photo-image')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('ambient-photo-frame')),
          matching: find.byType(ImageFiltered),
        ),
        findsNothing,
      );
      expectCompositorOnly(tester);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Fill frame keeps the full-bleed legibility scrim', (
      tester,
    ) async {
      await importPhotos(tester, 2);
      await pumpFrame(tester, PhotoFrameTransition.crossfade, service: photos);
      expect(find.byKey(const Key('ambient-photo-backdrop')), findsNothing);
      expect(find.byKey(const Key('ambient-legibility-scrim')), findsOneWidget);
      final corner = find.byKey(const Key('ambient-corner-legibility'));
      expect(corner, findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('ambient-hud')),
          matching: corner,
        ),
        findsOneWidget,
      );
      expect(tester.getTopLeft(corner), Offset.zero);
      expect(tester.getSize(corner).width, closeTo(1280 * 0.37, 0.5));
      expect(tester.getSize(corner).height, closeTo(800 * 0.42, 0.5));
      final cornerGradient =
          (tester
                          .widget<DecoratedBox>(
                            find.descendant(
                              of: corner,
                              matching: find.byType(DecoratedBox),
                            ),
                          )
                          .decoration
                      as BoxDecoration)
                  .gradient!
              as RadialGradient;
      expect(cornerGradient.center, Alignment.topLeft);
      expect(cornerGradient.colors, const [
        Color(0x61000000),
        Color(0x00000000),
      ]);
      expectCompositorOnly(tester);
      expect(
        tester.getTopLeft(find.byKey(const Key('ambient-clock'))),
        const Offset(28, 48),
      );
      expect(
        tester.getBottomLeft(find.byKey(const Key('ambient-weather'))),
        const Offset(28, 800 - 24),
      );
      expect(
        tester.getBottomRight(find.byKey(const Key('ambient-readiness'))),
        const Offset(1280 - 28, 800 - 24),
      );
      expect(
        tester.getSize(find.byKey(const Key('ambient-readiness'))).height,
        40,
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Fit photo moves the HUD into the pillarbox margins', (
      tester,
    ) async {
      await importPhotos(tester, 2);
      await pumpFrame(
        tester,
        PhotoFrameTransition.crossfade,
        service: photos,
        fit: BoxFit.contain,
      );
      for (var attempt = 0; attempt < 20; attempt++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        if (find
            .byKey(const Key('ambient-photo-edges'))
            .evaluate()
            .isNotEmpty) {
          break;
        }
      }
      expect(find.byKey(const Key('ambient-photo-edges')), findsOneWidget);
      expect(find.byKey(const Key('ambient-legibility-scrim')), findsNothing);
      expect(find.byKey(const Key('ambient-corner-legibility')), findsNothing);
      const photoLeft = (1280 - 800) / 2;
      for (final key in const ['ambient-clock', 'ambient-weather']) {
        expect(
          tester.getTopRight(find.byKey(Key(key))).dx,
          lessThanOrEqualTo(photoLeft - 12),
        );
      }
      expect(
        tester.getTopLeft(find.byKey(const Key('ambient-readiness'))).dx,
        greaterThanOrEqualTo(1280 - photoLeft + 12),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('clock and date sit 4 dp apart with unblurred shadows', (
      tester,
    ) async {
      await pumpFrame(tester, PhotoFrameTransition.crossfade);
      final clock = find.byKey(const Key('ambient-clock'));
      final clockRow = find.descendant(
        of: clock,
        matching: find.byType(FittedBox),
      );
      final date = find.byKey(const Key('ambient-date'));
      expect(tester.getTopLeft(date).dy - tester.getBottomLeft(clockRow).dy, 4);
      for (final text in tester.widgetList<Text>(
        find.descendant(of: clock, matching: find.byType(Text)),
      )) {
        expect(text.style!.shadows, isNotEmpty);
        for (final shadow in text.style!.shadows!) {
          expect(shadow.blurRadius, 0);
        }
      }
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('screensaver clock, date and HUD pills use bundled Lato', (
      tester,
    ) async {
      await pumpFrame(tester, PhotoFrameTransition.crossfade);
      TextStyle styleOf(Finder text) => tester.widget<Text>(text).style!;
      final clockTexts = find.descendant(
        of: find.byKey(const Key('ambient-clock')),
        matching: find.byType(Text),
      );
      final clock = styleOf(
        find.descendant(
          of: find.byKey(const Key('ambient-clock')),
          matching: find.textContaining(':'),
        ),
      );
      expect(clock.fontFamily, 'Lato');
      expect(clock.fontSize, 74);
      expect(clock.fontWeight, FontWeight.w400);
      expect(clock.fontFeatures, contains(const FontFeature.tabularFigures()));
      final meridiem = styleOf(
        find.descendant(
          of: find.byKey(const Key('ambient-clock')),
          matching: find.text('AM'),
        ),
      );
      expect(meridiem.fontFamily, 'Lato');
      expect(meridiem.fontWeight, FontWeight.w700);
      expect(styleOf(find.byKey(const Key('ambient-date'))).fontFamily, 'Lato');
      for (final text in tester.widgetList<Text>(clockTexts)) {
        expect(text.style!.fontFamily, 'Lato');
      }
      for (final pill in const ['ambient-weather', 'ambient-readiness']) {
        final pillTexts = tester.widgetList<Text>(
          find.descendant(
            of: find.byKey(Key(pill)),
            matching: find.byType(Text),
          ),
        );
        expect(pillTexts, isNotEmpty);
        for (final text in pillTexts) {
          expect(text.style!.fontFamily, 'Lato');
          expect(text.style!.fontSize, 15);
          expect(text.style!.fontWeight, FontWeight.w700);
        }
      }
      await tester.pumpWidget(const SizedBox());
    });

    group('screensaver system UI', () {
      late List<MethodCall> calls;

      setUp(() => calls = []);

      Future<void> recordPlatformCalls(WidgetTester tester) async {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method.startsWith('SystemChrome.setEnabledSystemUI')) {
              calls.add(call);
            }
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );
      }

      testWidgets('Android hides the status bar and restores it on wake', (
        tester,
      ) async {
        await recordPlatformCalls(tester);
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        try {
          await pumpFrame(tester, PhotoFrameTransition.crossfade);
          expect(calls, hasLength(1));
          expect(calls.single.method, 'SystemChrome.setEnabledSystemUIMode');
          expect(calls.single.arguments, 'SystemUiMode.immersiveSticky');

          await tester.pumpWidget(const SizedBox());
          expect(calls, hasLength(2));
          expect(calls.last.method, 'SystemChrome.setEnabledSystemUIOverlays');
          expect(calls.last.arguments, ['SystemUiOverlay.top']);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });

      testWidgets('non-Android platforms leave system UI alone', (
        tester,
      ) async {
        await recordPlatformCalls(tester);
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        try {
          await pumpFrame(tester, PhotoFrameTransition.crossfade);
          await tester.pumpWidget(const SizedBox());
          expect(calls, isEmpty);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    });

    group('ambient HUD layout', () {
      const tablet = Size(962, 601);

      test('portrait photos put the HUD in the pillarbox margins', () {
        final layout = AmbientHudLayout.resolve(
          screen: tablet,
          fit: BoxFit.contain,
          photoAspectRatio: 3 / 4,
        );
        expect(layout.inMargins, isTrue);
        expect(layout.clockMaxWidth, 200);
        expect(layout.pillMaxWidth, 200);
      });

      test('narrow margins shrink the HUD and keep 12 dp clearance', () {
        final layout = AmbientHudLayout.resolve(
          screen: tablet,
          fit: BoxFit.contain,
          photoAspectRatio: 1,
        );
        final margin = containedPhotoRect(tablet, 1).left;
        expect(layout.inMargins, isTrue);
        expect(layout.pillMaxWidth, closeTo(margin - 28 - 12, 0.001));
      });

      test('landscape, letterboxed, unknown and full-bleed photos overlay', () {
        for (final (fit, ratio) in [
          (BoxFit.contain, 3 / 2),
          (BoxFit.contain, 21 / 9),
          (BoxFit.contain, null),
          (BoxFit.cover, 3 / 4),
        ]) {
          final layout = AmbientHudLayout.resolve(
            screen: tablet,
            fit: fit,
            photoAspectRatio: ratio,
          );
          expect(layout.inMargins, isFalse);
          expect(layout.clockMaxWidth, 200);
        }
      });

      test('contained photo rect centres the photo', () {
        expect(
          containedPhotoRect(const Size(1000, 600), 0.5),
          const Rect.fromLTWH(350, 0, 300, 600),
        );
        expect(
          containedPhotoRect(const Size(1000, 600), 2.5),
          const Rect.fromLTWH(0, 100, 1000, 400),
        );
      });
    });

    test('fill modes map to cover and contain', () {
      expect(photoFrameBoxFit('fill'), BoxFit.cover);
      expect(photoFrameBoxFit('fit'), BoxFit.contain);
      expect(photoFrameBoxFit('bogus'), BoxFit.cover);
    });

    testWidgets('Fill frame covers the screen edge to edge', (tester) async {
      await importPhotos(tester, 2);
      await pumpFrame(tester, PhotoFrameTransition.crossfade, service: photos);
      final image = tester.widget<Image>(
        find.byKey(const Key('ambient-photo-image')),
      );
      expect(image.fit, BoxFit.cover);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Fit photo letterboxes over the deep backdrop', (tester) async {
      await importPhotos(tester, 2);
      await pumpFrame(
        tester,
        PhotoFrameTransition.crossfade,
        service: photos,
        fit: BoxFit.contain,
      );
      final imageFinder = find.byKey(const Key('ambient-photo-image'));
      final image = tester.widget<Image>(imageFinder);
      expect(image.fit, BoxFit.contain);
      expect(image.alignment, Alignment.center);
      final backdrop = find.ancestor(
        of: imageFinder,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is ColoredBox && widget.color == photoFrameBackdropColor,
        ),
      );
      expect(backdrop, findsNWidgets(2));
      expect(tester.getSize(imageFinder), const Size(1280, 800));

      photos.nextPhoto();
      await tester.pump();
      await tester.pump(PhotoFrameTransition.crossfade.duration ~/ 2);
      expect(
        tester
            .widgetList<Image>(find.byKey(const Key('ambient-photo-image')))
            .map((image) => image.fit),
        everyElement(BoxFit.contain),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('changing the interval restarts the scene timer', (
      tester,
    ) async {
      await pumpFrame(tester, PhotoFrameTransition.crossfade);
      await pumpFrame(
        tester,
        PhotoFrameTransition.crossfade,
        intervalSeconds: 60,
      );
      await tester.pump(const Duration(seconds: 30));
      expect(layer('photo-frame-out-'), findsNothing);
      await tester.pump(const Duration(seconds: 30));
      await tester.pump(const Duration(milliseconds: 450));
      expect(layer('photo-frame-out-scene-'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('machine auto-connect', () {
    testWidgets('mount starts an automatic connect when idle and offline', (
      tester,
    ) async {
      final manager = FakeConnectionManager();
      await _pumpShell(tester, _Harness(), connectionManager: manager);

      expect(manager.automaticConnectCalls, 1);
      expect(manager.scanAndConnectCalls, 0);
      expect(
        _textOf(tester, const Key('home-readiness')),
        'Offline · Tap to connect',
      );
    });

    testWidgets('no automatic connect while a scan is already running', (
      tester,
    ) async {
      final manager = FakeConnectionManager()
        ..emitStatus(const ConnectionStatus(phase: ConnectionPhase.scanning));
      await _pumpShell(tester, _Harness(), connectionManager: manager);

      expect(manager.connectCalls, 0);
      expect(_textOf(tester, const Key('home-readiness')), 'Scanning…');

      manager.emitStatus(
        const ConnectionStatus(phase: ConnectionPhase.connectingMachine),
      );
      await tester.pump();
      await tester.pump();
      expect(_textOf(tester, const Key('home-readiness')), 'Connecting…');

      await tester.tap(find.byKey(const Key('home-status-pill')));
      await tester.pump();
      expect(manager.scanAndConnectCalls, 0);
    });

    testWidgets('tapping the disconnected status pill scans and connects', (
      tester,
    ) async {
      final manager = FakeConnectionManager();
      await _pumpShell(tester, _Harness(), connectionManager: manager);

      await tester.tap(find.byKey(const Key('home-status-pill')));
      await tester.pump();
      expect(manager.scanAndConnectCalls, 1);
    });

    testWidgets('a connected machine is not reconnected on mount', (
      tester,
    ) async {
      final manager = FakeConnectionManager();
      final harness = _Harness();
      harness.de1
        ..connectedOverride = harness.machine
        ..de1Subject.add(harness.machine);
      await _pumpShell(tester, harness, connectionManager: manager);

      expect(manager.connectCalls, 0);
      expect(
        _textOf(tester, const Key('home-readiness')),
        isNot(contains('Tap to connect')),
      );
    });
  });

  group('12-hour and 24-hour clocks', () {
    Finder clockText(Key container, String text) =>
        find.descendant(of: find.byKey(container), matching: find.text(text));

    for (final (use24Hour, homeLabel, hourLabel) in [
      (true, '22:00', '10:00'),
      (false, '10:00 PM', '10:00 AM'),
    ]) {
      final mode = use24Hour ? '24-hour' : '12-hour';

      testWidgets('home clock renders $homeLabel in $mode mode', (
        tester,
      ) async {
        final harness = _Harness()..now = _evening;
        await _pumpShell(
          tester,
          harness,
          weather: weather,
          use24Hour: use24Hour,
        );
        expect(clockText(const Key('home-clock'), homeLabel), findsOneWidget);
      });

      testWidgets('photo frame clock follows $mode mode', (tester) async {
        final harness = _Harness()..now = _evening;
        await _pumpShell(
          tester,
          harness,
          photoFrame: true,
          weather: weather,
          photos: photos,
          use24Hour: use24Hour,
        );
        expect(
          clockText(const Key('ambient-clock'), use24Hour ? '22:00' : '10:00'),
          findsOneWidget,
        );
        expect(
          clockText(const Key('ambient-clock'), 'PM'),
          use24Hour ? findsNothing : findsOneWidget,
        );
      });

      testWidgets('weather hourly labels follow $mode mode', (tester) async {
        await _pumpShell(
          tester,
          _Harness(),
          weather: weather,
          use24Hour: use24Hour,
        );
        await tester.tap(find.byKey(const Key('home-weather')));
        await tester.pump();
        expect(
          clockText(const Key('weather-hourly'), hourLabel),
          findsOneWidget,
        );
      });
    }

    test('formatters pad 24-hour times and keep 12-hour meridiems', () {
      final morning = DateTime(2026, 12, 20, 8, 5);
      final evening = DateTime(2026, 12, 20, 20, 27);
      expect(formatClockWithMeridiem(morning, use24Hour: true), '08:05');
      expect(formatClockWithMeridiem(evening, use24Hour: true), '20:27');
      expect(formatClockWithMeridiem(evening), '8:27 PM');
      expect(
        formatRelativeDay(evening, evening, use24Hour: true),
        'Today · 20:27',
      );
    });
  });

  group('long-string overflow stress at the Teclast P80X 962x601 viewport', () {
    for (final (style, text) in [
      ('multi-word', _longWordy),
      ('unbroken', _longUnbroken),
    ]) {
      testWidgets('$style ~120-character strings never overflow any screen', (
        tester,
      ) async {
        expect(text.length, inInclusiveRange(110, 130));
        Finder inside(Key key, String value) => find.descendant(
          of: find.byKey(key),
          matching: find.textContaining(value),
        );

        final location = WeatherLocation(
          name: text,
          admin1: text,
          country: text,
          latitude: 45.52,
          longitude: -122.68,
        );
        final longSnapshot = parseForecast(
          _forecastJson(),
          location: location,
          unit: WeatherUnit.fahrenheit,
          fetchedAt: _morning,
        );
        final preferences = await SharedPreferences.getInstance();
        await tester.runAsync(() async {
          await preferences.setString(
            weatherLocationPrefKey,
            jsonEncode(location.toJson()),
          );
          await preferences.setString(
            weatherSnapshotPrefKey,
            jsonEncode(longSnapshot.toJson()),
          );
        });
        final longWeather = _LongConditionWeatherService(
          preferences: preferences,
          client: MockClient((_) async => http.Response('{}', 500)),
          clock: () => _morning,
          label: text,
        );
        addTearDown(longWeather.dispose);
        await tester.runAsync(longWeather.initialize);
        expect(longWeather.snapshot?.conditionLabel, text);
        expect(longWeather.snapshot?.location.name, text);

        final harness = _Harness();
        final longProfile = harness.workflow.currentWorkflow.profile.copyWith(
          title: text,
          notes: text,
          author: text,
        );
        harness.workflow.updateWorkflow(profile: longProfile);
        final storage = _FakeShotStorage([
          domain.ShotRecord(
            id: 'long-shot',
            timestamp: _morning.subtract(const Duration(hours: 1)),
            measurements: const [],
            workflow: harness.workflow.currentWorkflow,
            annotations: ShotAnnotations(actualYield: 36, espressoNotes: text),
          ),
        ]);
        final otherTitle = '${text.substring(0, text.length - 2)} B';
        final profiles = _FakeProfileController([
          records.ProfileRecord.create(profile: longProfile),
          records.ProfileRecord.create(
            profile: longProfile.copyWith(title: otherTitle),
            isDefault: true,
          ),
        ]);
        final mcp = McpServerService(clock: () => _morning);
        addTearDown(mcp.dispose);
        mcp.registry.register(
          McpToolDefinition(
            name: 'get_machine_status',
            description: 'Live machine status',
            inputSchema: const {'type': 'object', 'properties': {}},
            handler: (_) async => {'state': 'idle'},
            summarize: (_, _) => text,
          ),
        );

        await _expectNoLayoutErrors(tester, 'Dial Home', () async {
          await _pumpShell(
            tester,
            harness,
            weather: longWeather,
            photos: photos,
            mcp: mcp,
            shotStorage: storage,
            profileController: profiles,
          );
          await _connectMachine(tester, harness);
          expect(_textOf(tester, const Key('home-recipe-title')), text);
          expect(inside(const Key('home-weather'), text), findsOneWidget);
          expect(inside(const Key('home-last-shot'), text), findsOneWidget);
        });

        await _expectNoLayoutErrors(tester, 'Ambient Photo Frame', () async {
          await tester.tap(find.byKey(const Key('home-photo-frame')));
          await tester.pump();
          expect(inside(const Key('ambient-weather'), text), findsOneWidget);
          await tester.tap(find.byKey(const Key('ambient-photo-frame')));
          await tester.pump();
          expect(find.byKey(const Key('dial-target-yield')), findsOneWidget);
        });

        await _expectNoLayoutErrors(tester, 'Recipes panel', () async {
          await tester.tap(find.byKey(const Key('home-recipe')));
          await tester.pump();
          await tester.pump();
          expect(find.byKey(const Key('recipes-panel')), findsOneWidget);
          expect(_textOf(tester, const Key('recipes-detail-title')), text);
          await tester.tap(find.text(otherTitle));
          await tester.pump();
          expect(
            _textOf(tester, const Key('recipes-detail-title')),
            otherTitle,
          );
          await tester.tap(find.byKey(const Key('recipes-apply')));
          await tester.pump();
          expect(find.byKey(const Key('dial-notice')), findsOneWidget);
          expect(_textOf(tester, const Key('home-recipe-title')), otherTitle);
        });

        await _expectNoLayoutErrors(tester, 'Shot History panel', () async {
          await tester.tap(find.byKey(const Key('home-last-shot')));
          await tester.pump();
          await tester.pump();
          expect(find.byKey(const Key('shot-history-panel')), findsOneWidget);
          expect(_textOf(tester, const Key('shot-detail-title')), text);
          expect(find.text(text), findsNWidgets(3));
          await tester.tap(find.byKey(const Key('shot-repeat')));
          await tester.pump();
          expect(find.byKey(const Key('dial-notice')), findsOneWidget);
        });

        await _expectNoLayoutErrors(tester, 'Weather panel', () async {
          await tester.tap(find.byKey(const Key('home-weather')));
          await tester.pump();
          expect(find.byKey(const Key('weather-panel')), findsOneWidget);
          expect(find.text(text), findsOneWidget);
          expect(
            _textOf(tester, const Key('weather-location-name')),
            location.displayName,
          );
          await tester.tap(find.byKey(const Key('dial-panel-back')));
          await tester.pump();
        });

        await _expectNoLayoutErrors(tester, 'Settings panel', () async {
          await tester.tap(find.byKey(const Key('home-settings')));
          await tester.pump();
          await tester.tap(find.byKey(const Key('settings-tab-googlePhotos')));
          await tester.pump();
          await tester.enterText(
            find.byKey(const Key('photos-client-id')),
            text,
          );
          await tester.pump();
          await tester.tap(find.byKey(const Key('photos-save-client')));
          await tester.pump();
          await tester.pump();
          expect(photos.clientId, text);
          expect(find.text(text), findsOneWidget);

          await mcp.handleJsonRpcMessage({
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'tools/call',
            'params': {
              'name': 'get_machine_status',
              'arguments': <String, dynamic>{},
            },
          });
          for (final tab in SettingsTab.values) {
            await tester.ensureVisible(
              find.byKey(Key('settings-tab-${tab.name}')),
            );
            await tester.tap(find.byKey(Key('settings-tab-${tab.name}')));
            await tester.pump();
            expect(find.byKey(Key('settings-content-${tab.name}')), findsOne);
          }
          await tester.tap(find.byKey(const Key('settings-tab-aiAgents')));
          await tester.pump();
          expect(find.text(text), findsOneWidget);
        });
      });
    }
  });

  group('Android status bar inset', () {
    const statusBar = 24.0;
    const screen = Size(962, 601);

    Future<void> pumpWithStatusBar(
      WidgetTester tester,
      _Harness harness, {
      bool photoFrame = false,
      StorageService? shotStorage,
      ProfileController? profileController,
    }) async {
      await _pumpShell(
        tester,
        harness,
        weather: weather,
        photos: photos,
        photoFrame: photoFrame,
        shotStorage: shotStorage,
        profileController: profileController,
      );
      tester.view.padding = const FakeViewPadding(top: statusBar);
      await tester.pump();
      await _connectMachine(tester, harness);
    }

    void expectClearOfStatusBar(WidgetTester tester, String name) {
      expect(
        tester.getRect(find.byType(DialBackdrop)),
        rectMoreOrLessEquals(Offset.zero & screen, epsilon: 0.5),
        reason: '$name backdrop fills the screen behind the status bar',
      );
      final content = find.byWidgetPredicate(
        (widget) =>
            widget is Text ||
            widget is InkWell ||
            widget is GlassPane ||
            widget is DialInstrument ||
            widget is DialRoundButton ||
            widget is DialPillButton,
      );
      expect(content, findsWidgets, reason: name);
      for (final element in content.evaluate()) {
        final rect = tester.getRect(find.byWidget(element.widget).first);
        expect(
          rect.top,
          greaterThanOrEqualTo(statusBar),
          reason: '$name: ${element.widget}',
        );
        expect(
          rect.right,
          lessThanOrEqualTo(screen.width),
          reason: '$name: ${element.widget}',
        );
      }
    }

    testWidgets('home, editors and panels stay below the status bar', (
      tester,
    ) async {
      final harness = _Harness();
      await pumpWithStatusBar(
        tester,
        harness,
        shotStorage: _FakeShotStorage([
          domain.ShotRecord(
            id: 'shot',
            timestamp: _morning.subtract(const Duration(hours: 1)),
            measurements: const [],
            workflow: harness.workflow.currentWorkflow,
          ),
        ]),
        profileController: _FakeProfileController([
          records.ProfileRecord.create(
            profile: harness.workflow.currentWorkflow.profile,
          ),
        ]),
      );
      expectClearOfStatusBar(tester, 'Home');

      await tester.tap(find.byKey(const Key('home-tank')));
      await tester.pump();
      expect(find.text('Done'), findsOneWidget);
      expectClearOfStatusBar(tester, 'Tank editor');
      await tester.tap(find.text('Done'));
      await tester.pump();

      for (final (opener, panel) in [
        ('home-recipe', 'recipes-panel'),
        ('home-last-shot', 'shot-history-panel'),
        ('home-weather', 'weather-panel'),
        ('home-settings', 'settings-panel'),
      ]) {
        await tester.tap(find.byKey(Key(opener)));
        await tester.pump();
        await tester.pump();
        expect(find.byKey(Key(panel)), findsOneWidget);
        expectClearOfStatusBar(tester, panel);
        await tester.tap(find.byKey(const Key('dial-panel-back')));
        await tester.pump();
      }
    });

    testWidgets('live brew and its summary stay below the status bar', (
      tester,
    ) async {
      final harness = _Harness();
      await pumpWithStatusBar(tester, harness);

      harness.machine.emitStateAndSubstate(
        MachineState.espresso,
        MachineSubstate.pouring,
      );
      await tester.pump();
      await tester.pump();
      expect(find.byType(LiveBrewView), findsOneWidget);
      expectClearOfStatusBar(tester, 'Live brew');

      harness.machine.emitStateAndSubstate(
        MachineState.idle,
        MachineSubstate.idle,
      );
      await tester.pump();
      await tester.pump();
      expect(find.byType(ShotSummaryView), findsOneWidget);
      expectClearOfStatusBar(tester, 'Shot summary');
    });

    testWidgets('the photo frame still covers the whole screen', (
      tester,
    ) async {
      await pumpWithStatusBar(tester, _Harness(), photoFrame: true);
      expect(
        tester.getRect(find.byKey(const Key('ambient-photo-frame'))),
        rectMoreOrLessEquals(Offset.zero & screen, epsilon: 0.5),
      );
    });
  });

  group('screensaver wake-up behavior', () {
    testWidgets(
      'tapping screensaver wakes a sleeping machine so heating begins',
      (tester) async {
        final harness = _Harness();
        await _pumpShell(tester, harness, photoFrame: true);
        await _connectMachine(tester, harness);

        harness.machine.emitStateAndSubstate(
          MachineState.sleeping,
          MachineSubstate.idle,
        );
        await tester.pump();
        expect(find.byKey(const Key('ambient-photo-frame')), findsOneWidget);
        expect(harness.de1.requested, isEmpty);

        await tester.tap(find.byKey(const Key('ambient-photo-frame')));
        await tester.pump();

        expect(find.byKey(const Key('ambient-photo-frame')), findsNothing);
        expect(find.byKey(const Key('dial-target-yield')), findsOneWidget);
        expect(harness.de1.requested, [MachineState.idle]);
      },
    );

    testWidgets(
      'tapping screensaver does not send wake when machine is offline',
      (tester) async {
        final offline = _Harness();
        await _pumpShell(tester, offline, photoFrame: true);
        await tester.tap(find.byKey(const Key('ambient-photo-frame')));
        await tester.pump();
        expect(find.byKey(const Key('dial-target-yield')), findsOneWidget);
        expect(offline.de1.requested, isEmpty);
        expect(find.text('Connect your machine first'), findsNothing);
      },
    );

    testWidgets(
      'tapping screensaver does not send wake when machine is already heating',
      (tester) async {
        final heating = _Harness();
        await _pumpShell(tester, heating, photoFrame: true);
        await _connectMachine(tester, heating);
        heating.machine.emitStateAndSubstate(
          MachineState.heating,
          MachineSubstate.idle,
        );
        await tester.pump();

        await tester.tap(find.byKey(const Key('ambient-photo-frame')));
        await tester.pump();
        expect(find.byKey(const Key('dial-target-yield')), findsOneWidget);
        expect(heating.de1.requested, isEmpty);
      },
    );
  });
}
