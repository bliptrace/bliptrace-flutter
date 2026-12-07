import 'dart:convert';
import 'dart:io';

import 'package:bliptrace_flutter/src/core/client.dart';
import 'package:bliptrace_flutter/src/core/queue.dart';
import 'package:bliptrace_flutter/src/core/transport.dart';
import 'package:bliptrace_flutter/src/core/watchdog.dart';
import 'package:bliptrace_flutter/src/options.dart';
import 'package:flutter_test/flutter_test.dart';

class _Sent implements Transport {
  final events = <Map<String, Object?>>[];

  @override
  Future<int?> send(Uri uri, String key, Map<String, Object?> envelope) async {
    events.add(envelope);
    return 202;
  }
}

/// Blocks this isolate, as a runaway loop in a paint would.
void _hang(int ms) => sleep(Duration(milliseconds: ms));

Future<void> _wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  late Directory dir;
  late _Sent sent;
  late BliptraceClient client;
  late HangWatchdog dog;
  var recovered = 0;

  List<File> files() => dir.listSync().whereType<File>().where((f) => f.path.endsWith('.json')).toList();

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('bliptrace_hang');
    sent = _Sent();
    recovered = 0;
    client = BliptraceClient(
      BliptraceOptions(key: 'k'),
      queue: DiskQueue(dir, maxFiles: 10, maxAge: const Duration(days: 1)),
      transport: sent,
    );
    dog = HangWatchdog(
      threshold: const Duration(milliseconds: 400),
      queueDir: dir.path,
      template: client.hangTemplate,
      onRecovered: () => recovered++,
    );
    client.onBreadcrumb = dog.beat;
    await dog.start();
    await _wait(300);
  });

  tearDown(() {
    dog.stop();
    dir.deleteSync(recursive: true);
  });

  test('a hang is on disk before the app answers again, then sent once', () async {
    client.screen = '/flyover';
    client.breadcrumb('navigation', 'push /flyover');
    _hang(1500);

    // Nothing on this isolate has run since: the watchdog wrote it.
    final event = jsonDecode(files().single.readAsStringSync()) as Map;
    expect(event['exception'], containsPair('type', 'AppHang'));
    expect(event['exception'], containsPair('message', 'App not responding on /flyover'));
    expect(event['fingerprint_hint'], 'AppHang on /flyover');
    expect((event['breadcrumbs'] as List).last['message'], 'push /flyover');
    expect(event['context']['custom']['hang']['at_least_ms'], inInclusiveRange(800, 1600));

    await _wait(300);
    expect(recovered, 1);
    await client.flush();
    expect(sent.events, hasLength(1));
    expect(files(), isEmpty);
  });

  test('a responsive app, and a short stall, report nothing', () async {
    _hang(150);
    await _wait(800);
    expect(files(), isEmpty);
    expect(recovered, 0);
  });

  test('not watched in the background, watched again after', () async {
    dog.pause();
    await _wait(50);
    _hang(900);
    expect(files(), isEmpty);

    dog.resume();
    await _wait(200);
    _hang(900);
    expect(files(), hasLength(1));
  });

  test('a breadcrumb that cannot cross isolates does not look like a hang', () async {
    client.breadcrumb('user', 'odd', data: {'port': stdout});
    await _wait(900);
    expect(files(), isEmpty);
  });
}
