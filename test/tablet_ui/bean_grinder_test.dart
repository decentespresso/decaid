import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/models/data/bean.dart';
import 'package:reaprime/src/models/data/grinder.dart';
import 'package:reaprime/src/models/data/workflow_context.dart';
import 'package:reaprime/src/services/database/database.dart' show AppDatabase;
import 'package:reaprime/src/services/storage/drift_bean_storage.dart';
import 'package:reaprime/src/services/storage/drift_grinder_storage.dart';
import 'package:reaprime/src/services/storage/drift_storage_service.dart';
import 'package:reaprime/src/tablet_ui/dial_theme.dart';
import 'package:reaprime/src/tablet_ui/panels/coffee_labels.dart';
import 'package:reaprime/src/tablet_ui/panels/recipes_panel.dart';

import '../helpers/coffee_storage.dart';
import '../helpers/dial_harness.dart';

final _niche = Grinder.create(
  model: 'Niche Zero',
  burrs: '63 mm conical',
  settingSmallStep: 0.25,
);
final _stepped = Grinder.create(
  model: 'Stepped',
  settingType: GrinderSettingType.preset,
  settingValues: const ['Fine', 'Medium', 'Coarse'],
);

DialHarness _dial() => DialHarness(
  beans: FakeBeanStorage()
    ..seed(testBean('onyx'), [
      testBatch('older', beanId: 'onyx', roastDate: DateTime(2026, 11, 1)),
      testBatch('fresh', beanId: 'onyx', roastDate: DateTime(2026, 12, 9)),
    ])
    ..seed(testBean('frozen', roaster: 'Sey', name: 'Kiambu'), [
      testBatch(
        'ice',
        beanId: 'frozen',
        roastDate: DateTime(2026, 6, 1),
        frozen: true,
      ),
    ])
    ..seed(testBean('bare', roaster: 'Local', name: 'House')),
  grinders: FakeGrinderStorage([_niche, _stepped]),
);

Future<void> _openRecipes(WidgetTester tester, DialHarness dial) async {
  await dial.pump(tester);
  await tapKey(tester, 'home-recipe');
}

Future<void> _pickCoffee(WidgetTester tester, String key) async {
  await tapKey(tester, 'recipes-coffee');
  await tester.ensureVisible(dialKey(key));
  await tapKey(tester, key);
}

void main() {
  group('Home', () {
    testWidgets('has no coffee line until a bean or grind is set', (
      tester,
    ) async {
      final dial = _dial();
      await dial.pump(tester);
      final height = tester.getSize(dialKey('home-recipe')).height;
      expect(dialKey('home-coffee'), findsNothing);

      for (final (context, line) in [
        (
          const WorkflowContext(
            coffeeRoaster: 'Onyx',
            coffeeName: 'Monarch',
            grinderSetting: '2.4',
          ),
          'Onyx Monarch · grind 2.4',
        ),
        (const WorkflowContext(coffeeName: 'Monarch'), 'Monarch'),
        (const WorkflowContext(grinderSetting: '2.4'), 'grind 2.4'),
      ]) {
        dial.workflow.updateWorkflow(context: context);
        await dial.settle(tester);
        final text = tester.widget<Text>(dialKey('home-coffee'));
        expect(text.data, line);
        expect(text.style!.fontSize, 15);
      }
      dial.workflow.updateWorkflow(
        context: const WorkflowContext(coffeeName: ' ', grinderSetting: ''),
      );
      await dial.settle(tester);
      expect(dialKey('home-coffee'), findsNothing);
      expect(tester.getSize(dialKey('home-recipe')).height, height);
    });
  });

  group('Recipes', () {
    testWidgets('five 60 dp rows fit without scrolling', (tester) async {
      final dial = _dial();
      await _openRecipes(tester, dial);
      expect(recipeRowHeight, 60);
      expect(
        find.ancestor(
          of: dialKey('recipes-dose-value'),
          matching: find.byType(Scrollable),
        ),
        findsNothing,
      );
      final tops = [
        for (final key in [
          'recipes-dose-plus',
          'recipes-yield-plus',
          'recipes-temp-plus',
          'recipes-coffee',
          'recipes-grind-plus',
        ])
          tester.getCenter(dialKey(key)).dy,
      ];
      for (var i = 1; i < tops.length; i++) {
        expect(tops[i] - tops[i - 1], closeTo(60, 1));
      }
      expect(tester.getRect(dialKey('recipes-apply')).bottom, lessThan(601));
      expect(dialText(tester, 'recipes-ratio'), '1 : 2.0');
      await tapKey(tester, 'recipes-yield-plus');
      await tapKey(tester, 'recipes-yield-plus');
      expect(dialText(tester, 'recipes-ratio'), '1 : 2.1');
    });

    testWidgets('a batch sets the coffee once the recipe is used', (
      tester,
    ) async {
      final dial = _dial();
      await _openRecipes(tester, dial);
      expect(dialText(tester, 'recipes-coffee-name'), 'None');
      await tapKey(tester, 'recipes-coffee');
      final batches = [
        for (final id in ['fresh', 'older', 'ice'])
          tester.getTopLeft(dialKey('coffee-batch-$id')).dy,
      ];
      expect(batches, [...batches]..sort());
      expect(find.text('12 days old'), findsOneWidget);
      await tapKey(tester, 'coffee-batch-fresh');
      expect(
        dialText(tester, 'recipes-coffee-name'),
        'Onyx Monarch, 12 days old',
      );
      expect(dial.current.context!.beanBatchId, isNull);

      await tapKey(tester, 'recipes-apply');
      final context = dial.current.context!;
      expect(context.beanBatchId, 'fresh');
      expect(context.coffeeName, 'Monarch');
      expect(context.coffeeRoaster, 'Onyx');
      expect(dialText(tester, 'home-coffee'), 'Onyx Monarch');
      await tapKey(tester, 'home-recipe');
      expect(
        dialText(tester, 'recipes-coffee-name'),
        'Onyx Monarch, 12 days old',
      );
    });

    testWidgets('a frozen batch never shows an age', (tester) async {
      final dial = _dial();
      await _openRecipes(tester, dial);
      await _pickCoffee(tester, 'coffee-batch-ice');
      expect(dialText(tester, 'recipes-coffee-name'), 'Sey Kiambu, frozen');
      expect(find.textContaining('days old'), findsNothing);
    });

    testWidgets('a bean without a batch drops the old batch', (tester) async {
      final dial = _dial();
      dial.workflow.updateWorkflow(
        context: const WorkflowContext(
          beanBatchId: 'fresh',
          coffeeName: 'Monarch',
          coffeeRoaster: 'Onyx',
        ),
      );
      await _openRecipes(tester, dial);
      await tapKey(tester, 'recipes-coffee');
      await tester.scrollUntilVisible(
        dialKey('coffee-bean-bare'),
        120,
        scrollable: find.descendant(
          of: dialKey('coffee-list'),
          matching: find.byType(Scrollable),
        ),
      );
      await tapKey(tester, 'coffee-bean-bare');
      await tapKey(tester, 'recipes-apply');
      expect(dial.current.context!.beanBatchId, isNull);
      expect(dial.current.context!.coffeeName, 'House');
      expect(dial.current.context!.coffeeRoaster, 'Local');
    });

    testWidgets('None clears the coffee and the grinder', (tester) async {
      final dial = _dial();
      final before = WorkflowContext(
        targetDoseWeight: 18.2,
        targetYield: 40,
        beanBatchId: 'fresh',
        coffeeName: 'Monarch',
        coffeeRoaster: 'Onyx',
        grinderId: _niche.id,
        grinderModel: _niche.model,
        grinderBurrs: _niche.burrs,
        grinderSetting: '2.5',
        baristaName: 'Sam',
      );
      dial.workflow.updateWorkflow(context: before);
      await _openRecipes(tester, dial);
      expect(dialText(tester, 'recipes-grinder-name'), 'Niche Zero');
      await _pickCoffee(tester, 'coffee-none');
      await tapKey(tester, 'recipes-grinder');
      await tapKey(tester, 'grinder-none');
      await tapKey(tester, 'recipes-apply');
      expect(dial.current.context, before.clearBeanBatch().clearGrinder());
    });

    testWidgets('grind steps follow the chosen grinder', (tester) async {
      final dial = _dial();
      dial.workflow.updateWorkflow(
        context: const WorkflowContext(grinderSetting: '2.5'),
      );
      await _openRecipes(tester, dial);
      await tapKey(tester, 'recipes-grinder');
      await tapKey(tester, 'grinder-${_niche.id}');
      await tapKey(tester, 'recipes-grind-plus');
      expect(dialText(tester, 'recipes-grind-value'), '2.75');

      await tapKey(tester, 'recipes-grinder');
      await tapKey(tester, 'grinder-${_stepped.id}');
      await tapKey(tester, 'recipes-grind-plus');
      await tapKey(tester, 'recipes-grind-plus');
      expect(dialText(tester, 'recipes-grind-value'), 'Medium');
      await tapKey(tester, 'recipes-apply');
      expect(dial.current.context!.grinderId, _stepped.id);
      expect(dial.current.context!.grinderModel, 'Stepped');
      expect(dial.current.context!.grinderSetting, 'Medium');
    });

    testWidgets('Cancel leaves the coffee and grind alone', (tester) async {
      final dial = _dial();
      await _openRecipes(tester, dial);
      final before = dial.current.context;
      await _pickCoffee(tester, 'coffee-batch-fresh');
      await tapKey(tester, 'recipes-grind-plus');
      await tester.tap(find.text('Cancel'));
      await dial.settle(tester);
      expect(dial.current.context, before);
    });

    testWidgets('works without bean or grinder storage', (tester) async {
      final dial = DialHarness();
      await _openRecipes(tester, dial);
      expect(dialKey('recipes-grinder'), findsNothing);
      await tester.tap(dialKey('recipes-coffee'), warnIfMissed: false);
      await dial.settle(tester);
      expect(dialKey('coffee-picker'), findsNothing);
      await tapKey(tester, 'recipes-grind-plus');
      await tapKey(tester, 'recipes-apply');
      expect(dial.current.context!.grinderSetting, '0.1');
    });

    testWidgets('a weighed dose survives choosing coffee and grind', (
      tester,
    ) async {
      final dial = _dial();
      await dial.pump(tester, connectScale: true);
      dial.scale.emitWeight(18.7);
      await dial.settle(tester);
      await tapKey(tester, 'home-scale-weight');
      await tapKey(tester, 'dose-use');
      await tapKey(tester, 'home-recipe');
      expect(dialText(tester, 'recipes-dose-value'), '18.7 g');
      await _pickCoffee(tester, 'coffee-batch-fresh');
      await tapKey(tester, 'recipes-apply');
      expect(dial.current.context!.targetDoseWeight, 18.7);
      expect(dial.current.context!.beanBatchId, 'fresh');

      dial.scale.emitWeight(17.9);
      await dial.settle(tester);
      await tapKey(tester, 'home-scale-weight');
      await tapKey(tester, 'dose-use');
      expect(dial.current.context!.targetDoseWeight, 17.9);
      expect(dial.current.context!.beanBatchId, 'fresh');
      await tester.pump(const Duration(seconds: 5));
    });
  });

  group('Quick add', () {
    Future<void> open(WidgetTester tester, DialHarness dial) async {
      await _openRecipes(tester, dial);
      await tapKey(tester, 'recipes-coffee');
      await tapKey(tester, 'coffee-quick-add');
    }

    Future<void> fill(WidgetTester tester) async {
      await tester.enterText(dialKey('quick-add-roaster'), ' Prodigal ');
      await tester.enterText(dialKey('quick-add-name'), 'Milk Blend');
      await tester.pump();
    }

    testWidgets('creates a bean and a batch, and selects them', (tester) async {
      final dial = _dial();
      await open(tester, dial);
      await tester.tap(dialKey('quick-add-save'), warnIfMissed: false);
      expect(dial.beans!.beans, hasLength(3));
      await fill(tester);
      await tapKey(tester, 'quick-add-roast-minus');
      expect(dialText(tester, 'quick-add-roast-age'), 'roasted today');
      await tapKey(tester, 'quick-add-roast-minus');
      await tapKey(tester, 'quick-add-roast-minus');
      expect(dialText(tester, 'quick-add-roast-value'), 'Dec 19');
      await tapKey(tester, 'quick-add-save');

      final bean = dial.beans!.beans.last;
      final batch = dial.beans!.batches.last;
      expect((bean.roaster, bean.name), ('Prodigal', 'Milk Blend'));
      expect(batch.beanId, bean.id);
      expect(batch.roastDate, DateTime(2026, 12, 19));
      expect(
        dialText(tester, 'recipes-coffee-name'),
        'Prodigal Milk Blend, 2 days old',
      );
      await tapKey(tester, 'recipes-apply');
      expect(dial.current.context!.beanBatchId, batch.id);
    });

    testWidgets('the roast date is optional and can be cleared', (
      tester,
    ) async {
      final dial = _dial();
      await open(tester, dial);
      await fill(tester);
      await tapKey(tester, 'quick-add-roast-plus');
      await tapKey(tester, 'quick-add-roast-clear');
      await tapKey(tester, 'quick-add-save');
      expect(dial.beans!.batches.last.roastDate, isNull);
      expect(dialText(tester, 'recipes-coffee-name'), 'Prodigal Milk Blend');
    });

    testWidgets('a failed save leaves nothing behind and can be retried', (
      tester,
    ) async {
      final dial = _dial();
      await open(tester, dial);
      await fill(tester);
      dial.beans!.failBatches = true;
      await tapKey(tester, 'quick-add-save');
      expect(dialText(tester, 'quick-add-status'), 'Not saved. Try again.');
      expect(dial.beans!.beans, hasLength(3));
      dial.beans!.failBatches = false;
      await tapKey(tester, 'quick-add-save');
      expect(dial.beans!.beans, hasLength(4));
    });
  });

  test('batch and grinder survive a stored shot in SQLite', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final beans = DriftBeanStorageService(database);
    final grinders = DriftGrinderStorageService(database);
    final storage = DriftStorageService(database);
    final bean = testBean('bean');
    await beans.insertBean(bean);
    await beans.insertBatch(
      testBatch('batch', beanId: 'bean', roastDate: DateTime(2026, 12, 9)),
    );
    await grinders.insertGrinder(_niche);
    final batch = (await beans.getAllBatches()).single;
    expect(roastAge(batch.roastDate, DateTime(2026, 12, 21)), '12 days old');

    final dial = DialHarness();
    dial.workflow.updateWorkflow(
      context: WorkflowContext(
        beanBatchId: batch.id,
        coffeeName: bean.name,
        coffeeRoaster: bean.roaster,
        grinderId: _niche.id,
        grinderModel: _niche.model,
        grinderSetting: '2.5',
      ),
    );
    await PersistenceController(
      storageService: storage,
      grinderStorageService: grinders,
    ).persistShot(dial.shot('shot'));
    final stored = (await storage.getShotsPaginated(beanBatchId: 'batch'))
        .single;
    expect(stored.workflow.context!.grinderId, _niche.id);
    expect(stored.workflow.context!.grinderSetting, '2.5');
    expect(stored.workflow.context!.grinderBurrs, _niche.burrs);
  });

  test('roast age counts calendar days', () {
    final now = DateTime(2026, 12, 21, 0, 5);
    expect(roastAge(null, now), isNull);
    expect(roastAge(DateTime(2026, 12, 22), now), isNull);
    expect(roastAge(DateTime(2026, 12, 21), now), 'roasted today');
    expect(roastAge(DateTime(2026, 12, 20, 23, 59), now), '1 day old');
    expect(roastAge(DateTime.utc(2026, 12, 9), now), '12 days old');
    expect(roastAge(DateTime(2026, 3, 1), now), '295 days old');
  });

  for (final (style, text) in [
    ('multi-word', 'The Extraordinarily Long Seasonal Coffee ' * 3),
    ('unbroken', 'Unbroken${'X' * 112}'),
  ]) {
    testWidgets('$style text fits every coffee screen', (tester) async {
      final beans = FakeBeanStorage()
        ..seed(testBean('long', roaster: text, name: text), [
          testBatch('long', beanId: 'long', roastDate: DateTime(2026, 12, 1)),
        ]);
      final grinder = Grinder.create(model: text, burrs: text);
      final dial = DialHarness(
        groupHeadController: false,
        beans: beans,
        grinders: FakeGrinderStorage([grinder]),
      );
      dial.workflow.updateWorkflow(
        profile: dial.current.profile.copyWith(title: text),
        context: WorkflowContext(
          beanBatchId: 'long',
          coffeeName: text,
          coffeeRoaster: text,
          grinderId: grinder.id,
          grinderModel: text,
          grinderSetting: text,
        ),
      );
      await dial.pump(tester, connectScale: true);
      void check(String screen) {
        expect(tester.takeException(), isNull, reason: screen);
        expect(find.byType(BackdropFilter), findsNothing, reason: screen);
        expectTouchTargets(tester, screen);
      }

      for (final finish in DialFinish.values) {
        await dial.settings.setDialThemeFinish(finish.wireName);
        await dial.settle(tester);
        expect(dialKey('home-coffee'), findsOneWidget);
        check('${finish.label} home');
        await tapKey(tester, 'home-recipe');
        check('${finish.label} recipes');
        await tapKey(tester, 'recipes-coffee');
        check('${finish.label} coffee');
        await tapKey(tester, 'coffee-quick-add');
        await tester.enterText(dialKey('quick-add-roaster'), text);
        await tester.enterText(dialKey('quick-add-name'), text);
        await tapKey(tester, 'quick-add-roast-minus');
        check('${finish.label} quick add');
        await tapKey(tester, 'picker-back');
        await tapKey(tester, 'picker-back');
        await tapKey(tester, 'recipes-grinder');
        check('${finish.label} grinder');
        await tapKey(tester, 'dial-panel-back');
        expect(dialKey('recipes-coffee'), findsOneWidget);
        await tapKey(tester, 'dial-panel-back');
      }
    });
  }

  test('a batch created without a date sorts by when it was added', () {
    final dated = testBatch(
      'dated',
      beanId: 'b',
      roastDate: DateTime(2026, 10, 1),
    );
    final undated = testBatch('undated', beanId: 'b');
    expect(newestFirst(<BeanBatch>[dated, undated]).first.id, 'undated');
  });
}
