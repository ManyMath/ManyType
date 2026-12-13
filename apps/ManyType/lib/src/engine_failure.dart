import 'package:anytype/anytype.dart' show checkStorageEngine;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:manyui/manyui.dart';

import 'branding.dart';
import 'failure.dart';
import 'reload_io.dart' if (dart.library.js_interop) 'reload_web.dart';

/// Resolves once the storage engine has started: at once on desktop, after
/// `sqlite3.wasm` and the database worker load on the web. Fails when they
/// do not load or do not answer in time.
final storageEngineProvider = FutureProvider<void>((ref) async {
  try {
    await checkStorageEngine();
  } catch (error, stack) {
    failureMessage(
      'ManyType could not start its storage engine.',
      error,
      stack,
    );
    rethrow;
  }
});

/// Whether the app waits for [storageEngineProvider] before it opens. Only
/// the web build loads its engine at run time.
final storageEngineCheckedProvider = Provider<bool>((ref) => kIsWeb);

/// Reloads the app. On the web this reloads the page.
final appReloaderProvider = Provider<VoidCallback>((ref) => reloadApp);

/// What ManyType shows instead of itself when its storage engine did not
/// start. Nothing has been read or written at that point, so the pages
/// already stored are untouched.
class EngineFailureScreen extends ConsumerWidget {
  const EngineFailureScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = MTheme.of(context);
    final muted = theme.typography.body.copyWith(
      color: theme.colors.mutedForeground,
    );
    return ColoredBox(
      color: theme.colors.background,
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const ExcludeSemantics(child: ManyTypeMark()),
                  const SizedBox(height: 20),
                  Semantics(
                    header: true,
                    child: Text(
                      'ManyType could not start',
                      style: theme.typography.headlineSmall,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'It did not finish loading. Check your connection and '
                    'reload. If it keeps happening, try another browser.',
                    style: muted,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Your pages are still stored on this device.',
                    style: muted,
                  ),
                  const SizedBox(height: 20),
                  MButton(
                    autofocus: true,
                    onPressed: ref.read(appReloaderProvider),
                    child: const Text('Reload'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
