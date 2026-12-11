import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import 'package:manytype/src/home/link_opener.dart';

void main() {
  test('the link opener refuses addresses other than web and mail', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final open = container.read(linkOpenerProvider);
    for (final url in <String>[
      'javascript:alert(1)',
      'file:///etc/passwd',
      'data:text/html,hi',
      'example.org',
      '',
    ]) {
      expect(await open(url), isFalse, reason: url);
    }
  });
}
