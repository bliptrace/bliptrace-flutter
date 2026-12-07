# bliptrace_flutter

Flutter SDK for [Bliptrace](https://bliptrace.com): it captures Dart and Flutter errors, keeps them on disk while the phone is offline, and sends them to the Bliptrace ingest API. Errors show up grouped in your Bliptrace dashboard with device, app version and the screens the user visited.

| Captures | How |
|---|---|
| Widget build, layout and paint errors | `FlutterError.onError` (your existing handler still runs) |
| Uncaught async errors | `PlatformDispatcher.instance.onError` |
| Zone errors | `runZonedGuarded`, when you pass `appRunner` |
| App hangs (UI not answering for 3 s) | a watchdog isolate; release and profile builds only |
| Anything you catch | `Bliptrace.captureException` |

Supports Android, iOS, macOS, Windows and Linux. Flutter web is not supported yet (`init` is a no-op there). Native crashes (Kotlin/Swift/NDK) are not captured.

## Install

```sh
flutter pub add bliptrace_flutter
```

## Set up

```dart
import 'package:bliptrace_flutter/bliptrace_flutter.dart';

Future<void> main() async {
  await Bliptrace.init(
    BliptraceOptions(
      key: const String.fromEnvironment('BLIPTRACE_KEY'),
      environment: 'production',
      release: 'my_app@1.4.0+42',
    ),
    appRunner: () => runApp(const MyApp()),
  );
}
```

```sh
flutter run --dart-define=BLIPTRACE_KEY=blip_xxx
```

Screen breadcrumbs:

```dart
MaterialApp(navigatorObservers: [BliptraceNavigatorObserver()], ...)
```

If your route names carry ids or tokens (`/invite/{code}`), pass `nameOf` so they stay on the device:

```dart
BliptraceNavigatorObserver(nameOf: (route) => myScreenName(route))
```

## App hangs

A frozen app throws nothing, so a second isolate watches the UI isolate. When it does not answer for `hangThreshold`, an `AppHang` event is written to disk straight away: closing the frozen app does not lose it. Events are grouped by the screen on top (from `BliptraceNavigatorObserver`) and carry the breadcrumbs and `hang.at_least_ms`. There is no stack trace: Dart cannot read a busy isolate's stack from outside. Nothing is watched while the app is in the background.

## Use

```dart
try {
  await checkout();
} catch (e, st) {
  await Bliptrace.captureException(e, stackTrace: st);
}

Bliptrace.breadcrumb('cart', 'Added SKU-123');
Bliptrace.setUser(id: user.uuid);   // only the id is sent; call setUser() on sign-out
Bliptrace.setTag('tenant', 'acme');
await Bliptrace.captureMessage('Payment retried', level: 'warning');
```

## Options

| Option | Default | Notes |
|---|---|---|
| `key` | required | Ingest key from your project. Empty = SDK off |
| `endpoint` | `https://ingest.bliptrace.com` | The SDK posts to `{endpoint}/v1/ingest` |
| `environment` | `production` | |
| `release` | `<package>@<version>+<build>` from the app | override, e.g. `my_app@1.4.0+42`; drives release health |
| `enabled` | `true` | |
| `sampleRate` | `1.0` | Applies to `debug`/`info`/`warning`; `error` and `fatal` are always sent |
| `maxFrames` / `maxMessage` | 30 / 2000 | Size caps |
| `maxBreadcrumbs` | 50 | Ring buffer |
| `maxQueued` / `maxQueueAge` | 100 / 7 days | Offline queue limits; oldest dropped first |
| `retryInterval` | 60 s | Queue retry while the app is open (also retried on resume and on next launch) |
| `scrubKeys` | password, token, authorization, cookie, … | Matching keys at any depth become `[REDACTED]` before leaving the device |
| `ignoreErrors` | `[]` | Error type names to drop, e.g. `['SocketException']` |
| `hangThreshold` | 3 s | Null turns hang reports off |
| `inAppPackages` | the package that calls `init` | Frames from these packages drive grouping |

## How sending works

Every event is written to a file in the app support directory **before** it is sent. If the phone is offline, the server is busy (`429`/`5xx`) or the app crashes, the file stays and is sent on the next attempt. Each event keeps its `event_id`, so a resend never creates a duplicate. The SDK never throws into your app.

## Security notes

- The ingest key ships inside your APK/IPA and can be extracted. Use **a separate ingest key per mobile app** so you can revoke it on its own. The ingest API rate-limits and samples on the server.
- Only the user id is sent. Personal data in breadcrumbs or tags is scrubbed by key on the device and scrubbed again on the server.
- Builds made with `--obfuscate` produce unreadable stack traces and group poorly. Until symbol upload exists, either skip `--obfuscate` or pass a `fingerprintHint` to `captureException`.

## Licence

MIT © Developers Hub Sdn Bhd
