import 'package:anytype/anytype.dart' show isAllowedLinkAddress;
import 'package:hooks_riverpod/hooks_riverpod.dart';

import 'link_opener_io.dart'
    if (dart.library.js_interop) 'link_opener_web.dart'
    as platform;

/// Opens a link address outside the app. Returns false when the address
/// is not one ManyType opens (only http, https and mailto) or the platform
/// could not open it.
typedef LinkOpener = Future<bool> Function(String url);

final linkOpenerProvider = Provider<LinkOpener>(
  (ref) => (url) async {
    if (!isAllowedLinkAddress(url)) return false;
    return platform.openLink(url.trim());
  },
);
