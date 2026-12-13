import 'package:drift/drift.dart';

import 'web_storage_diagnostics.dart';

Future<QueryExecutor> openDatabaseForApp(
  String dbPath, {
  WebStorageDiagnosticsCallback? onWebStorageDiagnostics,
}) {
  throw UnsupportedError(
    'openDatabaseForApp is not supported on this platform',
  );
}

Future<QueryExecutor> openDatabaseForTesting({String? name}) {
  throw UnsupportedError(
    'openDatabaseForTesting is not supported on this platform',
  );
}

Future<Never> openWasmDatabaseForTesting({String? name}) {
  throw UnsupportedError('openWasmDatabaseForTesting is only supported on web');
}

/// The web build's engine check (see `database_web.dart`). No engine to check on this platform.
Future<void> checkStorageEngine({
  Duration timeout = const Duration(seconds: 20),
}) async {}
