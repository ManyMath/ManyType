import 'package:flutter/foundation.dart';

/// Logs [error] to the console for whoever is diagnosing a problem and
/// returns [sentence], the plain message the person sees. Raw exception
/// text stays out of the interface.
String failureMessage(String sentence, Object error, [StackTrace? stack]) {
  debugPrint('$sentence $error');
  if (stack != null) debugPrintStack(stackTrace: stack, maxFrames: 8);
  return sentence;
}
