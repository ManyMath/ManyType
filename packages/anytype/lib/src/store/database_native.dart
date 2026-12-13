import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';

import 'web_storage_diagnostics.dart';

/// [onWebStorageDiagnostics] is web-only diagnostics; ignored here since
/// native storage is always a real, durable, single-process file.
Future<QueryExecutor> openDatabaseForApp(
  String dbPath, {
  WebStorageDiagnosticsCallback? onWebStorageDiagnostics,
}) async {
  final dir = Directory(dbPath).parent;
  if (!await dir.exists()) {
    await dir.create(recursive: true);
  }
  return NativeDatabase.createInBackground(File(dbPath));
}

Future<QueryExecutor> openDatabaseForTesting({String? name}) {
  return Future.value(NativeDatabase.memory());
}

Future<Never> openWasmDatabaseForTesting({String? name}) {
  throw UnsupportedError('openWasmDatabaseForTesting is only supported on web');
}

/// The web build's engine check (see `database_web.dart`). Native builds link SQLite into the app, so there is nothing to load.
Future<void> checkStorageEngine({
  Duration timeout = const Duration(seconds: 20),
}) async {}
