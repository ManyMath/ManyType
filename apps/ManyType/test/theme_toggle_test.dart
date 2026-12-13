import 'dart:io';

import 'package:anytype/anytype.dart' show AccountRegistry;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:manyui/manyui.dart';

import 'package:manytype/src/theme.dart';
import 'package:manytype/src/theme_choice.dart';
import 'package:manytype/src/theme_choice_store_io.dart';

void main() {
  late MemoryThemeChoiceStore store;

  setUp(() {
    store = MemoryThemeChoiceStore();
    themeChoiceStore = store;
  });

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
  String shownLabel(WidgetTester tester) =>
      tester.widget<MIconButton>(find.byType(MIconButton)).label;

  testWidgets('a dark system shows the sun and the first click goes light', (
    tester,
  ) async {
    final container = await pumpToggle(tester, Brightness.dark);
    expect(container.read(themeModeProvider), MThemeMode.system);
    expect(shownIcon(tester), same(MIconData.sun));
    expect(shownLabel(tester), 'Use light theme');

    await tester.tap(find.byType(MIconButton));
    await tester.pump();
    expect(container.read(themeModeProvider), MThemeMode.light);
    expect(shownIcon(tester), same(MIconData.moon));
    expect(shownLabel(tester), 'Use dark theme');
    expect(store.read(), 'light');
  });

  testWidgets('a light system shows the moon and the first click goes dark', (
    tester,
  ) async {
    final container = await pumpToggle(tester, Brightness.light);
    expect(shownIcon(tester), same(MIconData.moon));
    expect(shownLabel(tester), 'Use dark theme');

    await tester.tap(find.byType(MIconButton));
    await tester.pump();
    expect(container.read(themeModeProvider), MThemeMode.dark);
    expect(shownIcon(tester), same(MIconData.sun));
    expect(store.read(), 'dark');
  });

  testWidgets('a saved choice wins over the system on the next start', (
    tester,
  ) async {
    store.write('dark');
    final container = await pumpToggle(tester, Brightness.light);
    expect(container.read(themeModeProvider), MThemeMode.dark);
    expect(shownLabel(tester), 'Use light theme');
  });

  test('anything but a saved light or dark follows the system', () {
    expect(savedThemeMode(MemoryThemeChoiceStore()), MThemeMode.system);
    expect(savedThemeMode(MemoryThemeChoiceStore('light')), MThemeMode.light);
    expect(savedThemeMode(MemoryThemeChoiceStore('blue')), MThemeMode.system);
  });

  test('the desktop store keeps the choice in the app data directory', () {
    final dir = Directory.systemTemp.createTempSync('manytype_theme_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    AccountRegistry.testBaseDirOverride = dir.path;
    addTearDown(() => AccountRegistry.testBaseDirOverride = null);

    final store = platformThemeChoiceStore();
    expect(store.read(), isNull);
    store.write('dark');
    expect(platformThemeChoiceStore().read(), 'dark');
    expect(File('${dir.path}/theme').readAsStringSync(), 'dark');
  });
}
