import 'dart:js_interop';

import 'theme_choice.dart';

ThemeChoiceStore platformThemeChoiceStore() => _LocalStorageThemeChoiceStore();

extension type _Storage(JSObject _) implements JSObject {
  external String? getItem(String key);
  external void setItem(String key, String value);
}

@JS('localStorage')
external _Storage get _localStorage;

class _LocalStorageThemeChoiceStore implements ThemeChoiceStore {
  static const _key = 'manytype_theme';

  // Storage can be refused, for example in a private window. The theme then
  // follows the system, which is the default anyway.
  @override
  String? read() {
    try {
      return _localStorage.getItem(_key);
    } catch (_) {
      return null;
    }
  }

  @override
  void write(String value) {
    try {
      _localStorage.setItem(_key, value);
    } catch (_) {}
  }
}
