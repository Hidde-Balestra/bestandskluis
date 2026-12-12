import 'dart:io';
import 'dart:typed_data';

import 'package:bestandskluis/crypto/vault_crypto.dart';
import 'package:bestandskluis/crypto/vault_manager.dart';
import 'package:bestandskluis/services/downloader.dart';
import 'package:bestandskluis/services/memory_files.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory tmp;
  late HttpServer server;
  late Uri base;
  final video = Uint8List.fromList(List.generate(300000, (i) => i % 199));
  final photo = Uint8List.fromList(List.generate(5000, (i) => i % 7));

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tmp = await Directory.systemTemp.createTemp('dl');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = Uri.parse('http://127.0.0.1:${server.port}');
    server.listen((req) async {
      final r = req.response;
      switch (req.uri.path) {
        case '/film.mp4':
          r.headers.contentType = ContentType('video', 'mp4');
          r.add(video);
        case '/kopie.mp4':
          r.headers.contentType = ContentType('video', 'mp4');
          r.add(video);
        case '/foto':
          r.headers.contentType = ContentType('image', 'jpeg');
          r.add(photo);
        case '/pagina':
          r.headers.contentType = ContentType.html;
          r.write('<html><head>'
              '<meta property="og:image" content="/foto">'
              '<meta content="$base/film.mp4" property="og:video:secure_url">'
              '</head></html>');
        case '/p/ABC/':
          // Zoals Instagram zonder inloggen: geen media in de pagina zelf.
          r.headers.contentType = ContentType.html;
          r.write('<html><body>Log in</body></html>');
        case '/p/ABC/embed/captioned/':
          r.headers.contentType = ContentType.html;
          r.write(r'<script>{"video_url":"http:\/\/127.0.0.1:'
              '${server.port}'
              r'\/film.mp4?x=1&y=2"}</script>');
        case '/leeg':
          r.headers.contentType = ContentType.html;
          r.write('<html></html>');
        default:
          r.statusCode = 404;
      }
      await r.close();
    });
  });
  tearDown(() async {
    await server.close(force: true);
    await tmp.delete(recursive: true);
  });

  test('link in gedeelde tekst en normaliseren', () {
    expect(Downloader.findUrl('Bekijk dit https://www.instagram.com/reel/X1/?igsh=abc nu')
        .toString(), 'https://www.instagram.com/reel/X1/?igsh=abc');
    expect(
        Downloader.normalize(Uri.parse('https://www.instagram.com/reel/X1/?igsh=abc')),
        Downloader.normalize(Uri.parse('https://instagram.com/reel/X1')));
  });

  test('webpagina: video gaat voor de voorvertoningsfoto', () async {
    final d = Downloader();
    addTearDown(d.close);
    final links = await d.resolve(base.resolve('/pagina'));
    expect(links.map((l) => l.kind), ['video']);
    expect(links.single.url.path, '/film.mp4');
    expect((await d.resolve(base.resolve('/film.mp4'))).single.kind, 'video');
    await expectLater(d.resolve(base.resolve('/leeg')), throwsStateError);
  });

  test('Instagram-achtig: valt terug op de embed-pagina', () async {
    final d = Downloader();
    addTearDown(d.close);
    // De host is geen instagram.com, dus test de parser direct.
    final links = Downloader.parseHtml(
        r'{"video_url":"https:\/\/cdn.example\/v.mp4?a=1&b=2"}',
        Uri.parse('https://www.instagram.com/p/ABC/embed/captioned/'));
    expect(links.single.url.toString(), 'https://cdn.example/v.mp4?a=1&b=2');
  });

  test('downloaden, versleuteld naar een kluis, en dubbel herkennen', () async {
    final vm = VaultManager(iterations: 1000);
    final vault = Directory(p.join(tmp.path, 'kluis'))..createSync();
    await vm.create(vault.path, 'pw', encryptNames: true);
    final key = vm.keyFor(vault.path)!;
    final d = Downloader();
    addTearDown(d.close);

    final page = base.resolve('/pagina');
    expect(await Downloader.seenLink(page), isNull);
    final link = (await d.resolve(page)).single;
    final r = await d.download(link, vault.path, key: key, page: page);
    expect(r.duplicate, isFalse);
    expect(r.name, 'film.mp4');
    expect(r.file!.path, endsWith(VaultCrypto.nameExtension));
    expect(await MemoryFiles.readBytes(r.file!, key), video);
    // Nooit een onversleutelde kopie.
    expect(vault.listSync().any((e) => e.path.endsWith('.mp4')), isFalse);
    expect(await Downloader.seenLink(page), isNotNull);

    // Dezelfde inhoud via een andere link: herkend als dubbel, niet opgeslagen.
    final again = await d.download(
        MediaLink(base.resolve('/kopie.mp4'), kind: 'video'), vault.path,
        key: key);
    expect(again.duplicate, isTrue);
    expect(vault.listSync().whereType<File>()
        .where((f) => !p.basename(f.path).startsWith('.')).length, 1);

    // Gewone map: leesbaar bestand.
    final plainDir = Directory(p.join(tmp.path, 'Download'))..createSync();
    final f = await d.download(
        MediaLink(base.resolve('/foto'), kind: 'foto'), plainDir.path);
    expect(p.extension(f.file!.path), '.jpg');
    expect(f.file!.readAsBytesSync(), photo);
  });
}
