import 'dart:convert';
import 'dart:io';

/// Disk queue: one JSON file per envelope, named `<micros>-<event_id>.json` so a
/// name sort is oldest first. The file is written
/// before any send, so a crash or no signal never loses the event; a replay reuses
/// the same `event_id` and the server drops the duplicate.
class DiskQueue {
  DiskQueue(this.dir, {required this.maxFiles, required this.maxAge});

  final Directory dir;
  final int maxFiles;
  final Duration maxAge;

  Future<void> put(Map<String, Object?> envelope) async {
    await dir.create(recursive: true);
    final id = envelope['event_id'] as String;
    final name = '${DateTime.now().microsecondsSinceEpoch.toString().padLeft(17, '0')}-$id';
    final tmp = File('${dir.path}/$name.tmp');
    await tmp.writeAsString(jsonEncode(envelope), flush: true);
    await tmp.rename('${dir.path}/$name.json'); // atomic: no half-written files
    await _evict();
  }

  /// Oldest first.
  Future<List<File>> pending() async {
    if (!await dir.exists()) return [];
    final files = await dir.list().where((e) => e is File && e.path.endsWith('.json')).cast<File>().toList();
    files.sort((a, b) => a.path.compareTo(b.path));
    return files;
  }

  Future<Map<String, Object?>?> read(File f) async {
    try {
      return (jsonDecode(await f.readAsString()) as Map).cast<String, Object?>();
    } catch (_) {
      await remove(f); // corrupt: never retry
      return null;
    }
  }

  Future<void> remove(File f) async {
    try {
      await f.delete();
    } catch (_) {}
  }

  Future<void> _evict() async {
    final files = await pending();
    final cutoff = DateTime.now().subtract(maxAge);
    var count = files.length;
    for (final f in files) {
      DateTime? m;
      try {
        m = await f.lastModified();
      } catch (_) {}
      if (count > maxFiles || (m != null && m.isBefore(cutoff))) {
        await remove(f);
        count--;
      }
    }
  }
}
