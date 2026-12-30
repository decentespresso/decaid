import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reaprime/src/feedback_feature/translation_report_dialog.dart';
import 'package:reaprime/src/feedback_feature/translation_report_overlay.dart';
import 'package:reaprime/src/localization/app_localizations.dart';
import 'package:reaprime/src/localization/translation_catalog.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart';
import 'package:reaprime/src/services/feedback_service.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

class _Account extends Fake implements DecentAccountService {
  _Account(this.status);

  final DecentAccountStatus status;

  @override
  Future<DecentAccountStatus> verifyStoredCredentialsStatus() async => status;

  @override
  Future<bool> hasLinkedAccount() async => false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TranslationCatalog', () {
    test('finds plain, filled-in and plural texts in every locale', () async {
      for (final locale in AppLocalizations.supportedLocales) {
        final l10n = lookupAppLocalizations(locale);
        final catalog = await TranslationCatalog.load(
          rootBundle,
          l10n.localeName,
        );
        expect(catalog.find(l10n.activeSkin)!.keys, contains('activeSkin'));
        expect(catalog.find(l10n.activeSkin)!.english, 'Active Skin');
        final filledIn = catalog.find(l10n.noMappingFor('Bean "A"'))!;
        expect(filledIn.keys, contains('noMappingFor'));
        expect(filledIn.current, isNot(contains('Bean "A"')));
        expect(TranslationCatalog.placeholders(filledIn.current), ['{device}']);
        for (final count in [1, 3]) {
          expect(
            catalog.find(l10n.shotsProcessed(count))!.keys,
            contains('shotsProcessed'),
          );
        }
      }
    });

    test('lists every key that shares a text and prefers literal matches', () {
      final catalog = TranslationCatalog(
        {'a': 'Remove', 'b': 'Delete', 'c': 'Hello {name}', 'd': '{x}: {y}'},
        {'a': '删除', 'b': '删除', 'c': '{name} 您好', 'd': '{x}: {y}'},
      );
      expect(catalog.find('删除')!.keys, ['a', 'b']);
      expect(catalog.find('删除')!.english, 'Remove / Delete');
      expect(catalog.find('x: 您好')!.keys, isNot(contains('d')));
      expect(catalog.find('12: 34'), isNull);
      expect(catalog.find('unknown'), isNull);
    });
  });

  group('overlay', () {
    final picked = <String>[];
    var pressed = 0;

    Widget app({bool enabled = true, Widget? body}) => MaterialApp(
      builder: (context, child) => TranslationReportOverlay(
        enabled: enabled,
        onTextPicked: (text) async {
          picked.add(text);
          return text != 'user@example.com';
        },
        child: child!,
      ),
      home: Scaffold(
        body: Center(
          child:
              body ??
              Column(
                children: [
                  const SizedBox(height: 100),
                  TextButton(
                    onPressed: () => pressed++,
                    child: const Text('Wrong text'),
                  ),
                  const TextButton(onPressed: null, child: Text('Disabled')),
                  const AbsorbPointer(child: Text('Absorbed')),
                  const Icon(Icons.close),
                  const TextField(),
                  const Text('user@example.com'),
                ],
              ),
        ),
      ),
    );

    setUp(() {
      picked.clear();
      pressed = 0;
    });

    testWidgets('is absent when disabled', (tester) async {
      await tester.pumpWidget(app(enabled: false));
      expect(find.byIcon(Icons.flag_outlined), findsNothing);
      await tester.tap(find.text('Wrong text'));
      expect(pressed, 1);
    });

    testWidgets('picks a text without pressing the control', (tester) async {
      await tester.pumpWidget(app());
      for (final text in ['Wrong text', 'Disabled', 'Absorbed']) {
        await tester.tap(find.byIcon(Icons.flag_outlined));
        await tester.pump();
        await tester.tapAt(tester.getCenter(find.text(text)));
        await tester.pump();
      }
      expect(picked, ['Wrong text', 'Disabled', 'Absorbed']);
      expect(pressed, 0);
    });

    testWidgets('explains a miss on icons and typed input, then lets go', (
      tester,
    ) async {
      await tester.pumpWidget(app());
      await tester.enterText(find.byType(TextField), 'private words');
      for (final target in [
        find.byIcon(Icons.close),
        find.byType(EditableText),
      ]) {
        await tester.tap(find.byIcon(Icons.flag_outlined));
        await tester.pump();
        await tester.tapAt(tester.getCenter(target));
        await tester.pump();
        expect(find.textContaining("can't be reported"), findsOneWidget);
      }
      expect(picked, isEmpty);
      await tester.tap(find.text('Wrong text'));
      expect(pressed, 1);
      await tester.tap(find.text('Close'));
      await tester.pump();
      expect(find.textContaining("can't be reported"), findsNothing);
    });

    testWidgets('explains a text that cannot be reported', (tester) async {
      await tester.pumpWidget(app());
      await tester.tap(find.byIcon(Icons.flag_outlined));
      await tester.pump();
      await tester.tapAt(tester.getCenter(find.text('user@example.com')));
      await tester.pump();
      expect(find.textContaining("can't be reported"), findsOneWidget);
    });

    testWidgets('picking can be cancelled', (tester) async {
      await tester.pumpWidget(app());
      await tester.tap(find.byIcon(Icons.flag_outlined));
      await tester.pump();
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      await tester.tap(find.text('Wrong text'));
      expect(pressed, 1);
      expect(picked, isEmpty);
    });

    testWidgets('does not pick text on a covered page', (tester) async {
      await tester.pumpWidget(app());
      final position = tester.getCenter(find.text('Wrong text'));
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .push(MaterialPageRoute<void>(builder: (_) => const Scaffold()));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.flag_outlined));
      await tester.pump();
      await tester.tapAt(position);
      expect(picked, isEmpty);
    });

    testWidgets('the button can be dragged out of the way', (tester) async {
      await tester.pumpWidget(app());
      final button = find.byIcon(Icons.flag_outlined);
      final before = tester.getCenter(button);
      await tester.drag(button, const Offset(-200, 300));
      await tester.pump();
      expect((tester.getCenter(button) - before).dx, lessThan(-150));
      await tester.drag(button, const Offset(-5000, 5000));
      await tester.pump();
      expect(tester.getRect(button).left, greaterThanOrEqualTo(0));
      expect(tester.getRect(button).bottom, lessThanOrEqualTo(600));
    });
  });

  group('dialog', () {
    late List<http.Request> requests;

    Future<void> open(
      WidgetTester tester, {
      DecentAccountStatus status = DecentAccountStatus.authenticated,
      required TranslationEntry entry,
    }) async {
      requests = [];
      final service = FeedbackService(
        githubToken: 'token',
        currentSerialNumbers: () => const [],
        accountService: _Account(status),
        httpClient: MockClient((request) async {
          requests.add(request);
          return http.Response(
            jsonEncode({
              'number': 7,
              'html_url': 'https://github.com/decentespresso/decaid/issues/7',
            }),
            201,
          );
        }),
      );
      await tester.pumpWidget(
        ShadApp(
          home: Scaffold(
            body: TranslationReportDialog(
              localeName: 'zh',
              entry: entry,
              service: service,
              allowed: ValueNotifier(true),
            ),
          ),
        ),
      );
    }

    const entry = TranslationEntry(
      keys: ['noMappingFor'],
      english: 'No mapping for {name}',
      current: '{name} 没有对应的页面',
    );

    testWidgets('sends key, source and suggestion without the shown value', (
      tester,
    ) async {
      await open(tester, entry: entry);
      await tester.enterText(find.byType(EditableText), '找不到 {name} 的页面');
      await tester.tap(find.text('Submit'));
      await tester.pumpAndSettle();
      expect(find.text('Feedback submitted!'), findsOneWidget);
      final issue = jsonDecode(requests.single.body) as Map<String, dynamic>;
      expect(issue['title'], '[Translation] zh: No mapping for {name}');
      expect(issue['labels'], ['user-feedback', 'translation']);
      final body = issue['body'] as String;
      expect(body, contains('- Key: noMappingFor'));
      expect(body, contains('- Current: {name} 没有对应的页面'));
      expect(body, contains('- Suggested: 找不到 {name} 的页面'));
      expect(body, isNot(contains('Rancilio')));
      expect(body, isNot(contains('System Info')));
    });

    testWidgets('rejects an unchanged text or a lost placeholder', (
      tester,
    ) async {
      await open(tester, entry: entry);
      await tester.tap(find.text('Submit'));
      await tester.pumpAndSettle();
      expect(find.textContaining('differs from the current'), findsOneWidget);
      await tester.enterText(find.byType(EditableText), '找不到页面');
      await tester.tap(find.text('Submit'));
      await tester.pumpAndSettle();
      expect(find.text('Keep these parts unchanged: {name}'), findsNWidgets(2));
      expect(requests, isEmpty);
    });

    testWidgets('keeps the suggestion when the user is not logged in', (
      tester,
    ) async {
      await open(
        tester,
        status: DecentAccountStatus.unauthenticated,
        entry: entry,
      );
      await tester.enterText(find.byType(EditableText), '{name} 更好');
      await tester.tap(find.text('Submit'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('must be logged in to your Decent account to'),
        findsOneWidget,
      );
      expect(find.text('{name} 更好'), findsOneWidget);
      expect(requests, isEmpty);
    });
  });
}
