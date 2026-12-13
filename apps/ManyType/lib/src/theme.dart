import 'package:flutter/widgets.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:manyui/manyui.dart';
import 'package:manyui_riverpod/manyui_riverpod.dart';

import 'theme_choice.dart';

/// The theme mode, starting from the saved choice (the system's until the
/// toggle is first used).
final themeModeProvider = StateProvider<MThemeMode>(
  (ref) => savedThemeMode(themeChoiceStore),
);

MThemeData manyTypeLightTheme() =>
    MThemeData.workbenchLight(primary: const Color(0xFF2E7D32));

MThemeData manyTypeDarkTheme() =>
    MThemeData.workbenchDark(primary: const Color(0xFF78C87C));

/// Header button that switches between the light and dark theme.
///
/// It steps from the theme on screen, so the first press always changes
/// what is shown, also while the mode still follows the system. The icon
/// and label name the theme a press switches to, and the choice is saved
/// for the next visit.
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
      label: dark ? 'Use light theme' : 'Use dark theme',
      size: MButtonSize.sm,
      onPressed: () {
        final next = dark ? MThemeMode.light : MThemeMode.dark;
        ref.setMThemeMode(next, themeModeProvider);
        themeChoiceStore.write(next.name);
      },
    );
  }
}
