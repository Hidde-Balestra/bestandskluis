import 'dart:io';
import 'dart:typed_data';

import 'package:bestandskluis/crypto/vault_crypto.dart';
import 'package:bestandskluis/services/thumb_disk_cache.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late ThumbDiskCache cache;
  late File video;
  final keyA = SecretKey(VaultCrypto.randomBytes(32));
  final keyB = SecretKey(VaultCrypto.randomBytes(32));
  final jpeg = Uint8List.fromList([0xFF, 0xD8, ...List.filled(500, 7), 0xFF, 0xD9]);

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('thumbs');
    cache = ThumbDiskCache(Directory(p.join(tmp.path, 'miniaturen')));
    video = File(p.join(tmp.path, 'vakantie.mp4.bkv'))..writeAsBytesSync([1, 2, 3]);
  });
  tearDown(() async => tmp.delete(recursive: true));

  test('versleuteld bewaard, alleen met de juiste sleutel leesbaar', () async {
    await cache.put(video, keyA, 256, jpeg, durationMs: 83000);
    final hit = await cache.get(video, keyA, 256);
    expect(hit!.image, jpeg);
    expect(hit.durationMs, 83000);

    // Op schijf: geen JPEG en geen naam van het bestand.
    final files = cache.dir.listSync().whereType<File>().toList();
    expect(files, hasLength(1));
    expect(p.basename(files.single.path), isNot(contains('vakantie')));
    final raw = files.single.readAsBytesSync();
    expect(raw.take(2), isNot([0xFF, 0xD8]));
    expect(String.fromCharCodes(raw.take(4)), 'BKV1');

    // Andere kluissleutel: niets (ook de naam klopt dan niet).
    expect(await cache.get(video, keyB, 256), isNull);
  });

  test('gewijzigd bestand of andere maat: opnieuw maken', () async {
    await cache.put(video, keyA, 256, jpeg);
    expect(await cache.get(video, keyA, 512), isNull);
    video.writeAsBytesSync([9, 9, 9, 9]);
    await video.setLastModified(DateTime.now().add(const Duration(seconds: 5)));
    expect(await cache.get(video, keyA, 256), isNull);
  });

  test('maten worden afgerond en de cache wordt begrensd', () async {
    expect(ThumbDiskCache.bucket(100), 128);
    expect(ThumbDiskCache.bucket(200), 256);
    expect(ThumbDiskCache.bucket(900), 512);
    for (var i = 0; i < 5; i++) {
      final f = File(p.join(tmp.path, 'v$i.mp4.bkv'))..writeAsBytesSync([i]);
      await cache.put(f, keyA, 256, jpeg);
    }
    final one = cache.dir.listSync().whereType<File>().first.lengthSync();
    final removed = await cache.prune(limit: one * 2);
    expect(removed, 3);
    expect(cache.dir.listSync(), hasLength(2));
  });
}
