import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import 'package:manytype/src/app.dart';
import 'package:manytype/src/engine_failure.dart';
import 'package:manytype/src/theme.dart';
import 'package:manyui/manyui.dart';

void main() {
  testWidgets('a storage engine that fails shows one plain screen', (
    tester,
  ) async {
    var reloads = 0;
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          themeModeProvider.overrideWith((ref) => MThemeMode.light),
          storageEngineCheckedProvider.overrideWithValue(true),
          storageEngineProvider.overrideWith(
            (ref) => Future<void>.error(TimeoutException('no answer')),
          ),
          appReloaderProvider.overrideWithValue(() => reloads++),
        ],
        child: const ManyTypeApp(),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('ManyType could not start'), findsOneWidget);
    // It says what to do, not which part failed.
    expect(find.textContaining('engine'), findsNothing);
    expect(
      find.text('Your pages are still stored on this device.'),
      findsOneWidget,
    );
    expect(find.textContaining('no answer'), findsNothing);
    await tester.tap(find.text('Reload'));
    expect(reloads, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the app waits for the engine before opening anything', (
    tester,
  ) async {
    final engine = Completer<void>();
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          themeModeProvider.overrideWith((ref) => MThemeMode.light),
          storageEngineCheckedProvider.overrideWithValue(true),
          storageEngineProvider.overrideWith((ref) => engine.future),
        ],
        child: const ManyTypeApp(),
      ),
    );
    await tester.pump();
    expect(find.text('Starting ManyType'), findsOneWidget);
    expect(find.text('ManyType could not start'), findsNothing);
  });
}
