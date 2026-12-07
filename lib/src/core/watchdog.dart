import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'envelope.dart';

/// Reports the main isolate not answering for [threshold] as an `AppHang`.
///
/// The main isolate sends a beat, with a ready-made envelope, four times per
/// threshold. A second isolate counts its own ticks since the last beat. It writes
/// the event to the queue directory *while* the app hangs, so a force-quit
/// keeps it, and updates the duration until the app answers again.
class HangWatchdog {
  HangWatchdog({
    required this.threshold,
    required this.queueDir,
    required this.template,
    required this.onRecovered,
  });

  final Duration threshold;
  final String queueDir;

  /// The envelope to send if the app hangs now. Sent with every beat.
  final Map<String, Object?> Function() template;

  /// Called on the main isolate when a reported hang is over.
  final void Function() onRecovered;

  ReceivePort? _port;
  SendPort? _beats;
  Isolate? _isolate;
  Timer? _timer;
  bool _paused = false;
  bool _stopped = false;

  Duration get _interval => threshold ~/ 4;

  Future<void> start() async {
    final port = _port = ReceivePort();
    port.listen((m) {
      if (m is SendPort) {
        _beats = m;
        beat();
      } else {
        onRecovered();
      }
    });
    _timer = Timer.periodic(_interval, (_) => beat());
    final isolate = await Isolate.spawn(_watch, (port.sendPort, queueDir, _interval.inMicroseconds),
        debugName: 'bliptrace-watchdog');
    if (_stopped) {
      isolate.kill(priority: Isolate.immediate);
    } else {
      _isolate = isolate;
    }
  }

  /// "Still alive". Also called on each breadcrumb, so a hang right after a
  /// screen opens names that screen.
  void beat() {
    if (_paused) return;
    try {
      _beats?.send(template());
    } catch (_) {
      _beats?.send(true); // a value that cannot cross isolates: alive, keep the last template
    }
  }

  /// In the background the OS may freeze the main isolate: that is no hang.
  void pause() {
    _paused = true;
    _beats?.send(null);
  }

  void resume() {
    _paused = false;
    beat();
  }

  void stop() {
    _stopped = true;
    _timer?.cancel();
    _isolate?.kill(priority: Isolate.immediate);
    _port?.close();
  }
}

/// Ticks without a beat before it is a hang: the first may fall right after a
/// beat, so it takes one more than threshold / interval.
const _limit = 5;

void _watch((SendPort, String, int) args) {
  final (main, dir, micros) = args;
  final interval = Duration(microseconds: micros);
  final beats = ReceivePort();
  final sinceTick = Stopwatch()..start();
  Map<String, Object?>? template;
  var watching = false;
  var missed = 0;
  Map<String, Object?>? hang;
  String? path;

  beats.listen((m) {
    if (m is Map) template = m.cast<String, Object?>();
    watching = m != null && template != null;
    missed = 0;
    if (hang != null) {
      hang = null;
      main.send(true);
    }
  });

  Timer.periodic(interval, (_) {
    // This isolate was frozen too (app suspended, phone asleep): start over.
    final frozen = sinceTick.elapsed > interval * 3;
    sinceTick.reset();
    if (!watching) return;
    if (frozen && hang == null) {
      missed = 0;
      return;
    }
    if (++missed < _limit) return;
    try {
      if (hang == null) {
        final id = uuid4();
        hang = {...template!, 'event_id': id, 'occurred_at': timestamp()};
        // Same naming as DiskQueue: a name sort is oldest first.
        path = '$dir/${DateTime.now().microsecondsSinceEpoch.toString().padLeft(17, '0')}-$id';
      }
      final context = (hang!['context'] as Map).cast<String, Object?>();
      final custom = (context['custom'] as Map).cast<String, Object?>();
      final event = {
        ...hang!,
        'context': {
          ...context,
          'custom': {
            ...custom,
            'hang': {'at_least_ms': (missed - 1) * interval.inMilliseconds},
          },
        },
      };
      Directory(dir).createSync(recursive: true);
      File('$path.tmp')
        ..writeAsStringSync(jsonEncode(event), flush: true)
        ..renameSync('$path.json');
    } catch (_) {
      // never break the host app
    }
  });

  main.send(beats.sendPort);
}
