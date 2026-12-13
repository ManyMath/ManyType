import 'dart:io';

// The barrel exports the web registry to the analyzer, which has no
// baseDir; this file only builds where dart:io exists.
// ignore: implementation_imports
import 'package:anytype/src/account_registry_native.dart' show AccountRegistry;

import 'theme_choice.dart';

ThemeChoiceStore platformThemeChoiceStore() => _FileThemeChoiceStore();

class _FileThemeChoiceStore implements ThemeChoiceStore {
  // Beside the account registry, in the app's own data directory.
  File get _file =>
      File('${AccountRegistry.baseDir}${Platform.pathSeparator}theme');

  // A missing or unreadable file means no choice yet: follow the system.
  @override
  String? read() {
    try {
      return _file.readAsStringSync().trim();
    } on FileSystemException {
      return null;
    }
  }

  @override
  void write(String value) {
    try {
      _file.parent.createSync(recursive: true);
      _file.writeAsStringSync(value);
    } on FileSystemException {
      // The choice then lasts until the app closes.
    }
  }
}
