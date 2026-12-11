import 'dart:js_interop';

@JS('window.open')
external JSObject? _windowOpen(String url, String target, String features);

/// Opens [url] in a new tab, without giving it a handle back to this page.
Future<bool> openLink(String url) async {
  _windowOpen(url, '_blank', 'noopener,noreferrer');
  return true;
}
