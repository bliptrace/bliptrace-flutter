import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:stack_trace/stack_trace.dart';

import 'core/client.dart';
import 'core/queue.dart';
import 'core/transport.dart';
import 'core/watchdog.dart';
import 'options.dart';

/// Entry point. Call [init] once, before `runApp` (or pass `appRunner`).
class Bliptrace {
  Bliptrace._();

  static BliptraceClient? _client;
  static Timer? _timer;
  static _Lifecycle? _lifecycle;
  static HangWatchdog? _watchdog;
  static String? _callerPackage;

  /// The package that called [init] — the app itself, since init runs from its `main`.
  static String? _packageOf(StackTrace st) {
    try {
      for (final f in Trace.from(st).frames) {
        final p = f.package;
        if (p != null && p != 'bliptrace_flutter' && p != 'flutter') return p;
      }
    } catch (_) {}
    return null;
  }

  /// The active client, or null before [init] / when disabled.
  static BliptraceClient? get client => _client;

  /// Installs the error hooks and replays anything queued by a previous run.
  ///
  /// With [appRunner], the app runs inside a guarded zone so zone errors are
  /// captured too. [transport] and [queueDirectory] are for tests.
  static Future<void> init(
    BliptraceOptions options, {
    FutureOr<void> Function()? appRunner,
    Transport? transport,
    Directory? queueDirectory,
  }) async {
    _callerPackage = _packageOf(StackTrace.current);
    if (appRunner == null) {
      await _setUp(options, transport, queueDirectory);
      return;
    }
    await runZonedGuarded(() async {
      WidgetsFlutterBinding.ensureInitialized();
      await _setUp(options, transport, queueDirectory);
      await appRunner();
    }, (e, st) => captureException(e, stackTrace: st, level: 'fatal'));
  }

  static Future<void> _setUp(
      BliptraceOptions options, Transport? transport, Directory? queueDirectory) async {
    try {
      WidgetsFlutterBinding.ensureInitialized();
      if (kIsWeb || !options.enabled || options.key.isEmpty) return;

      final dir = queueDirectory ??
          Directory('${(await getApplicationSupportDirectory()).path}/bliptrace/queue');
      final client = BliptraceClient(
        options,
        queue: DiskQueue(dir, maxFiles: options.maxQueued, maxAge: options.maxQueueAge),
        transport: transport ?? HttpTransport(timeout: options.timeout),
      );
      _client = client;
      await _collectContext(client, options);

      final previousFlutter = FlutterError.onError;
      FlutterError.onError = (details) {
        captureException(details.exception, stackTrace: details.stack);
        previousFlutter?.call(details); // keep the console dump / red screen
      };

      final previousPlatform = PlatformDispatcher.instance.onError;
      PlatformDispatcher.instance.onError = (e, st) {
        captureException(e, stackTrace: st, level: 'fatal');
        return previousPlatform?.call(e, st) ?? false; // false = let Flutter log it too
      };

      _timer?.cancel();
      _timer = Timer.periodic(options.retryInterval, (_) => client.flush());
      _lifecycle ??= _Lifecycle()..attach();
      unawaited(client.flush()); // events left by a crash in the last run

      final threshold = options.hangThreshold;
      if (!kDebugMode && threshold != null && !options.ignoreErrors.contains('AppHang')) {
        _watchdog?.stop();
        final dog = _watchdog = HangWatchdog(
          threshold: threshold,
          queueDir: dir.path,
          template: client.hangTemplate,
          onRecovered: client.flush,
        );
        client.onBreadcrumb = dog.beat;
        if (!_visible(WidgetsBinding.instance.lifecycleState)) dog.pause();
        await dog.start();
      }
    } catch (_) {
      // never break the host app
    }
  }

  static Future<void> _collectContext(BliptraceClient c, BliptraceOptions o) async {
    try {
      final pkg = await PackageInfo.fromPlatform();
      c.custom['app'] = {'version': pkg.version, 'build_number': pkg.buildNumber, 'package': pkg.packageName};
      c.tags['app_version'] = '${pkg.version}+${pkg.buildNumber}';
      c.defaultRelease = '${pkg.packageName}@${pkg.version}+${pkg.buildNumber}';
    } catch (_) {}
    c.inAppPackages.addAll(o.inAppPackages);
    if (c.inAppPackages.isEmpty && _callerPackage != null) c.inAppPackages.add(_callerPackage!);

    c.tags['platform'] = Platform.operatingSystem;
    try {
      final info = DeviceInfoPlugin();
      if (Platform.isAndroid) {
        final a = await info.androidInfo;
        c.custom['device'] = {
          'os': 'android', 'os_version': a.version.release, 'sdk_int': a.version.sdkInt,
          'model': a.model, 'manufacturer': a.manufacturer, 'is_physical_device': a.isPhysicalDevice,
        };
      } else if (Platform.isIOS) {
        final i = await info.iosInfo;
        c.custom['device'] = {
          'os': 'ios', 'os_version': i.systemVersion, 'model': i.utsname.machine,
          'manufacturer': 'Apple', 'is_physical_device': i.isPhysicalDevice,
        };
      } else {
        c.custom['device'] = {'os': Platform.operatingSystem, 'os_version': Platform.operatingSystemVersion};
      }
    } catch (_) {}
  }

  static bool _visible(AppLifecycleState? s) =>
      s == null || s == AppLifecycleState.resumed || s == AppLifecycleState.inactive;

  /// Never throws. Returns the queued `event_id`, or null when dropped.
  static Future<String?> captureException(Object error,
      {StackTrace? stackTrace, String level = 'error', String? fingerprintHint}) async {
    return _client?.captureException(error, stackTrace ?? StackTrace.current,
        level: level, fingerprintHint: fingerprintHint);
  }

  static Future<String?> captureMessage(String message, {String level = 'info'}) async =>
      _client?.captureMessage(message, level: level);

  static void breadcrumb(String category, String message,
          {String type = 'user', String level = 'info', Map<String, Object?>? data}) =>
      _client?.breadcrumb(type, message, category: category, level: level, data: data);

  /// Sends only the id. Pass null to clear (e.g. on sign-out).
  static void setUser({String? id}) => _client?.userId = id;

  static void setTag(String key, String value) => _client?.tags[key] = value;

  /// Sends what is queued now (e.g. before the app is backgrounded).
  static Future<void> flush() async => _client?.flush();

  /// Stops capturing. Hooks installed by [init] stay but become no-ops.
  @visibleForTesting
  static void close() {
    _timer?.cancel();
    _timer = null;
    _watchdog?.stop();
    _watchdog = null;
    _lifecycle?.detach();
    _lifecycle = null;
    _client = null;
  }
}

/// Flushes when the app comes back to the foreground or is about to go to the background.
class _Lifecycle with WidgetsBindingObserver {
  void attach() => WidgetsBinding.instance.addObserver(this);
  void detach() => WidgetsBinding.instance.removeObserver(this);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (Bliptrace._visible(state)) {
      Bliptrace._watchdog?.resume();
    } else {
      Bliptrace._watchdog?.pause();
    }
    if (state == AppLifecycleState.resumed || state == AppLifecycleState.paused) {
      Bliptrace.flush();
    }
  }
}

/// Records route changes as `navigation` breadcrumbs.
/// `MaterialApp(navigatorObservers: [BliptraceNavigatorObserver()])`.
class BliptraceNavigatorObserver extends NavigatorObserver {
  BliptraceNavigatorObserver({this.nameOf});

  /// What to call a route. Use it when route names carry ids or tokens, which
  /// must not leave the device. Default: the route's name, else its type.
  final String Function(Route<dynamic> route)? nameOf;

  String? _name(Route<dynamic>? r) =>
      r == null ? null : nameOf?.call(r) ?? r.settings.name ?? '${r.runtimeType}';

  void _crumb(String action, Route<dynamic>? to, Route<dynamic>? from) {
    final name = _name(to);
    Bliptrace._client?.screen = name;
    Bliptrace.breadcrumb('navigation', '$action $name',
        type: 'navigation', data: {'from': _name(from), 'to': name});
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _crumb('push', route, previousRoute);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _crumb('pop', previousRoute, route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) => _crumb('replace', newRoute, oldRoute);
}
