import 'dart:convert';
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

  group('Instagram-antwoorden', () {
    test('berichtcode uit een link', () {
      expect(Downloader.instagramCode(
          Uri.parse('https://www.instagram.com/reel/C1aBc_-9/?igsh=x')), 'C1aBc_-9');
      expect(Downloader.instagramCode(Uri.parse('https://instagram.com/p/XYZ123/')),
          'XYZ123');
    });

    test('GraphQL: carrousel met foto\'s en een video, in volgorde', () {
      final links = Downloader.parseInstagramJson({
        'data': {
          'xdt_shortcode_media': {
            '__typename': 'XDTGraphSidecar',
            'display_url': 'https://cdn/omslag.jpg',
            'edge_sidecar_to_children': {
              'edges': [
                {'node': {'is_video': false, 'display_url': 'https://cdn/1.jpg'}},
                {
                  'node': {
                    'is_video': true,
                    'display_url': 'https://cdn/2-poster.jpg',
                    'video_url': 'https://cdn/2.mp4'
                  }
                },
                {'node': {'is_video': false, 'display_url': 'https://cdn/3.jpg'}},
              ]
            }
          }
        }
      });
      expect(links.map((l) => '${l.kind} ${l.url}'), [
        'foto https://cdn/1.jpg',
        'video https://cdn/2.mp4',
        'foto https://cdn/3.jpg',
      ]);
    });

    test('GraphQL: losse video (niet de voorvertoning)', () {
      final links = Downloader.parseInstagramJson({
        'data': {
          'xdt_shortcode_media': {
            'is_video': true,
            'display_url': 'https://cdn/poster.jpg',
            'video_url': 'https://cdn/film.mp4',
          }
        }
      });
      expect(links.single.url.toString(), 'https://cdn/film.mp4');
      expect(links.single.kind, 'video');
    });

    test('__a=1: carousel_media met grootste versie', () {
      final links = Downloader.parseInstagramJson({
        'items': [
          {
            'carousel_media': [
              {
                'image_versions2': {
                  'candidates': [
                    {'width': 320, 'url': 'https://cdn/klein.jpg'},
                    {'width': 1080, 'url': 'https://cdn/groot.jpg'},
                  ]
                }
              },
              {
                'video_versions': [
                  {'width': 720, 'url': 'https://cdn/v720.mp4'},
                  {'width': 1080, 'url': 'https://cdn/v1080.mp4'},
                ]
              },
            ]
          }
        ]
      });
      expect(links.map((l) => l.url.toString()),
          ['https://cdn/groot.jpg', 'https://cdn/v1080.mp4']);
    });

    test('embed-pagina: dubbel ge-escapete contextJSON met carrousel', () {
      // Zoals in de embed-pagina: JSON als tekst in een JSON-veld in een script.
      final inner = jsonEncode({
        'gql_data': {
          'shortcode_media': {
            'edge_sidecar_to_children': {
              'edges': [
                {'node': {'is_video': false, 'display_url': 'https://cdn/a.jpg'}},
                {'node': {'is_video': true, 'video_url': 'https://cdn/b.mp4'}},
              ]
            }
          }
        }
      });
      final html = '<script>s.handle({"contextJSON":${jsonEncode(inner)}});</script>';
      expect(Downloader.parseInstagramEmbed(html).map((l) => l.url.toString()),
          ['https://cdn/a.jpg', 'https://cdn/b.mp4']);
    });

    test('embed-pagina: losse ge-escapete video_url', () {
      const html = r'..\"video_url\":\"https:\\/\\/cdn\\/c.mp4?x=1\\u0026y=2\"..';
      expect(Downloader.parseInstagramEmbed(html).single.url.toString(),
          'https://cdn/c.mp4?x=1&y=2');
    });

    test('pagina (nieuw formaat): alleen het bericht zelf, grootste versies', () {
      final data = {
        'require': [
          [
            'ScheduledServerJS',
            {
              'xdt_api__v1__media__shortcode__web_info': {
                'items': [
                  {
                    'code': 'DhDr7tNIlmk',
                    'video_versions': [
                      {'width': 480, 'url': 'https://cdn/klein.mp4'},
                      {'width': 1080, 'url': 'https://cdn/reel.mp4'},
                    ],
                    'image_versions2': {
                      'candidates': [
                        {'width': 1080, 'url': 'https://cdn/poster.jpg'}
                      ]
                    },
                  }
                ]
              },
              // Gerelateerd bericht op dezelfde pagina: niet meenemen.
              'related': {
                'code': 'ANDERS123',
                'image_versions2': {
                  'candidates': [
                    {'width': 640, 'url': 'https://cdn/ander.jpg'}
                  ]
                }
              },
            }
          ]
        ]
      };
      final html = '<html><script type="application/json" data-sjs>'
          '${jsonEncode(data)}</script></html>';
      final links = Downloader.parseInstagramScripts(html, 'DhDr7tNIlmk');
      expect(links.map((l) => '${l.kind} ${l.url}'), ['video https://cdn/reel.mp4']);
      expect(Downloader.instagramHints(html, 'DhDr7tNIlmk'),
          contains('video_versions 1'));
    });

    test('pagina (nieuw formaat): carrousel', () {
      final data = {
        'items': [
          {
            'code': 'CARRO1',
            'carousel_media': [
              {
                'image_versions2': {
                  'candidates': [{'width': 1440, 'url': 'https://cdn/1.jpg'}]
                }
              },
              {
                'video_versions': [{'width': 720, 'url': 'https://cdn/2.mp4'}]
              },
            ]
          }
        ]
      };
      final html = '<script type="application/json">${jsonEncode(data)}</script>';
      expect(
          Downloader.parseInstagramScripts(html, 'CARRO1').map((l) => l.url.toString()),
          ['https://cdn/1.jpg', 'https://cdn/2.mp4']);
    });

    test('berichtcode ↔ mediumnummer (voor de ingelogde route)', () {
      for (final code in ['DhDr7tNIlmk', 'C1aBc_-9xYz', 'B']) {
        final id = Downloader.instagramMediaId(code);
        expect(BigInt.tryParse(id), isNotNull);
        expect(Downloader.instagramCodeFromId(id), code);
      }
      // Lange (privé) codes: alleen de eerste 11 tekens tellen.
      expect(Downloader.instagramMediaId('DhDr7tNIlmkABCDEFG'),
          Downloader.instagramMediaId('DhDr7tNIlmk'));
      final js = Downloader.instagramBrowserScript('DhDr7tNIlmk');
      expect(js, contains('/api/v1/media/${Downloader.instagramMediaId('DhDr7tNIlmk')}/info/'));
      expect(js, contains("credentials: 'include'"));
    });

    test('leeg of onbekend antwoord: niets', () {
      expect(Downloader.parseInstagramJson({'status': 'fail'}), isEmpty);
      expect(Downloader.parseInstagramJson(null), isEmpty);
    });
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
