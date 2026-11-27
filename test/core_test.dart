import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:bliptrace_flutter/src/core/client.dart';
import 'package:bliptrace_flutter/src/core/envelope.dart';
import 'package:bliptrace_flutter/src/core/queue.dart';
import 'package:bliptrace_flutter/src/core/transport.dart';
import 'package:bliptrace_flutter/src/options.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeTransport implements Transport {
  FakeTransport(this.statuses);
  final List<int?> statuses; // one per call; last repeats
  final sent = <Map<String, Object?>>[];
  Uri? uri;
  String? key;

  @override
  Future<int?> send(Uri uri, String key, Map<String, Object?> envelope) async {
    this.uri = uri;
    this.key = key;
    sent.add(envelope);
    return statuses.length > 1 ? statuses.removeAt(0) : statuses.first;
  }
}

const vmTrace = '''
#0      CartService.checkout (package:shop_app/services/cart.dart:42:7)
#1      _CheckoutPageState.build.<anonymous closure> (package:shop_app/pages/checkout.dart:88:21)
#2      _InkResponseState.handleTap (package:flutter/src/material/ink_well.dart:1170:21)
<asynchronous suspension>
#3      main (file:///Users/dev/shop_app/lib/main.dart:10:3)
''';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('bliptrace_test'));
  tearDown(() => tmp.deleteSync(recursive: true));

  BliptraceClient client(FakeTransport t, {BliptraceOptions? o, Random? random}) => BliptraceClient(
        o ?? BliptraceOptions(key: 'blip_test', release: 'shop@1.0.0'),
        queue: DiskQueue(Directory('${tmp.path}/q'), maxFiles: 3, maxAge: const Duration(days: 7)),
        transport: t,
        random: random,
      )..inAppPackages.add('shop_app');

  group('envelope helpers', () {
    test('uuid4 is canonical v4 and unique', () {
      final re = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');
      final ids = List.generate(500, (_) => uuid4());
      expect(ids.every(re.hasMatch), isTrue);
      expect(ids.toSet().length, 500);
    });

    test('timestamp is UTC with millisecond precision', () {
      expect(timestamp(DateTime.utc(2026, 11, 27, 1, 2, 3, 456, 789)), '2026-11-27T01:02:03.456Z');
      expect(timestamp(DateTime.utc(2026, 11, 27)), '2026-11-27T00:00:00.000Z');
    });

    test('parseFrames maps a VM trace, marks in_app, skips async gaps', () {
      final f = parseFrames(StackTrace.fromString(vmTrace), {'shop_app'}, 30);
      expect(f, hasLength(4));
      expect(f[0], {'file': 'package:shop_app/services/cart.dart', 'line': 42, 'function': 'CartService.checkout', 'in_app': true});
      expect(f[1]['function'], '_CheckoutPageState.build.<fn>');
      expect(f[2]['in_app'], isFalse); // package:flutter
      expect(f[3]['in_app'], isFalse); // file: URI has no package
    });

    test('parseFrames respects maxFrames and tolerates null/garbage', () {
      expect(parseFrames(StackTrace.fromString(vmTrace), {}, 2), hasLength(2));
      expect(parseFrames(null, {}, 30), isEmpty);
      expect(parseFrames(StackTrace.fromString('not a trace'), {}, 30), isEmpty);
    });

    test('scrub redacts keys at any depth, case-insensitively', () {
      final out = scrub({
        'Password': 'x',
        'nested': {'token': 'y', 'ok': 1},
        'list': [{'Authorization': 'Bearer z'}],
      }, {'password', 'token', 'authorization'});
      expect(out, {
        'Password': '[REDACTED]',
        'nested': {'token': '[REDACTED]', 'ok': 1},
        'list': [{'Authorization': '[REDACTED]'}],
      });
    });

    test('ingestUri appends /v1/ingest once', () {
      expect(BliptraceOptions(key: 'k').ingestUri.toString(), 'https://ingest.bliptrace.com/v1/ingest');
      expect(BliptraceOptions(key: 'k', endpoint: 'http://localhost:8080/').ingestUri.toString(), 'http://localhost:8080/v1/ingest');
      expect(BliptraceOptions(key: 'k', endpoint: 'https://x.test/v1/ingest').ingestUri.toString(), 'https://x.test/v1/ingest');
    });
  });

  group('client', () {
    test('builds a contract-shaped envelope with context, breadcrumbs and no project', () {
      final c = client(FakeTransport([202]))
        ..userId = 'u-1'
        ..tags['platform'] = 'android'
        ..custom['device'] = {'model': 'Pixel 9'}
        ..breadcrumb('navigation', 'push /checkout', category: 'navigation', data: {'token': 'secret'});
      final e = c.build('StateError', 'Bad state: x', StackTrace.fromString(vmTrace), 'error', null);

      expect(e['schema_version'], '1.0');
      expect(e['runtime'], containsPair('name', 'dart'));
      expect(e['sdk'], {'name': 'bliptrace-flutter', 'version': sdkVersion});
      expect(e['release'], 'shop@1.0.0');
      expect(e.containsKey('project'), isFalse);
      expect((e['context'] as Map)['user'], {'id': 'u-1'});
      final crumbs = e['breadcrumbs'] as List;
      expect(crumbs.single['type'], 'navigation');
      expect((crumbs.single['data'] as Map)['token'], '[REDACTED]');
      expect((e['exception'] as Map)['type'], 'StateError');
    });

    test('release falls back to defaultRelease only when options.release is unset', () {
      final c = client(FakeTransport([202]), o: BliptraceOptions(key: 'k'))..defaultRelease = 'my.app@1.2.8+13';
      expect(c.build('E', 'm', null, 'error', null)['release'], 'my.app@1.2.8+13');
      final pinned = client(FakeTransport([202]))..defaultRelease = 'ignored';
      expect(pinned.build('E', 'm', null, 'error', null)['release'], 'shop@1.0.0');
    });

    test('breadcrumbs are a bounded ring buffer', () {
      final c = client(FakeTransport([202]), o: BliptraceOptions(key: 'k', maxBreadcrumbs: 2));
      for (var i = 0; i < 5; i++) {
        c.breadcrumb('user', 'b$i');
      }
      final crumbs = c.build('E', 'm', null, 'error', null)['breadcrumbs'] as List;
      expect(crumbs.map((b) => b['message']), ['b3', 'b4']);
    });

    test('message is truncated to maxMessage', () {
      final c = client(FakeTransport([202]), o: BliptraceOptions(key: 'k', maxMessage: 5));
      expect((c.build('E', 'abcdefgh', null, 'error', null)['exception'] as Map)['message'], 'abcde…');
    });

    test('capture posts to the ingest URL with the key and empties the queue', () async {
      final t = FakeTransport([202]);
      final c = client(t);
      final id = await c.captureException(StateError('boom'), StackTrace.current);
      await c.flush();
      expect(t.sent.single['event_id'], id);
      expect(t.key, 'blip_test');
      expect(t.uri.toString(), 'https://ingest.bliptrace.com/v1/ingest');
      expect(await c.queue.pending(), isEmpty);
    });

    test('disabled, empty key and ignored errors are dropped', () async {
      final t = FakeTransport([202]);
      expect(await client(t, o: BliptraceOptions(key: 'k', enabled: false)).captureException(Exception('x'), null), isNull);
      expect(await client(t, o: BliptraceOptions(key: '')).captureException(Exception('x'), null), isNull);
      expect(await client(t, o: BliptraceOptions(key: 'k', ignoreErrors: ['StateError'])).captureException(StateError('x'), null), isNull);
      expect(t.sent, isEmpty);
    });

    test('sampling drops info but never error or fatal', () async {
      final t = FakeTransport([202]);
      final c = client(t, o: BliptraceOptions(key: 'k', sampleRate: 0), random: Random(1));
      expect(await c.captureMessage('hello'), isNull);
      expect(await c.captureException(StateError('x'), null), isNotNull);
      expect(await c.captureException(StateError('y'), null, level: 'fatal'), isNotNull);
    });
  });

  group('offline queue', () {
    test('offline keeps the file; replay later reuses the same event_id', () async {
      final t = FakeTransport([null]);
      final c = client(t);
      final id = await c.captureException(StateError('offline'), null);
      await c.flush();
      expect(await c.queue.pending(), hasLength(1));

      t.statuses
        ..clear()
        ..add(202);
      await c.flush();
      expect(await c.queue.pending(), isEmpty);
      expect(t.sent.map((e) => e['event_id']).toSet(), {id});
    });

    test('400 and 413 are dropped; 429 and 5xx stop the flush and keep the rest', () async {
      for (final (status, kept) in [(400, 0), (413, 0), (429, 2), (503, 2), (202, 0)]) {
        final dir = Directory('${tmp.path}/q');
        if (dir.existsSync()) dir.deleteSync(recursive: true);
        final t = FakeTransport([null]);
        final c = client(t);
        await c.captureException(StateError('a'), null);
        await c.captureException(StateError('b'), null);
        await c.flush();
        t.statuses
          ..clear()
          ..add(status);
        await c.flush();
        expect(await c.queue.pending(), hasLength(kept), reason: 'status $status');
      }
    });

    test('queue is capped at maxFiles, oldest dropped', () async {
      final c = client(FakeTransport([null]));
      for (var i = 0; i < 5; i++) {
        await c.captureException(StateError('e$i'), null);
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final left = await c.queue.pending();
      expect(left, hasLength(3));
      final messages = [for (final f in left) ((jsonDecode(f.readAsStringSync()) as Map)['exception'] as Map)['message']];
      expect(messages, ['Bad state: e2', 'Bad state: e3', 'Bad state: e4']);
    });

    test('corrupt files are removed, not retried', () async {
      final dir = Directory('${tmp.path}/q')..createSync(recursive: true);
      File('${dir.path}/broken.json').writeAsStringSync('{not json');
      final t = FakeTransport([202]);
      await client(t).flush();
      expect(t.sent, isEmpty);
      expect(dir.listSync(), isEmpty);
    });

    test('writes the envelope as JSON a contract validator can read', () async {
      final c = client(FakeTransport([null]));
      await c.captureException(StateError('x'), StackTrace.fromString(vmTrace));
      final out = Platform.environment['BLIPTRACE_ENVELOPE_OUT'];
      if (out != null) File(out).writeAsStringSync((await c.queue.pending()).single.readAsStringSync());
    });
  });
}
