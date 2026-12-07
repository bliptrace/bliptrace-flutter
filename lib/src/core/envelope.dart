import 'dart:math';

import 'package:stack_trace/stack_trace.dart';

const sdkName = 'bliptrace-flutter';
const sdkVersion = '1.1.0';
const levels = ['debug', 'info', 'warning', 'error', 'fatal'];

final _rng = Random.secure();

/// RFC 4122 v4 UUID, lower-case (the server requires canonical form).
String uuid4() {
  final b = List<int>.generate(16, (_) => _rng.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
      '${h.substring(16, 20)}-${h.substring(20)}';
}

/// UTC, millisecond precision, `Z` suffix.
String timestamp([DateTime? t]) {
  final s = (t ?? DateTime.now()).toUtc().toIso8601String(); // may carry micros
  final dot = s.indexOf('.');
  return dot < 0 ? '${s.substring(0, s.length - 1)}.000Z' : '${s.substring(0, dot + 4)}Z';
}

/// Frames for the envelope, innermost first (same order as the other SDKs).
List<Map<String, Object>> parseFrames(StackTrace? stack, Set<String> inAppPackages, int max) {
  if (stack == null) return [];
  final Trace trace;
  try {
    trace = Trace.from(stack); // VM, Flutter and browser formats
  } catch (_) {
    return [];
  }
  final out = <Map<String, Object>>[];
  for (final f in trace.frames) {
    if (out.length >= max) break;
    if (f is UnparsedFrame) continue;
    final pkg = f.package;
    out.add({
      'file': f.uri.scheme == 'package' ? 'package:${f.uri.path}' : f.library,
      if (f.line != null) 'line': f.line!,
      'function': f.member ?? '<fn>',
      'in_app': pkg != null && inAppPackages.contains(pkg),
    });
  }
  return out;
}

/// Replaces values whose key (any depth, case-insensitive) is in [keys].
Object? scrub(Object? value, Set<String> keys) {
  if (value is Map) {
    return <String, Object?>{
      for (final e in value.entries)
        '${e.key}': keys.contains('${e.key}'.toLowerCase()) ? '[REDACTED]' : scrub(e.value, keys),
    };
  }
  if (value is List) return value.map((v) => scrub(v, keys)).toList();
  return value;
}

String truncate(String s, int max) => s.length <= max ? s : '${s.substring(0, max)}…';
