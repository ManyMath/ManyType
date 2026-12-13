import 'dart:js_interop';

@JS('location.reload')
external void _reload();

/// Reloads the page.
void reloadApp() => _reload();
