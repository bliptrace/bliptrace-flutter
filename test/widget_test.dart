import 'dart:io';

import 'package:bliptrace_flutter/bliptrace_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class RecordingTransport implements Transport {
  final sent = <Map<String, Object?>>[];

  @override
  Future<int?> send(Uri uri, String key, Map<String, Object?> envelope) async {
    sent.add(envelope);
    return 202;
  }
}

class Boom extends StatelessWidget {
  const Boom({super.key});

  @override
  Widget build(BuildContext context) => throw StateError('widget exploded');
}

void main() {
  testWidgets('a widget build error is captured, sent, and Flutter still reports it', (tester) async {
    final t = RecordingTransport();
    final dir = Directory.systemTemp.createTempSync('bliptrace_widget');
    addTearDown(() {
      Bliptrace.close();
      dir.deleteSync(recursive: true);
    });

    await tester.runAsync(() => Bliptrace.init(
          BliptraceOptions(key: 'blip_test'),
          transport: t,
          queueDirectory: dir,
        ));
    Bliptrace.breadcrumb('test', 'about to build');

    await tester.pumpWidget(const MaterialApp(home: Boom()));
    expect(tester.takeException(), isA<StateError>()); // previous handler still ran

    // The capture's file IO is real; let it finish, then drain fake-async microtasks.
    for (var i = 0; i < 50 && t.sent.isEmpty; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await Bliptrace.flush();
      });
      await tester.pump();
    }

    final e = t.sent.single;
    expect((e['exception'] as Map)['type'], 'StateError');
    expect((e['exception'] as Map)['message'], contains('widget exploded'));
    expect((e['breadcrumbs'] as List).single['message'], 'about to build');
    expect(e['level'], 'error');
  });

  testWidgets('navigator observer records route changes', (tester) async {
    final t = RecordingTransport();
    final dir = Directory.systemTemp.createTempSync('bliptrace_nav');
    addTearDown(() {
      Bliptrace.close();
      dir.deleteSync(recursive: true);
    });
    await tester.runAsync(() => Bliptrace.init(BliptraceOptions(key: 'k'), transport: t, queueDirectory: dir));

    await tester.pumpWidget(MaterialApp(
      navigatorObservers: [BliptraceNavigatorObserver()],
      routes: {'/': (_) => const Text('home'), '/cart': (_) => const Text('cart')},
    ));
    tester.state<NavigatorState>(find.byType(Navigator)).pushNamed('/cart');
    await tester.pumpAndSettle();

    final crumbs = Bliptrace.client!.build('E', 'm', null, 'error', null)['breadcrumbs'] as List;
    expect(crumbs.map((c) => c['message']), containsAll(['push /', 'push /cart']));
    expect(crumbs.last['type'], 'navigation');
  });

  testWidgets('nameOf keeps tokens in route names off the wire', (tester) async {
    final dir = Directory.systemTemp.createTempSync('bliptrace_name');
    addTearDown(() {
      Bliptrace.close();
      dir.deleteSync(recursive: true);
    });
    await tester.runAsync(
        () => Bliptrace.init(BliptraceOptions(key: 'k'), transport: RecordingTransport(), queueDirectory: dir));

    await tester.pumpWidget(MaterialApp(
      navigatorObservers: [BliptraceNavigatorObserver(nameOf: (r) => '/${r.settings.name!.split('/')[1]}')],
      onGenerateRoute: (s) => MaterialPageRoute<void>(settings: s, builder: (_) => const Text('x')),
    ));
    tester.state<NavigatorState>(find.byType(Navigator)).pushNamed('/live/s3cret');
    await tester.pumpAndSettle();

    final event = Bliptrace.client!.hangTemplate();
    expect('$event', isNot(contains('s3cret')));
    expect((event['exception'] as Map)['message'], 'App not responding on /live');
  });

  test('init without a key is a no-op and capture returns null', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await Bliptrace.init(BliptraceOptions(key: ''));
    expect(Bliptrace.client, isNull);
    expect(await Bliptrace.captureException(StateError('x')), isNull);
  });
}
