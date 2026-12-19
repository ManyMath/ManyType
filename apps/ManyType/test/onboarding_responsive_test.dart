@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:anytype/anytype.dart';
import 'package:manyui/manyui.dart';

import 'package:manytype/src/onboarding/onboarding_page.dart';
import 'package:manytype/src/state/accounts_providers.dart';
import 'package:manytype/src/theme.dart';

void main() {
  late Directory tempBase;

  setUp(() async {
    tempBase = await Directory.systemTemp.createTemp(
      'manytype_onboarding_test',
    );
    AccountRegistry.testBaseDirOverride = tempBase.path;
    CliConfig.testConfigDirOverride = tempBase.path;
  });

  tearDown(() async {
    AccountRegistry.testBaseDirOverride = null;
    CliConfig.testConfigDirOverride = null;
    await tempBase.delete(recursive: true);
  });

  testWidgets('welcome flow offers the demo without a note under it', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 568));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          accountsProvider.overrideWith(
            (ref) async => const <AccountSummary>[],
          ),
        ],
        child: MWidgetsApp(
          theme: manyTypeLightTheme(),
          home: const OnboardingPage(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('Explore demo workspace'), findsOneWidget);
    // The button says what it does; a note under it only repeated it.
    expect(find.textContaining('fresh local account'), findsNothing);
    expect(find.textContaining('shared recovery phrase'), findsNothing);
    expect(find.bySemanticsLabel('Use dark theme'), findsOneWidget);
    // The theme button sits beside the name, not on a row of its own.
    final title = tester.getCenter(find.text('ManyType'));
    final toggle = tester.getCenter(find.byType(ThemeToggleButton));
    expect((title.dy - toggle.dy).abs(), lessThan(4));
    expect(tester.takeException(), isNull);
  });

  testWidgets('account picker names the account each Use button opens', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          accountsProvider.overrideWith(
            (ref) async => <AccountSummary>[
              AccountSummary(
                id: 'work-id',
                displayName: 'Work',
                createdAt: DateTime.utc(2026, 7, 11),
              ),
              AccountSummary(
                id: 'personal-id',
                displayName: 'Personal',
                createdAt: DateTime.utc(2026, 7, 12),
              ),
            ],
          ),
        ],
        child: MWidgetsApp(
          theme: manyTypeLightTheme(),
          home: const OnboardingPage(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.bySemanticsLabel('Use Work'), findsOneWidget);
    expect(find.bySemanticsLabel('Use Personal'), findsOneWidget);
  });
  testWidgets('importing a phrase already on this device changes nothing', (
    tester,
  ) async {
    final calls = <String>[];
    await tester.binding.setSurfaceSize(const Size(800, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          accountsProvider.overrideWith(
            (ref) async => <AccountSummary>[
              AccountSummary(
                id: 'work-id',
                displayName: 'Work',
                createdAt: DateTime.utc(2026, 7, 11),
              ),
            ],
          ),
          accountsControllerProvider.overrideWith(
            (ref) => _KnownAccountController(ref, calls),
          ),
        ],
        child: MWidgetsApp(
          theme: manyTypeLightTheme(),
          home: const OnboardingPage(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    await tester.tap(find.text('Import phrase'));
    await tester.pump();
    await tester.enterText(
      find.bySemanticsLabel('Recovery phrase').last,
      'legal winner thank year wave sausage worth useful legal winner '
      'thank yellow',
    );
    await tester.tap(find.text('Import account'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();

    // Only the call that leaves an existing account alone was made.
    expect(calls, <String>['createAndSelectIfNew']);
    expect(
      find.text(
        'This account is already on this device. Go back and '
        'choose it.',
      ),
      findsOneWidget,
    );
  });
}

/// Treats every phrase as one already on this device.
class _KnownAccountController extends AccountsController {
  _KnownAccountController(super.ref, this.calls);

  final List<String> calls;

  @override
  Future<AccountProfile> createAndSelect({
    required String mnemonic,
    required String displayName,
  }) async {
    calls.add('createAndSelect');
    throw StateError('would replace the existing account');
  }

  @override
  Future<AccountProfile?> createAndSelectIfNew({
    required String mnemonic,
    required String displayName,
    Set<String> excludedAccountIds = const <String>{},
    bool pendingStarterTemplate = false,
  }) async {
    calls.add('createAndSelectIfNew');
    return null;
  }
}
