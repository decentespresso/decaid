import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/account/shot_publication_grants_section.dart';
import 'package:reaprime/src/services/account/shot_publication_grant_store.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../services/account/decent_proxy_service_test.dart'
    show FakeCredentialStore;

class _FailingCredentialStore extends FakeCredentialStore {
  String? failingWriteKey;
  int? remainingWriteFailures;

  @override
  Future<void> write({required String key, required String value}) async {
    if (key == failingWriteKey && (remainingWriteFailures ?? 0) > 0) {
      remainingWriteFailures = remainingWriteFailures! - 1;
      throw StateError('write failed');
    }
    await super.write(key: key, value: value);
  }
}

void main() {
  late ShotPublicationGrantStore store;
  late _FailingCredentialStore credentials;

  ShotPublicationGrantStore newStore() {
    credentials = _FailingCredentialStore();
    return store = ShotPublicationGrantStore(credentialStore: credentials);
  }

  Future<void> pump(WidgetTester tester) => tester.pumpWidget(
    ShadApp(
      home: Scaffold(
        body: ShotPublicationGrantsSection(
          store: store,
          currentAccountId: () async => 'acct-1',
        ),
      ),
    ),
  );

  testWidgets('says when no skin can publish without asking', (tester) async {
    newStore();
    await store.grant(
      skinKey: 'skin:other-account',
      skinLabel: 'Elsewhere',
      accountId: 'acct-2',
      installationId: 'install-other',
    );
    await pump(tester);
    await tester.pumpAndSettle();

    expect(find.text('Shot publishing'), findsOneWidget);
    expect(find.textContaining('No skin can publish'), findsOneWidget);
    expect(find.text('Elsewhere'), findsNothing);
  });

  testWidgets('shows revoke failure and retries it visibly', (tester) async {
    newStore();
    await store.grant(
      skinKey: 'skin:streamline',
      skinLabel: 'Streamline',
      accountId: 'acct-1',
      installationId: 'install-1',
    );
    await pump(tester);
    await tester.pumpAndSettle();

    credentials.failingWriteKey = ShotPublicationGrantStore.storageKey;
    credentials.remainingWriteFailures = 1;
    await tester.tap(find.text('Revoke'));
    await tester.pumpAndSettle();

    expect(find.text('Streamline'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.textContaining('may return after restart'), findsOneWidget);

    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Streamline'), findsNothing);
    expect(
      await ShotPublicationGrantStore(credentialStore: credentials)
          .list('acct-1'),
      isEmpty,
    );
  });

  testWidgets('lists and revokes grants for the linked account', (
    tester,
  ) async {
    newStore();
    await store.grant(
      skinKey: 'skin:streamline',
      skinLabel: 'Streamline',
      accountId: 'acct-1',
      installationId: 'install-1',
    );
    await pump(tester);
    await tester.pumpAndSettle();

    expect(find.text('Streamline'), findsOneWidget);
    await tester.tap(find.text('Revoke'));
    await tester.pumpAndSettle();

    expect(find.text('Streamline'), findsNothing);
    expect(await store.has('skin:streamline', 'install-1', 'acct-1'), isFalse);
  });
}
