import 'package:bliptrace_flutter/bliptrace_flutter.dart';
import 'package:flutter/material.dart';

// flutter run --dart-define=BLIPTRACE_KEY=blip_xxx
Future<void> main() async {
  await Bliptrace.init(
    BliptraceOptions(
      key: const String.fromEnvironment('BLIPTRACE_KEY'),
      environment: 'local',
      release: 'example@1.0.0',
    ),
    appRunner: () => runApp(const ExampleApp()),
  );
}

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        navigatorObservers: [BliptraceNavigatorObserver()],
        home: Scaffold(
          appBar: AppBar(title: const Text('Bliptrace example')),
          body: Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              ElevatedButton(
                onPressed: () => throw StateError('Tapped the crash button'),
                child: const Text('Throw (sync)'),
              ),
              ElevatedButton(
                onPressed: () async {
                  await Future<void>.delayed(const Duration(milliseconds: 10));
                  throw const FormatException('Async failure');
                },
                child: const Text('Throw (async)'),
              ),
              ElevatedButton(
                onPressed: () async {
                  try {
                    int.parse('not a number');
                  } catch (e, st) {
                    await Bliptrace.captureException(e, stackTrace: st);
                  }
                },
                child: const Text('Capture manually'),
              ),
            ]),
          ),
        ),
      );
}
