import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/account/shot_publication_grants_section.dart';
import 'package:reaprime/src/services/account/shot_publication_grant_store.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../services/account/decent_proxy_service_test.dart'
    show FakeCredentialStore;

void main() {
  late ShotPublicationGrantStore store;

  ShotPublicationGrantStore newStore() =>
      store = ShotPublicationGrantStore(credentialStore: FakeCredentialStore());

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
    );
    await pump(tester);
    await tester.pumpAndSettle();

    expect(find.text('Shot publishing'), findsOneWidget);
    expect(find.textContaining('No skin can publish'), findsOneWidget);
    expect(find.text('Elsewhere'), findsNothing);
  });

  testWidgets('lists and revokes grants for the linked account', (
    tester,
  ) async {
    newStore();
    await store.grant(
      skinKey: 'skin:streamline',
      skinLabel: 'Streamline',
      accountId: 'acct-1',
    );
    await pump(tester);
    await tester.pumpAndSettle();

    expect(find.text('Streamline'), findsOneWidget);
    await tester.tap(find.text('Revoke'));
    await tester.pumpAndSettle();

    expect(find.text('Streamline'), findsNothing);
    expect(await store.has('skin:streamline', 'acct-1'), isFalse);
  });
}
