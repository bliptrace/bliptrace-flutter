import 'dart:collection';
import 'dart:io' show Platform;
import 'dart:math';

import '../options.dart';
import 'envelope.dart';
import 'queue.dart';
import 'transport.dart';

/// Builds envelopes, queues them on disk and flushes the queue. No Flutter imports,
/// so it is testable with plain `dart test`-style tests and fakes.
class BliptraceClient {
  BliptraceClient(this.options, {required this.queue, required this.transport, Random? random})
      : _random = random ?? Random();

  final BliptraceOptions options;
  final DiskQueue queue;
  final Transport transport;
  final Random _random;

  final Set<String> inAppPackages = {};
  final Map<String, Object?> custom = {};
  final Map<String, String> tags = {};
  final Queue<Map<String, Object?>> _breadcrumbs = Queue();
  String? userId;

  /// The screen on top, set by `BliptraceNavigatorObserver`.
  String? screen;

  /// Called after each breadcrumb.
  void Function()? onBreadcrumb;

  /// Used when [BliptraceOptions.release] is not set; init fills it from the app's version.
  String? defaultRelease;
  Future<void>? _flushing;

  late final Set<String> _scrubKeys = options.scrubKeys.map((k) => k.toLowerCase()).toSet();

  void breadcrumb(String type, String message,
      {String? category, String level = 'info', Map<String, Object?>? data}) {
    _breadcrumbs.addLast({
      'timestamp': timestamp(),
      'type': type,
      if (category != null) 'category': category,
      'level': levels.contains(level) ? level : 'info',
      'message': truncate(message, options.maxMessage),
      if (data != null) 'data': data,
    });
    while (_breadcrumbs.length > options.maxBreadcrumbs) {
      _breadcrumbs.removeFirst();
    }
    onBreadcrumb?.call();
  }

  /// Never throws. Returns the `event_id`, or null when the event was dropped.
  Future<String?> captureException(Object error, StackTrace? stack,
      {String level = 'error', String? fingerprintHint}) async {
    try {
      if (!_accept(level) || options.ignoreErrors.contains(error.runtimeType.toString())) {
        return null;
      }
      final env = build(error.runtimeType.toString(), error.toString(), stack, level, fingerprintHint);
      await queue.put(env);
      flush(); // fire and forget
      return env['event_id'] as String;
    } catch (_) {
      return null;
    }
  }

  Future<String?> captureMessage(String message, {String level = 'info'}) async {
    try {
      if (!_accept(level)) return null;
      final env = build('Message', message, StackTrace.current, level, null);
      await queue.put(env);
      flush();
      return env['event_id'] as String;
    } catch (_) {
      return null;
    }
  }

  bool _accept(String level) {
    if (!options.enabled || options.key.isEmpty) return false;
    if (level == 'error' || level == 'fatal') return true; // failures are always kept
    return options.sampleRate >= 1 || _random.nextDouble() < options.sampleRate;
  }

  Map<String, Object?> build(
      String type, String message, StackTrace? stack, String level, String? fingerprintHint) {
    final env = <String, Object?>{
      'schema_version': '1.0',
      'event_id': uuid4(),
      'occurred_at': timestamp(),
      'runtime': {'name': 'dart', 'version': Platform.version.split(' ').first},
      'sdk': {'name': sdkName, 'version': sdkVersion},
      'environment': options.environment,
      'release': options.release ?? defaultRelease,
      'level': levels.contains(level) ? level : 'error',
      'exception': {
        'type': type.isEmpty ? 'Error' : type,
        'message': truncate(message, options.maxMessage),
        'frames': parseFrames(stack, inAppPackages, options.maxFrames),
      },
      if (fingerprintHint != null) 'fingerprint_hint': fingerprintHint,
      'context': {
        if (userId != null) 'user': {'id': userId},
        'custom': Map.of(custom),
      },
      'breadcrumbs': List.of(_breadcrumbs),
      'tags': Map.of(tags),
    };
    return scrub(env, _scrubKeys) as Map<String, Object?>;
  }

  /// The event the watchdog sends if the app hangs now. One issue per screen:
  /// the main isolate cannot be asked for its stack while it is busy.
  Map<String, Object?> hangTemplate() {
    final on = screen == null ? '' : ' on $screen';
    return build('AppHang', 'App not responding$on', null, 'error', 'AppHang$on');
  }

  /// Sends queued envelopes oldest first. One flush at a time; stops at the first
  /// network failure, 408, 429 or 5xx and leaves the rest for the next attempt.
  Future<void> flush() => _flushing ??= _flush().whenComplete(() => _flushing = null);

  Future<void> _flush() async {
    try {
      for (final f in await queue.pending()) {
        final env = await queue.read(f);
        if (env == null) continue;
        final status = await transport.send(options.ingestUri, options.key, env);
        if (status == null || status == 408 || status == 429 || status >= 500) return;
        await queue.remove(f); // 2xx done; other 4xx will never succeed
      }
    } catch (_) {}
  }
}
