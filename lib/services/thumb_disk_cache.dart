import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:path/path.dart' as p;

import 'memory_files.dart';

/// Miniaturen op schijf, versleuteld met de sleutel van de kluis.
///
/// - De inhoud is versleuteld (zelfde formaat als kluisbestanden): met een
///   vergrendelde kluis is een miniatuur onleesbaar.
/// - De bestandsnaam is een HMAC (met de kluissleutel) van pad, grootte,
///   wijzigingstijd en maat: zonder sleutel is niet te zien of te raden bij
///   welk bestand een miniatuur hoort.
/// - Staat in de privé-opslag van de app (niet in de kluis), dus niet in
///   back-ups of FTP-lijsten; de omvang wordt begrensd met [prune].
class ThumbDiskCache {
  ThumbDiskCache(this.dir);

  final Directory dir;

  /// Grootste totale omvang van de cache.
  static const maxBytes = 300 * 1024 * 1024;

  /// Maat afronden zodat lijst en raster vaker dezelfde miniatuur delen.
  static int bucket(int px) => px <= 128 ? 128 : (px <= 256 ? 256 : 512);

  Future<File> _file(File source, SecretKey key, int width) async {
    final st = await source.stat();
    final mac = const DartHmac(DartSha256()).calculateMacSync(
      utf8.encode(
          '${source.path}|${st.size}|${st.modified.millisecondsSinceEpoch}|$width'),
      secretKeyData: SecretKeyData(await key.extractBytes()),
      nonce: const [],
    );
    final name = mac.bytes
        .take(20)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    return File(p.join(dir.path, '$name.bkv'));
  }

  /// (beeld, duur in ms) of null als er niets (geldigs) in de cache staat.
  Future<({Uint8List image, int durationMs})?> get(
      File source, SecretKey key, int width) async {
    try {
      final f = await _file(source, key, width);
      if (!await f.exists()) return null;
      final b = await MemoryFiles.readBytes(f, key);
      if (b.length < 5) return null;
      final ms = ByteData.sublistView(b, 0, 4).getUint32(0);
      // Laatst gebruikt bijwerken (voor het opruimen).
      f.setLastModified(DateTime.now()).catchError((_) {});
      return (image: Uint8List.sublistView(b, 4), durationMs: ms);
    } catch (_) {
      return null; // beschadigd of andere sleutel
    }
  }

  Future<void> put(File source, SecretKey key, int width, List<int> image,
      {int durationMs = 0}) async {
    try {
      await dir.create(recursive: true);
      final f = await _file(source, key, width);
      final head = ByteData(4)..setUint32(0, durationMs.clamp(0, 0xFFFFFFFF));
      await MemoryFiles.writeBytes(
          f, [...head.buffer.asUint8List(), ...image], key);
    } catch (_) {
      // Cache is een hulpmiddel: fouten negeren.
    }
  }

  /// Oudste miniaturen weggooien tot de cache onder [limit] zit.
  Future<int> prune({int limit = maxBytes}) async {
    if (!await dir.exists()) return 0;
    final files = <(File, FileStat)>[];
    var total = 0;
    await for (final e in dir.list()) {
      if (e is! File) continue;
      final st = await e.stat();
      files.add((e, st));
      total += st.size;
    }
    if (total <= limit) return 0;
    files.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
    var removed = 0;
    for (final (f, st) in files) {
      if (total <= limit) break;
      try {
        await f.delete();
        total -= st.size;
        removed++;
      } catch (_) {}
    }
    return removed;
  }

  /// Alles wissen.
  Future<void> clear() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  }
}
