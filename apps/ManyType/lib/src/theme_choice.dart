import 'package:manyui/manyui.dart';

import 'theme_choice_store_io.dart'
    if (dart.library.js_interop) 'theme_choice_store_web.dart';

/// Where the person's choice of theme is kept between visits.
abstract class ThemeChoiceStore {
  String? read();
  void write(String value);
}

/// Keeps the choice for as long as the app runs. Used by tests.
class MemoryThemeChoiceStore implements ThemeChoiceStore {
  MemoryThemeChoiceStore([this._value]);

  String? _value;

  @override
  String? read() => _value;

  @override
  void write(String value) => _value = value;
}

/// The store this platform keeps the choice in: the browser's local storage
/// on the web, a small file beside the account registry elsewhere.
ThemeChoiceStore themeChoiceStore = platformThemeChoiceStore();

/// The theme to start in: the saved choice, otherwise the system's.
MThemeMode savedThemeMode(ThemeChoiceStore store) => switch (store.read()) {
  'dark' => MThemeMode.dark,
  'light' => MThemeMode.light,
  _ => MThemeMode.system,
};
