import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/account/shot_publication_prompter.dart';
import 'package:reaprime/src/services/account/shot_publication_authorizer.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

const _details = ShotPublicationPromptDetails(
  skinLabel: 'Streamline',
  serial: 'DE1-123',
  shotId: '1700000000',
  offerAlwaysAllow: true,
);

void main() {
  late GlobalKey<NavigatorState> navigatorKey;

  setUp(() => navigatorKey = GlobalKey<NavigatorState>());

  Future<void> pumpApp(WidgetTester tester) => tester.pumpWidget(
    ShadApp(
      navigatorKey: navigatorKey,
      home: const Scaffold(body: Text('Skin view')),
    ),
  );

  testWidgets('names the skin and shot and warns it becomes public', (
    tester,
  ) async {
    await pumpApp(tester);
    final result = ShotPublicationPrompter(navigatorKey: navigatorKey)
        .prompt(_details);
    await tester.pumpAndSettle();

    expect(find.text('Publish shot?'), findsOneWidget);
    expect(find.textContaining('Streamline'), findsWidgets);
    expect(find.textContaining('DE1-123'), findsOneWidget);
    expect(find.textContaining('1700000000'), findsOneWidget);
    expect(find.textContaining('Anyone with the link'), findsOneWidget);
    await tester.tap(find.text('Publish'));
    await tester.pumpAndSettle();

    expect(await result, ShotPublicationChoice.publishOnce);
  });

  testWidgets('always allow explains future publication', (tester) async {
    await pumpApp(tester);
    final result = ShotPublicationPrompter(navigatorKey: navigatorKey)
        .prompt(_details);
    await tester.pumpAndSettle();

    expect(find.textContaining('future shots without asking'), findsOneWidget);
    await tester.tap(find.text('Always allow'));
    await tester.pumpAndSettle();

    expect(await result, ShotPublicationChoice.alwaysAllow);
  });

  testWidgets('hides always allow outside the embedded skin', (tester) async {
    await pumpApp(tester);
    final result = ShotPublicationPrompter(navigatorKey: navigatorKey).prompt(
      const ShotPublicationPromptDetails(
        skinLabel: 'Streamline',
        serial: 'DE1-123',
        shotId: '1700000000',
        offerAlwaysAllow: false,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Always allow'), findsNothing);
    await tester.tap(find.text('Deny'));
    await tester.pumpAndSettle();

    expect(await result, ShotPublicationChoice.deny);
  });

  testWidgets('a timeout closes the prompt with no decision', (tester) async {
    await pumpApp(tester);
    final result = ShotPublicationPrompter(
      navigatorKey: navigatorKey,
      timeout: const Duration(milliseconds: 20),
    ).prompt(_details);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pumpAndSettle();

    expect(await result, isNull);
    expect(find.text('Publish shot?'), findsNothing);
  });

  test('no navigator means confirmation is unavailable', () async {
    await expectLater(
      ShotPublicationPrompter(navigatorKey: GlobalKey<NavigatorState>())
          .prompt(_details),
      throwsA(isA<ShotPublicationUnavailableException>()),
    );
  });
}
