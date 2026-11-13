import 'package:flutter/widgets.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:manyui/manyui.dart';
import 'package:manyui_riverpod/manyui_riverpod.dart';

final themeModeProvider = mThemeModeProvider;

MThemeData manyTypeLightTheme() =>
    MThemeData.workbenchLight(primary: const Color(0xFF2E7D32));

MThemeData manyTypeDarkTheme() =>
    MThemeData.workbenchDark(primary: const Color(0xFF78C87C));

/// Header button that switches between the light and dark theme.
///
/// The icon is the theme a click switches to, taken from the brightness on
/// screen now, so it is also right while the mode still follows the system.
class ThemeToggleButton extends ConsumerWidget {
  const ThemeToggleButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watchMThemeMode(themeModeProvider);
    final dark =
        mode == MThemeMode.dark ||
        (mode == MThemeMode.system &&
            MediaQuery.platformBrightnessOf(context) == Brightness.dark);
    return MIconButton(
      icon: dark ? MIconData.sun : MIconData.moon,
      label: 'Toggle theme',
      size: MButtonSize.sm,
      onPressed: () => ref.setMThemeMode(
        dark ? MThemeMode.light : MThemeMode.dark,
        themeModeProvider,
      ),
    );
  }
}
