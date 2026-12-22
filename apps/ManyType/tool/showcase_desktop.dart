// Desktop showcase capture for ManyType.com, run by
// apps/ManyType.com/tool/capture_showcase.sh; see that script for usage.
//
// Built with `flutter build linux -t tool/showcase_desktop.dart`, this is the
// ManyType app itself with a driver around it. The driver finds controls in
// the widget tree and clicks them with xdotool, so input arrives through the
// X server as a person's would: it opens the demo workspace with "Explore
// demo workspace", opens each page named in SHOWCASE_VIEWS, and writes a PNG
// of the window in the light and the dark theme. The account, its database and the theme choice live in
// SHOWCASE_DATA, so a run never touches a real ManyType profile, and the
// recovery phrase stays in memory instead of the system keyring.
//
// Environment:
//   SHOWCASE_OUT    directory for <shot>-light.png and <shot>-dark.png
//   SHOWCASE_DATA   empty directory for the throwaway demo account
//   SHOWCASE_VIEWS  shot=page pairs separated by ';', for example
//                   "desktop=Run my own sync server;desktop-2=Weekly check-in"
//   SHOWCASE_SIZE   window size in logical pixels (default 1152x720)
//   SHOWCASE_SCALE  device pixel ratio (default 2, from GDK_SCALE=2); the
//                   script sizes the window, capture waits for both and
//                   writes PNGs of size x scale (2304x1440)
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:anytype/anytype.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:manyui/manyui.dart';

import 'package:manytype/src/app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  final out = env['SHOWCASE_OUT'];
  final data = env['SHOWCASE_DATA'];
  if (out == null || data == null) {
    stderr.writeln('SHOWCASE_OUT and SHOWCASE_DATA are required');
    exit(2);
  }
  AccountRegistry.testBaseDirOverride = data;
  AccountRegistry.configureRecoveryPhraseStore(_MemoryRecoveryPhraseStore());

  final views = <(String, String)>[
    for (final pair in (env['SHOWCASE_VIEWS'] ?? '').split(';'))
      if (pair.contains('='))
        (
          pair.split('=').first.trim(),
          pair.split('=').skip(1).join('=').trim(),
        ),
  ];
  final size = (env['SHOWCASE_SIZE'] ?? '1152x720').split('x').map(int.parse);
  final scale = double.parse(env['SHOWCASE_SCALE'] ?? '2');

  final boundary = GlobalKey();
  runApp(
    ProviderScope(
      child: RepaintBoundary(key: boundary, child: const ManyTypeApp()),
    ),
  );

  final driver = _Driver(boundary, Directory(out));
  try {
    await driver.waitForWindow(
      size.first.toDouble(),
      size.last.toDouble(),
      scale,
    );
    await driver.openDemo();
    for (final theme in <String>['light', 'dark']) {
      await driver.useTheme(theme);
      for (final (shot, page) in views) {
        await driver.openPage(page);
        await driver.capture('$shot-$theme.png');
      }
    }
    exit(0);
  } catch (error, stack) {
    stderr.writeln('showcase capture failed: $error\n$stack');
    await driver.capture('failure.png').catchError((_) {});
    exit(1);
  }
}

class _Driver {
  _Driver(this.boundary, this.out);

  final GlobalKey boundary;
  final Directory out;
  double _scale = 1;
  Size _size = Size.zero;

  void log(String message) => stdout.writeln('showcase: $message');

  /// Waits until [test] holds, checking after each frame.
  Future<void> until(
    String what,
    bool Function() test, {
    Duration timeout = const Duration(seconds: 60),
  }) async {
    final end = DateTime.now().add(timeout);
    while (!test()) {
      if (DateTime.now().isAfter(end)) throw StateError('timed out: $what');
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  Future<void> waitForWindow(double width, double height, double scale) async {
    final view = WidgetsBinding.instance.platformDispatcher.views.first;
    await until(
      'a ${width.toInt()}x${height.toInt()} window at scale $scale',
      () =>
          view.devicePixelRatio == scale &&
          view.physicalSize == Size(width * scale, height * scale),
    );
    _scale = scale;
    _size = Size(width, height);
    log(
      'window is ${width.toInt()}x${height.toInt()} at scale $scale '
      '(${view.physicalSize.width.toInt()}x${view.physicalSize.height.toInt()})',
    );
  }

  List<Element> elements() {
    final found = <Element>[];
    void visit(Element element) {
      found.add(element);
      element.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
    return found;
  }

  /// The centre of [element] when a tap there would reach it: laid out
  /// inside the window and not offstage or covered. Null otherwise.
  Offset? centre(Element element) {
    final box = element.renderObject;
    if (box is! RenderBox || !box.hasSize || !box.attached) return null;
    final point = box.localToGlobal(box.size.center(Offset.zero));
    final view = WidgetsBinding.instance.platformDispatcher.views.first;
    if (!(Offset.zero & (view.physicalSize / view.devicePixelRatio)).contains(
      point,
    )) {
      return null;
    }
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(result, point, view.viewId);
    return result.path.any((entry) => entry.target == box) ? point : null;
  }

  Element? text(String data) => elements()
      .where((e) => e.widget is Text && (e.widget as Text).data == data)
      .where((e) => centre(e) != null)
      .firstOrNull;

  Element? iconButton(String label) => elements()
      .where((e) => e.widget is MIconButton)
      .where((e) => (e.widget as MIconButton).label == label)
      .where((e) => centre(e) != null)
      .firstOrNull;

  /// The text in the open page's title field.
  String? pageTitle() {
    final field = elements()
        .where(
          (e) =>
              e.widget is MTextField &&
              (e.widget as MTextField).semanticLabel == 'Page title',
        )
        .firstOrNull;
    if (field == null) return null;
    String? value;
    void visit(Element element) {
      if (value != null) return;
      final widget = element.widget;
      if (widget is EditableText) {
        value = widget.controller.text;
        return;
      }
      element.visitChildren(visit);
    }

    field.visitChildren(visit);
    return value;
  }

  /// Runs xdotool against the X display the app is on. Input goes through
  /// the X server and the GTK embedder, as a person's mouse does; the window
  /// sits at the screen's origin, so window and screen pixels agree.
  Future<void> _xdotool(List<String> args) async {
    final result = await Process.run('xdotool', args);
    if (result.exitCode != 0) {
      throw StateError('xdotool ${args.join(' ')}: ${result.stderr}');
    }
  }

  List<String> _screen(Offset at) => <String>[
    '${(at.dx * _scale).round()}',
    '${(at.dy * _scale).round()}',
  ];

  /// Moves the mouse to [at], in logical pixels.
  Future<void> hover(Offset at) =>
      _xdotool(<String>['mousemove', ..._screen(at)]);

  Future<void> tap(Element element, String what) async {
    final at = centre(element);
    if (at == null) throw StateError('$what is not on screen');
    await _xdotool(<String>['mousemove', ..._screen(at), 'click', '1']);
    log('clicked $what at ${at.dx.round()},${at.dy.round()}');
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }

  Future<void> openDemo() async {
    await until('the first-run screen', () {
      return text('Explore demo workspace') != null;
    });
    await tap(text('Explore demo workspace')!, 'Explore demo workspace');
    // The demo opens on Start here once the seed has finished, with its
    // collections in the sidebar.
    await until(
      'the demo workspace',
      () => pageTitle() == 'Start here' && text('Reading list') != null,
      timeout: const Duration(minutes: 3),
    );
    log('demo workspace is open');
  }

  Future<void> useTheme(String theme) async {
    final other = theme == 'dark' ? 'Use light theme' : 'Use dark theme';
    final wanted = theme == 'dark' ? 'Use dark theme' : 'Use light theme';
    await until('the theme toggle', () {
      return iconButton(other) != null || iconButton(wanted) != null;
    });
    final toggle = iconButton(wanted);
    if (toggle != null) {
      await tap(toggle, wanted);
      await until('the $theme theme', () => iconButton(other) != null);
    }
  }

  Future<void> openPage(String name) async {
    if (pageTitle() != name) {
      await until('$name in the page list', () => text(name) != null);
      await tap(text(name)!, name);
      await until('$name to open', () => pageTitle() == name);
    }
    // Leave the editor at rest: the pointer on the empty middle of the app
    // header, and time for the page's properties and lists to load.
    await hover(Offset(_size.width / 2, 28));
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    await WidgetsBinding.instance.endOfFrame;
  }

  Future<void> capture(String file) async {
    final object = boundary.currentContext?.findRenderObject();
    if (object is! RenderRepaintBoundary) {
      throw StateError('no app boundary to capture');
    }
    final image = await object.toImage(pixelRatio: _scale);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    out.createSync(recursive: true);
    File(
      '${out.path}${Platform.pathSeparator}$file',
    ).writeAsBytesSync(bytes!.buffer.asUint8List());
    log('wrote $file');
  }
}

class _MemoryRecoveryPhraseStore implements RecoveryPhraseStore {
  final Map<String, String> _values = <String, String>{};

  @override
  Future<void> delete(String accountId) async {
    _values.remove(accountId);
  }

  @override
  Future<String?> read(String accountId) async => _values[accountId];

  @override
  Future<void> write(String accountId, String recoveryPhrase) async {
    _values[accountId] = recoveryPhrase;
  }
}
