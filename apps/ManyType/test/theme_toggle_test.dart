import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:manyui/manyui.dart';

import 'package:manytype/src/theme.dart';

void main() {
  Future<ProviderContainer> pumpToggle(
    WidgetTester tester,
    Brightness platformBrightness,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    tester.platformDispatcher.platformBrightnessTestValue = platformBrightness;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: Consumer(
          builder: (context, ref, _) => MWidgetsApp(
            theme: manyTypeLightTheme(),
            darkTheme: manyTypeDarkTheme(),
            themeMode: ref.watch(themeModeProvider),
            home: const Center(child: ThemeToggleButton()),
          ),
        ),
      ),
    );
    return container;
  }

  MIconData shownIcon(WidgetTester tester) =>
      tester.widget<MIconButton>(find.byType(MIconButton)).icon;

  testWidgets('a dark system shows the sun and the first click goes light', (
    tester,
  ) async {
    final container = await pumpToggle(tester, Brightness.dark);
    expect(container.read(themeModeProvider), MThemeMode.system);
    expect(shownIcon(tester), same(MIconData.sun));

    await tester.tap(find.byType(MIconButton));
    await tester.pump();
    expect(container.read(themeModeProvider), MThemeMode.light);
    expect(shownIcon(tester), same(MIconData.moon));
  });

  testWidgets('a light system shows the moon and the first click goes dark', (
    tester,
  ) async {
    final container = await pumpToggle(tester, Brightness.light);
    expect(shownIcon(tester), same(MIconData.moon));

    await tester.tap(find.byType(MIconButton));
    await tester.pump();
    expect(container.read(themeModeProvider), MThemeMode.dark);
    expect(shownIcon(tester), same(MIconData.sun));
  });
}
