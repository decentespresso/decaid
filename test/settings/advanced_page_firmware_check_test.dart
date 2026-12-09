import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/firmware/firmware_release_manifest.dart';
import 'package:reaprime/src/services/firmware/firmware_release_source.dart';
import 'package:reaprime/src/settings/advanced_page.dart';
import 'package:reaprime/src/settings/firmware_release_check_section.dart';
import 'package:reaprime/src/settings/settings_controller.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../helpers/mock_settings_service.dart';
import '../unit/services/firmware/release_fixtures.dart';

const _buttonKey = Key('advanced-firmware-check');
const _pendingKey = Key('advanced-firmware-check-pending');

final _checkedAt = DateTime.utc(2026, 1, 2, 3, 4);

FirmwareReleaseCandidate _candidate({String releaseVersion = '1.2.3'}) {
  final descriptor = FirmwareReleaseDescriptor.fromJson(
    validDescriptorJson(releaseVersion: releaseVersion),
    imageFormatProfiles: provisionalImageFormatProfiles,
  );
  final tag = descriptor.releaseTag;
  return FirmwareReleaseCandidate(
    repository: 'decentespresso/decent-firmware',
    releaseId: 4242,
    releaseTag: tag,
    releaseVersion: descriptor.releaseVersion,
    isPrerelease: false,
    descriptorAssetId: 11,
    descriptorUrl: Uri.parse('https://example.invalid/descriptor.json'),
    descriptorByteLength: 640,
    descriptorSha256:
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    archiveAssetId: 12,
    archiveUrl: Uri.parse('https://example.invalid/firmware.zip'),
    archiveByteLength: fixtureArchiveByteLength,
    archiveSha256: fixtureArchiveSha256,
    descriptor: descriptor,
  );
}

FirmwareReleaseCheck _available({String releaseVersion = '1.2.3'}) =>
    FirmwareReleaseCheck(
      family: FirmwareReleaseFamily.de1,
      channel: FirmwareReleaseChannel.stable,
      status: FirmwareReleaseCheckStatus.available,
      candidate: _candidate(releaseVersion: releaseVersion),
      checkedAt: _checkedAt,
    );

FirmwareReleaseCheck _check({
  required FirmwareReleaseCheckStatus status,
  FirmwareReleaseCheckIssue? issue,
  FirmwareReleaseLastKnown? lastKnown,
}) => FirmwareReleaseCheck(
  family: FirmwareReleaseFamily.de1,
  channel: FirmwareReleaseChannel.stable,
  status: status,
  issue: issue,
  lastKnown: lastKnown,
);

Future<void> _pumpSection(
  WidgetTester tester,
  Future<FirmwareReleaseCheck> Function() check,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(body: FirmwareReleaseCheckSection(check: check)),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('runs one check per tap and shows progress while pending', (
    tester,
  ) async {
    final completer = Completer<FirmwareReleaseCheck>();
    var calls = 0;
    await _pumpSection(tester, () {
      calls++;
      return completer.future;
    });

    await tester.tap(find.byKey(_buttonKey));
    await tester.pump();

    expect(calls, 1);
    expect(find.byKey(_pendingKey), findsOneWidget);
    expect(find.text('Checking for published firmware...'), findsOneWidget);
    expect(
      tester.widget<ButtonStyleButton>(find.byKey(_buttonKey)).enabled,
      isFalse,
    );

    await tester.tap(find.byKey(_buttonKey), warnIfMissed: false);
    await tester.pump();
    expect(calls, 1);

    completer.complete(_available());
    await tester.pumpAndSettle();

    expect(find.byKey(_pendingKey), findsNothing);
    expect(find.text('Published release 1.2.3'), findsOneWidget);
    expect(find.text('Firmware build 1358'), findsOneWidget);
    expect(
      tester.widget<ButtonStyleButton>(find.byKey(_buttonKey)).enabled,
      isTrue,
    );
  });

  testWidgets('reports a published release without implying it is installed', (
    tester,
  ) async {
    await _pumpSection(tester, () async => _available());

    await tester.tap(find.byKey(_buttonKey));
    await tester.pumpAndSettle();

    expect(find.text('Published release 1.2.3'), findsOneWidget);
    expect(find.text('Firmware build 1358'), findsOneWidget);
    expect(
      find.text(
        'This check does not tell you what firmware is installed on '
        'your machine.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('up to date'), findsNothing);
    expect(find.textContaining('compatible'), findsNothing);
    expect(find.textContaining('Install'), findsNothing);
  });

  testWidgets('reports a completed scan that published nothing', (
    tester,
  ) async {
    await _pumpSection(
      tester,
      () async => _check(status: FirmwareReleaseCheckStatus.nonePublished),
    );

    await tester.tap(find.byKey(_buttonKey));
    await tester.pumpAndSettle();

    expect(find.text('No firmware published for DE1 stable.'), findsOneWidget);
    expect(find.textContaining('Previously observed'), findsNothing);
  });

  testWidgets('names the failure and labels earlier evidence as previously '
      'observed', (tester) async {
    final identity = _candidate(releaseVersion: '1.1.0').identity;
    await _pumpSection(
      tester,
      () async => _check(
        status: FirmwareReleaseCheckStatus.failed,
        issue: FirmwareReleaseCheckIssue.selectedReleaseMalformed,
        lastKnown: FirmwareReleaseLastKnown(
          status: FirmwareReleaseCheckStatus.available,
          identity: identity,
          checkedAt: _checkedAt,
          age: const Duration(hours: 3),
        ),
      ),
    );

    await tester.tap(find.byKey(_buttonKey));
    await tester.pumpAndSettle();

    expect(
      find.text('The newest published release could not be read.'),
      findsOneWidget,
    );
    expect(find.text('selected_release_malformed'), findsOneWidget);
    expect(find.text('Previously observed: release 1.1.0'), findsOneWidget);
    expect(find.textContaining('2026-01-02 03:04 UTC'), findsOneWidget);
    expect(find.text('This earlier result is not current.'), findsOneWidget);
    expect(find.textContaining('Published release'), findsNothing);
  });

  testWidgets('reports an unavailable source', (tester) async {
    await _pumpSection(
      tester,
      () async => _check(
        status: FirmwareReleaseCheckStatus.unavailable,
        issue: FirmwareReleaseCheckIssue.sourceUnavailable,
      ),
    );

    await tester.tap(find.byKey(_buttonKey));
    await tester.pumpAndSettle();

    expect(find.text('The firmware source is unavailable.'), findsOneWidget);
    expect(find.text('source_unavailable'), findsOneWidget);
  });

  testWidgets('ignores a result that arrives after the section is disposed', (
    tester,
  ) async {
    final completer = Completer<FirmwareReleaseCheck>();
    await _pumpSection(tester, () => completer.future);

    await tester.tap(find.byKey(_buttonKey));
    await tester.pump();
    expect(find.byKey(_pendingKey), findsOneWidget);

    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: SizedBox())),
    );
    completer.complete(_available());
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });

  testWidgets('Advanced offers the check on demand through the supplied '
      'callback', (tester) async {
    final controller = SettingsController(MockSettingsService());
    addTearDown(controller.dispose);
    await controller.loadSettings();

    var calls = 0;
    await tester.pumpWidget(
      ShadApp(
        home: AdvancedPage(
          controller: controller,
          firmwareReleaseCheck: () async {
            calls++;
            return _available();
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(calls, 0);

    final button = find.byKey(_buttonKey);
    await tester.scrollUntilVisible(button, 300);
    await tester.tap(button);
    await tester.pumpAndSettle();

    expect(calls, 1);
    expect(find.text('Published release 1.2.3'), findsOneWidget);
  });

  testWidgets('Advanced hides the check when no discovery is wired', (
    tester,
  ) async {
    final controller = SettingsController(MockSettingsService());
    addTearDown(controller.dispose);
    await controller.loadSettings();

    await tester.pumpWidget(
      ShadApp(home: AdvancedPage(controller: controller)),
    );
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(find.text('Simulated Devices'), 300);
    expect(find.byType(FirmwareReleaseCheckSection), findsNothing);
    expect(find.byKey(_buttonKey), findsNothing);
  });
}
