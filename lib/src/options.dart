/// Configuration for [Bliptrace.init]. Names match the other Bliptrace SDKs.
class BliptraceOptions {
  BliptraceOptions({
    required this.key,
    this.endpoint = defaultEndpoint,
    this.environment = 'production',
    this.release,
    this.enabled = true,
    double sampleRate = 1.0,
    this.maxFrames = 30,
    this.maxMessage = 2000,
    this.maxBreadcrumbs = 50,
    this.maxQueued = 100,
    this.maxQueueAge = const Duration(days: 7),
    this.retryInterval = const Duration(seconds: 60),
    this.timeout = const Duration(seconds: 5),
    List<String>? scrubKeys,
    this.ignoreErrors = const [],
    this.inAppPackages = const [],
    this.hangThreshold = const Duration(seconds: 3),
  })  : sampleRate = sampleRate.clamp(0.0, 1.0).toDouble(),
        scrubKeys = scrubKeys ?? defaultScrubKeys;

  static const defaultEndpoint = 'https://ingest.bliptrace.com';

  /// Sent by default: a mobile payload leaves the device before the server scrub runs.
  static const defaultScrubKeys = [
    'password', 'passwd', 'secret', 'token', 'access_token', 'refresh_token',
    'authorization', 'api_key', 'apikey', 'cookie', 'card_number', 'cvv', 'pin',
  ];

  /// Ingest key (per project). Ships inside the app binary — use one key per mobile app.
  final String key;

  /// Ingest base URL; the SDK posts to `{endpoint}/v1/ingest`.
  final String endpoint;
  final String environment;
  final String? release;
  final bool enabled;

  /// 0..1. Applies to `info`/`debug`/`warning` only; `error` and `fatal` are always kept.
  final double sampleRate;
  final int maxFrames;
  final int maxMessage;
  final int maxBreadcrumbs;
  final int maxQueued;
  final Duration maxQueueAge;
  final Duration retryInterval;
  final Duration timeout;
  final List<String> scrubKeys;

  /// Errors whose `runtimeType` name is in this list are dropped.
  final List<String> ignoreErrors;

  /// Packages whose frames count as in-app. Empty = the package that calls [Bliptrace.init].
  final List<String> inAppPackages;

  /// The UI not answering for this long is reported as an `AppHang`. Null = off.
  /// Off in debug builds, where a breakpoint looks like a hang.
  final Duration? hangThreshold;

  Uri get ingestUri {
    final base = endpoint.replaceAll(RegExp(r'/+$'), '');
    return Uri.parse(base.endsWith('/v1/ingest') ? base : '$base/v1/ingest');
  }
}
