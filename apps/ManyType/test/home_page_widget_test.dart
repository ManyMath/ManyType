@TestOn('vm')
library;

// Widget-level coverage for HomePage: pumps the real widget tree (session,
// providers, MWidgetsApp) against the real local store, using
// sessionTestDbOverrideProvider to swap in a synchronous in-memory database
// (ManytypeDatabase.forTesting + openDatabaseForTesting, the same seam
// manytype_cli's own package tests use) instead of the real per-account
// on-disk file. That real file is opened via
// NativeDatabase.createInBackground, a background isolate whose SendPort
// replies never arrive inside testWidgets() in this environment.
//
// The tests share one read-only account/database fixture.
// AccountRegistry's native lifecycle serializer retains the Future from the
// zone that opened it; rebuilding the fixture in each testWidgets zone makes
// the next zone wait on its predecessor indefinitely on this Flutter runner.
// Pre-warming once in setUpAll avoids that cross-zone handoff. The tests do not
// mutate persisted account or object data, each testWidgets call still creates
// a fresh widget tree, and tearDownAll explicitly closes the shared session.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/rendering.dart' show SemanticsNode;
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:anytype/anytype.dart';
import 'package:anytype/testing.dart' show openDatabaseForTesting;
import 'package:manyui/manyui.dart';

import 'package:manytype/src/branding.dart';
import 'package:manytype/src/home/account_page.dart';
import 'package:manytype/src/home/home_page.dart';
import 'package:manytype/src/state/accounts_providers.dart';
import 'package:manytype/src/state/guest_demo.dart';
import 'package:manytype/src/state/objects_providers.dart';
import 'package:manytype/src/state/session_provider.dart';
import 'package:manytype/src/state/sync_controller.dart';
import 'package:manytype/src/theme.dart';

const _testMnemonic =
    'legal winner thank year wave sausage worth useful legal winner thank '
    'yellow';

void main() {
  late Directory tempBase;
  late ProviderContainer container;
  late ManytypeSession session;
  late String spaceId;

  setUpAll(() async {
    tempBase = await Directory.systemTemp.createTemp(
      'manytype_home_widget_test',
    );
    AccountRegistry.testBaseDirOverride = tempBase.path;
    CliConfig.testConfigDirOverride = tempBase.path;
    container = ProviderContainer(
      overrides: [
        // Render the supported-sync UI independently of the test host.
        nativeSyncSupportedProvider.overrideWithValue(true),
        sessionTestDbOverrideProvider.overrideWithValue(
          ManytypeDatabase.forTesting(await openDatabaseForTesting()),
        ),
      ],
    );
    await container
        .read(accountsControllerProvider)
        .createAndSelect(mnemonic: _testMnemonic, displayName: 'Guest');
    await container.read(currentAccountProvider.future);
    // Pre-warm the providers once outside the testWidgets zones. Riverpod
    // caches the resolved futures for each fresh widget tree in this suite.
    session = (await container.read(sessionProvider.future))!;
    spaceId = session.identity.spaceId;
    await container.read(objectsProvider(spaceId).future);
    await container.read(serverPrincipalProvider.future);
  });

  tearDownAll(() async {
    container.dispose();
    await session.close();
    AccountRegistry.testBaseDirOverride = null;
    CliConfig.testConfigDirOverride = null;
    await tempBase.delete(recursive: true);
  });

  testWidgets('renders the empty state for a freshly created account', (
    tester,
  ) async {
    // HomePage's list + create card + search field is taller than the
    // default 800x600 test surface, which silently puts lower content
    // off-screen for tester.tap() hit-testing (see ROADMAP.md's Fleet-wide
    // gotcha) -- kept here even though this test doesn't tap anything yet,
    // so it stays correct if interaction coverage is added later.
    await tester.binding.setSurfaceSize(const Size(800, 2000));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MWidgetsApp(theme: MThemeData.light(), home: const HomePage()),
      ),
    );
    // Not pumpAndSettle(): would hang on MProgress.indeterminate()'s
    // repeating AnimationController if the providers above weren't already
    // pre-warmed. A couple of plain pumps is enough now that they are.
    await tester.pump();
    await tester.pump();

    expect(find.text('No pages yet'), findsOneWidget);
    expect(find.text('Create a page to start writing.'), findsNothing);
    // An unconfigured sync is the default state, so it gets no header badge.
    expect(find.text('Sync: configure'), findsNothing);
    expect(find.bySemanticsLabel('Configure sync'), findsOneWidget);

    final accountControl = find.byWidgetPredicate(
      (widget) =>
          widget is MIconButton &&
          widget.label == 'Open account settings for Guest',
    );
    expect(accountControl, findsOneWidget);
    expect(
      tester.widget<MIconButton>(accountControl).icon,
      same(MIconData.users),
    );
    expect(
      find.bySemanticsLabel('Open account settings for Guest'),
      findsOneWidget,
    );

    await tester.tap(accountControl);
    await tester.pump();
    expect(find.text('Recovery phrase'), findsWidgets);
    final editName = find.byWidgetPredicate(
      (widget) => widget is MIconButton && widget.label == 'Edit Display name',
    );
    expect(editName, findsOneWidget);
    expect(tester.widget<MIconButton>(editName).onPressed, isNotNull);
    expect(find.textContaining('public identity from an older'), findsNothing);

    expect(find.bySemanticsLabel('View recovery phrase'), findsOneWidget);
    expect(find.text(_testMnemonic), findsNothing);
    await tester.tap(find.bySemanticsLabel('View recovery phrase'));
    await tester.pump();
    expect(find.text(_testMnemonic), findsOneWidget);
    expect(find.text('Copy phrase'), findsOneWidget);
  });

  testWidgets('relation rows name their value format, not their key', (
    tester,
  ) async {
    final relations = ProviderContainer(
      parent: container,
      overrides: <Override>[
        librarySectionProvider.overrideWith((ref) => LibrarySection.relations),
        objectsProvider.overrideWith(
          (ref, spaceId) async => <ObjectMeta>[
            ObjectMeta(
              id: 'relation-1',
              name: 'Due date',
              types: const <String>['ot-relation'],
              details: const <String, String>{
                'uniqueKey': 'due-date',
                'relationFormat': '4',
              },
            ),
          ],
        ),
      ],
    );
    addTearDown(relations.dispose);
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: relations,
        child: MWidgetsApp(theme: MThemeData.light(), home: const HomePage()),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('Due date'), findsOneWidget);
    expect(find.text('Date'), findsOneWidget);
    expect(find.text('due-date'), findsNothing);
    // The sidebar's Sync row has no status line while sync is not set up:
    // that is the normal state, not one to flag.
    expect(find.bySemanticsLabel('Open sync settings'), findsOneWidget);
    expect(find.text('Not configured'), findsNothing);
  });

  testWidgets('compact workspace has no overflow at a phone viewport', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 568));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MWidgetsApp(theme: MThemeData.light(), home: const HomePage()),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('Pages'), findsWidgets);
    expect(find.text('No pages yet'), findsOneWidget);
    expect(
      find.bySemanticsLabel('Open account settings for Guest'),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel('Use dark theme'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the phone header keeps the name and its buttons on one row', (
    tester,
  ) async {
    // 390 is a common phone width; with sync, account and theme buttons.
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MWidgetsApp(theme: MThemeData.light(), home: const HomePage()),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.bySemanticsLabel('Configure sync'), findsOneWidget);
    final title = tester.getCenter(find.text('ManyType'));
    final toggle = tester.getCenter(
      find.byWidgetPredicate((widget) => widget is ThemeToggleButton),
    );
    expect((title.dy - toggle.dy).abs(), lessThan(4));
    expect(tester.takeException(), isNull);
  });

  // Widths in a real font: the test font draws every glyph a full em wide,
  // which makes the product name about three times as wide as on the web.
  // Roboto is what the web build draws the header in.
  Future<void> loadRoboto() async {
    final loader = FontLoader('Roboto')
      ..addFont(
        File('fonts/roboto/Roboto-Regular.ttf').readAsBytes().then(
          (bytes) => ByteData.sublistView(Uint8List.fromList(bytes)),
        ),
      );
    await loader.load();
  }

  // At 390 px a status badge still fits on the row; at 320 px the name and
  // buttons do, and a badge would move to a second line with the buttons.
  for (final (width, badge) in <(double, bool)>[(390, true), (320, false)]) {
    testWidgets('the ${width.toInt()} px header keeps one row'
        '${badge ? ' with a badge' : ''}', (tester) async {
      await tester.runAsync(loadRoboto);
      tester.view.physicalSize = Size(width, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final accountId = container.read(currentAccountProvider).value!.id;
      final sync = container.read(syncControllerProvider(accountId).notifier);
      // ignore: invalid_use_of_protected_member
      final before = sync.state;
      if (badge) {
        // ignore: invalid_use_of_protected_member
        sync.state = const SyncUiState(
          status: SyncUiStatus.localChangesPending,
        );
      }
      // ignore: invalid_use_of_protected_member
      addTearDown(() => sync.state = before);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MWidgetsApp(
            theme: MThemeData.light(),
            home: const DefaultTextStyle(
              style: TextStyle(fontFamily: 'Roboto'),
              child: HomePage(),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      final title = tester.getRect(find.text('ManyType'));
      expect(tester.getSize(find.byType(ManyTypeMark)), const Size(32, 32));
      final points = <Offset>[
        if (badge) tester.getCenter(find.text('Unsynced').hitTestable()),
      ];
      final toggle = tester.getCenter(find.byType(ThemeToggleButton));
      final account = tester.getCenter(
        find.byWidgetPredicate(
          (widget) =>
              widget is MIconButton &&
              widget.label == 'Open account settings for Guest',
        ),
      );
      // The name is whole and shares its row with the buttons.
      expect(
        tester.widget<Text>(find.text('ManyType')).overflow,
        isNot(TextOverflow.visible),
      );
      expect(title.width, greaterThan(60));
      for (final point in <Offset>[...points, account, toggle]) {
        expect((title.center.dy - point.dy).abs(), lessThan(4));
      }
      expect(toggle.dx, lessThan(account.dx));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'desktop navigation and browser collapse, and section selection reopens',
    (tester) async {
      // The header reads the window width from MediaQuery, which follows the
      // view size and not the test surface size.
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MWidgetsApp(theme: MThemeData.light(), home: const HomePage()),
        ),
      );
      await tester.pump();
      await tester.pump();

      final navigation = find.byKey(
        const ValueKey<String>('workspace-navigation'),
      );
      expect(tester.getSize(navigation).width, 232);
      // The workspace name is shown once, in the header.
      expect(find.text('Guest'), findsOneWidget);
      // The sidebar leads to Account and Sync, so the header does not.
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is MListTile &&
              widget.semanticLabel == 'Open sync settings',
        ),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel('Configure sync'), findsNothing);
      expect(
        find.bySemanticsLabel('Open account settings for Guest'),
        findsNothing,
      );
      expect(
        find.bySemanticsLabel('Collapse workspace navigation'),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel('Collapse Pages browser'), findsOneWidget);
      expect(find.byType(MResizable), findsOneWidget);

      await tester.tap(find.bySemanticsLabel('Collapse workspace navigation'));
      await tester.pump();
      expect(tester.getSize(navigation).width, 60);
      expect(
        find.bySemanticsLabel('Expand workspace navigation'),
        findsOneWidget,
      );

      await tester.tap(find.bySemanticsLabel('Collapse Pages browser'));
      await tester.pump();
      expect(find.byType(MResizable), findsNothing);
      expect(find.bySemanticsLabel('Expand Pages browser'), findsOneWidget);
      expect(find.bySemanticsLabel('Search pages'), findsNothing);

      final typesControl = find.byWidgetPredicate(
        (widget) => widget is MIconButton && widget.label.startsWith('Types,'),
      );
      await tester.tap(typesControl);
      await tester.pump();

      expect(container.read(librarySectionProvider), LibrarySection.types);
      expect(find.byType(MResizable), findsOneWidget);
      expect(find.bySemanticsLabel('Search types'), findsOneWidget);
      expect(find.bySemanticsLabel('Collapse Types browser'), findsOneWidget);
      expect(tester.getSize(navigation).width, 60);

      await tester.tap(find.bySemanticsLabel('Collapse Types browser'));
      await tester.pump();
      final relationsControl = find.byWidgetPredicate(
        (widget) =>
            widget is MIconButton && widget.label.startsWith('Relations,'),
      );
      await tester.tap(relationsControl);
      await tester.pump();
      expect(container.read(librarySectionProvider), LibrarySection.relations);
      expect(find.bySemanticsLabel('Search relations'), findsOneWidget);
      expect(
        find.bySemanticsLabel('Collapse Relations browser'),
        findsOneWidget,
      );

      await tester.tap(find.bySemanticsLabel('Collapse Relations browser'));
      await tester.pump();
      final pagesControl = find.byWidgetPredicate(
        (widget) => widget is MIconButton && widget.label.startsWith('Pages,'),
      );
      await tester.tap(pagesControl);
      await tester.pump();
      expect(container.read(librarySectionProvider), LibrarySection.pages);
      expect(find.bySemanticsLabel('Search pages'), findsOneWidget);
      expect(find.bySemanticsLabel('Collapse Pages browser'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('decorative icons stay out of the sidebar and button labels', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MWidgetsApp(theme: MThemeData.light(), home: const HomePage()),
      ),
    );
    await tester.pump();
    await tester.pump();

    for (final label in <String>['Pages, 0', 'Types, 0', 'Relations, 0']) {
      final row = find.byWidgetPredicate(
        (widget) => widget is MListTile && widget.semanticLabel == label,
      );
      expect(tester.getSemantics(row).label, label);
    }
    expect(find.bySemanticsLabel('Open sync settings'), findsOneWidget);
    expect(find.bySemanticsLabel('New page'), findsOneWidget);
    // Checked on the semantics tree itself: ManyUI rows keep the icon's
    // own Semantics widget but leave it out of what is announced.
    final labels = <String>[];
    void collect(SemanticsNode node) {
      labels.add(node.label);
      node.visitChildren((child) {
        collect(child);
        return true;
      });
    }

    collect(
      tester
          .binding
          .renderViews
          .first
          .owner!
          .semanticsOwner!
          .rootSemanticsNode!,
    );
    expect(labels, contains('Pages, 0'));
    expect(labels.where(RegExp('Document|Add').hasMatch), isEmpty);
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  testWidgets('demo preparation reports its current non-secret phase', (
    tester,
  ) async {
    container
        .read(guestDemoStateProvider.notifier)
        .state = const GuestDemoUiState(
      status: GuestDemoStatus.preparing,
      message: guestDemoSeedingTemplateMessage,
    );
    await tester.binding.setSurfaceSize(const Size(800, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MWidgetsApp(theme: MThemeData.light(), home: const HomePage()),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text(guestDemoSeedingTemplateMessage), findsOneWidget);
    expect(find.textContaining(_testMnemonic), findsNothing);
  });

  testWidgets('account page says once where sync cannot run', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    Future<void> pumpAccount({required bool syncSupported}) async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: ProviderScope(
            key: ValueKey<bool>(syncSupported),
            overrides: [
              nativeSyncSupportedProvider.overrideWithValue(syncSupported),
            ],
            child: MWidgetsApp(
              theme: MThemeData.light(),
              home: AccountView(spaceId: spaceId, onBack: () {}),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    await pumpAccount(syncSupported: true);
    expect(find.textContaining('Sync is not available'), findsNothing);

    await pumpAccount(syncSupported: false);
    expect(find.textContaining('Sync is not available'), findsOneWidget);
    expect(
      find.textContaining('use ManyType on macOS or Linux'),
      findsOneWidget,
    );
  });

  testWidgets('account page shows the server principal and no secrets', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MWidgetsApp(
          theme: MThemeData.light(),
          home: AccountView(spaceId: spaceId, onBack: () {}),
        ),
      ),
    );
    await tester.pump();

    String hex(List<int> bytes) =>
        bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final identity = session.identity;
    final accountIdentity = hex(identity.accountKeyPair.publicKey);
    final peerId = encodeLibp2pPeerId(identity.keyPair.publicKey);

    expect(accountIdentity, hasLength(64));
    expect(find.text(accountIdentity), findsOneWidget);
    expect(find.text(peerId), findsOneWidget);
    for (final label in <String>['Account identity', 'Device peer ID']) {
      expect(
        find.byWidgetPredicate(
          (widget) => widget is MIconButton && widget.label == 'Copy $label',
        ),
        findsOneWidget,
      );
    }
    for (final secret in <String>[
      hex(identity.accountSeed),
      hex(identity.seed),
    ]) {
      expect(find.textContaining(secret), findsNothing);
    }
    expect(find.textContaining(_testMnemonic), findsNothing);
  });

  testWidgets('retired shared demo identity remains visibly restricted', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MWidgetsApp(
          theme: MThemeData.light(),
          home: AccountView(
            spaceId: spaceId,
            isLegacySharedDemo: true,
            onBack: () {},
          ),
        ),
      ),
    );
    await tester.pump();

    expect(
      find.textContaining('public identity from an older'),
      findsOneWidget,
    );
    final editName = find.byWidgetPredicate(
      (widget) => widget is MIconButton && widget.label == 'Edit Display name',
    );
    expect(editName, findsOneWidget);
    expect(tester.widget<MIconButton>(editName).onPressed, isNull);
    final recoveryControl = find.byWidgetPredicate(
      (widget) =>
          widget is MButton && widget.semanticLabel == 'View recovery phrase',
    );
    expect(recoveryControl, findsOneWidget);
    expect(tester.widget<MButton>(recoveryControl).onPressed, isNull);
  });
}
