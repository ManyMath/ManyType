import 'dart:io';

/// Hands [url] to the desktop's default handler. The address is passed as
/// one argument, never through a shell.
Future<bool> openLink(String url) async {
  final (String command, List<String> arguments) = Platform.isMacOS
      ? ('open', <String>[url])
      : Platform.isWindows
      ? ('rundll32', <String>['url.dll,FileProtocolHandler', url])
      : ('xdg-open', <String>[url]);
  try {
    final result = await Process.run(command, arguments);
    return result.exitCode == 0;
  } on ProcessException {
    return false;
  }
}
