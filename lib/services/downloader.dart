import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../crypto/vault_crypto.dart';
import '../crypto/vault_manager.dart';
import '../l10n/tr.dart';

/// Een downloadbaar bestand achter een link.
class MediaLink {
  MediaLink(this.url, {this.kind = 'bestand', this.name});
  final Uri url;

  /// 'video', 'foto' of 'bestand'.
  final String kind;
  final String? name;
}

/// Resultaat van een download.
class DownloadResult {
  DownloadResult(this.file, this.name, this.bytes, {this.duplicateOf});

  /// Opgeslagen bestand (null bij een dubbele download).
  final File? file;
  final String name;
  final int bytes;

  /// Bij een dubbele download: wanneer hetzelfde bestand eerder binnenkwam.
  final DateTime? duplicateOf;
  bool get duplicate => duplicateOf != null;
}

/// Downloadt foto's en video's van een link, ook van webpagina's zoals
/// openbare Instagram-berichten (via de metagegevens van de pagina).
///
/// Naar een kluis wordt tijdens het downloaden versleuteld: er komt geen
/// onversleutelde kopie op schijf. Dubbele downloads worden herkend aan de
/// link én aan de inhoud (SHA-256). De geschiedenis bewaart alleen hashes,
/// geen links of bestandsnamen.
class Downloader {
  Downloader({HttpClient? client}) : _http = client ?? HttpClient() {
    _http
      ..connectionTimeout = const Duration(seconds: 20)
      ..userAgent = _ua;
  }

  final HttpClient _http;
  static const _ua =
      'Mozilla/5.0 (Linux; Android 14; Mobile) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0 Mobile Safari/537.36';
  static const _historyKey = 'downloader.geschiedenis';
  static const _maxPage = 4 * 1024 * 1024;

  // --- Geschiedenis (alleen hashes) -----------------------------------------

  static String _sha(List<int> b) => const DartSha256()
      .hashSync(b)
      .bytes
      .map((x) => x.toRadixString(16).padLeft(2, '0'))
      .join();

  /// Link zonder volg- en trackinggegevens, zodat dezelfde post met een
  /// andere `?igsh=…` als dezelfde wordt herkend.
  static String normalize(Uri u) {
    final keep = Map.of(u.queryParameters)
      ..removeWhere((k, _) =>
          k.startsWith('utm_') || k == 'igsh' || k == 'igshid' || k == 'si' ||
          k == 'fbclid' || k == 'ref');
    var path = u.path;
    if (path.endsWith('/') && path.length > 1) {
      path = path.substring(0, path.length - 1);
    }
    return Uri(
            scheme: u.scheme,
            host: u.host.replaceFirst(RegExp(r'^(www|m)\.'), ''),
            path: path,
            queryParameters: keep.isEmpty ? null : keep)
        .toString();
  }

  static Future<Map<String, int>> _history() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_historyKey);
    if (raw == null) return {};
    return (jsonDecode(raw) as Map<String, dynamic>).map((k, v) => MapEntry(k, v as int));
  }

  static Future<void> _remember(List<String> hashes) async {
    final h = await _history();
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final x in hashes) {
      h[x] = now;
    }
    // Hooguit 5000 onthouden.
    if (h.length > 5000) {
      final sorted = h.entries.toList()..sort((a, b) => a.value.compareTo(b.value));
      for (final e in sorted.take(h.length - 5000)) {
        h.remove(e.key);
      }
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_historyKey, jsonEncode(h));
  }

  /// Wanneer deze link al eens is gedownload (of null).
  static Future<DateTime?> seenLink(Uri url) async {
    final t = (await _history())['l:${_sha(utf8.encode(normalize(url)))}'];
    return t == null ? null : DateTime.fromMillisecondsSinceEpoch(t);
  }

  static Future<void> clearHistory() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_historyKey);
  }

  // --- Link herkennen ---------------------------------------------------------

  /// Eerste http(s)-link in gedeelde tekst.
  static Uri? findUrl(String text) {
    final m = RegExp(r'https?://[^\s<>"]+').firstMatch(text);
    return m == null ? null : Uri.tryParse(m.group(0)!);
  }

  static bool _isMedia(String? contentType) {
    final c = (contentType ?? '').toLowerCase();
    return c.startsWith('video/') || c.startsWith('image/') || c.startsWith('audio/');
  }

  Future<HttpClientResponse> _get(Uri url) async {
    final req = await _http.getUrl(url);
    req.followRedirects = true;
    req.headers.set(HttpHeaders.acceptHeader, '*/*');
    return req.close();
  }

  /// Wat er achter [url] te downloaden valt: het bestand zelf, of de foto's
  /// en video's die een webpagina aankondigt.
  Future<List<MediaLink>> resolve(Uri url) async {
    final code = _isInstagramPost(url) ? instagramCode(url) : null;
    if (code != null) return _resolveInstagram(code);
    final res = await _get(url);
    if (res.statusCode == 429) {
      await res.drain<void>();
      throw StateError(tr('De website weigert tijdelijk (te veel verzoeken). Probeer het later opnieuw of via een ander netwerk.'));
    }
    if (res.statusCode >= 400) {
      await res.drain<void>();
      throw HttpException(tr('Server antwoordt {0}', [res.statusCode]), uri: url);
    }
    final type = res.headers.contentType?.mimeType;
    if (_isMedia(type) || !(type ?? '').contains('html')) {
      await res.drain<void>();
      return [MediaLink(url, kind: _kindOf(type))];
    }
    final html = await _readText(res);
    var found = parseHtml(html, url);
    // Instagram: de "embed"-pagina bevat de media vaak nog wel zonder inloggen.
    if (found.isEmpty && _isInstagramPost(url)) {
      final embed = url.replace(
          path: '${url.path.endsWith('/') ? url.path : '${url.path}/'}embed/captioned/',
          query: '');
      try {
        final r = await _get(embed);
        if (r.statusCode < 400) found = parseHtml(await _readText(r), embed);
      } catch (_) {}
    }
    if (found.isEmpty) {
      throw StateError(_isInstagramPost(url)
          ? tr('Geen foto of video gevonden. Werkt alleen met openbare berichten; Instagram vraagt voor privéaccounts om in te loggen.')
          : tr('Geen foto of video gevonden op deze pagina'));
    }
    return found;
  }

  static bool _isInstagramPost(Uri u) =>
      u.host.contains('instagram.com') &&
      RegExp(r'^/(p|reel|reels|tv)/').hasMatch(u.path);

  /// Berichtcode uit een Instagram-link (`/p/<code>/`, `/reel/<code>/`).
  static String? instagramCode(Uri u) => RegExp(r'^/(?:p|reel|reels|tv)/([A-Za-z0-9_-]+)')
      .firstMatch(u.path)
      ?.group(1);

  // Instagram's eigen website gebruikt deze waarden voor niet-ingelogde
  // bezoekers (zoals ook yt-dlp en instaloader doen). Kan bij een update van
  // Instagram veranderen.
  static const _igAppId = '936619743392459';
  static const _igDocId = '8845758582119845';
  static const _igLsd = 'AVqbxe3J_YA';

  /// Een verzoek met kop- en hoofdtekst; geeft (status, tekst).
  Future<(int, String)> _fetch(Uri url,
      {Map<String, String> headers = const {}, String? form}) async {
    final req = form == null ? await _http.getUrl(url) : await _http.postUrl(url);
    req.followRedirects = true;
    req.headers.set(HttpHeaders.acceptHeader, '*/*');
    req.headers.set(HttpHeaders.acceptLanguageHeader, 'nl-NL,nl;q=0.9,en;q=0.8');
    headers.forEach(req.headers.set);
    if (form != null) {
      req.headers.set(
          HttpHeaders.contentTypeHeader, 'application/x-www-form-urlencoded');
      req.write(form);
    }
    final res = await req.close();
    return (res.statusCode, await _readText(res));
  }

  static String _snippet(String s) {
    final t = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    return t.length > 90 ? '${t.substring(0, 90)}…' : t;
  }

  /// Openbaar Instagram-bericht: probeert een paar routes na elkaar en houdt
  /// per route bij wat Instagram antwoordde (voor de foutmelding).
  Future<List<MediaLink>> _resolveInstagram(String code) async {
    final trace = <String>[];
    var limited = false;
    final routes = <(String, Future<(int, String)> Function(), List<MediaLink> Function(String))>[
      (
        'embed',
        () => _fetch(Uri.parse('https://www.instagram.com/p/$code/embed/captioned/')),
        (t) {
          final fromScripts = parseInstagramScripts(t, code);
          if (fromScripts.isNotEmpty) return fromScripts;
          final fromJson = parseInstagramEmbed(t);
          return fromJson.isNotEmpty
              ? fromJson
              : parseHtml(t, Uri.parse('https://www.instagram.com/p/$code/'));
        }
      ),
      (
        'graphql',
        () => _fetch(Uri.parse('https://www.instagram.com/graphql/query'),
            headers: {
              'X-IG-App-ID': _igAppId,
              'X-FB-LSD': _igLsd,
              'X-ASBD-ID': '129477',
              'Sec-Fetch-Site': 'same-origin',
              'Origin': 'https://www.instagram.com',
              HttpHeaders.refererHeader: 'https://www.instagram.com/p/$code/',
            },
            form: Uri(queryParameters: {
              'variables': jsonEncode({
                'shortcode': code,
                'fetch_tagged_user_count': null,
                'hoisted_comment_id': null,
                'hoisted_reply_id': null,
              }),
              'doc_id': _igDocId,
              'lsd': _igLsd,
            }).query),
        (t) => parseInstagramJson(jsonDecode(t))
      ),
      (
        '__a=1',
        () => _fetch(Uri.parse('https://www.instagram.com/p/$code/?__a=1&__d=dis'),
            headers: {'X-IG-App-ID': _igAppId}),
        (t) => parseInstagramJson(jsonDecode(t))
      ),
      (
        'pagina',
        () => _fetch(Uri.parse('https://www.instagram.com/p/$code/')),
        (t) {
          final fromScripts = parseInstagramScripts(t, code);
          if (fromScripts.isNotEmpty) return fromScripts;
          final fromJson = parseInstagramEmbed(t);
          return fromJson.isNotEmpty
              ? fromJson
              : parseHtml(t, Uri.parse('https://www.instagram.com/p/$code/'));
        }
      ),
    ];
    for (final (name, fetch, parse) in routes) {
      try {
        final (status, text) = await fetch();
        if (status == 429) limited = true;
        if (status >= 400) {
          trace.add(tr('{0}: HTTP {1}', [name, status]));
          continue;
        }
        List<MediaLink> found;
        try {
          found = parse(text);
        } catch (e) {
          trace.add(tr('{0}: HTTP {1}, onleesbaar ({2})', [name, status, _snippet(text)]));
          continue;
        }
        if (found.isNotEmpty) return found;
        trace.add(tr('{0}: HTTP {1}, {2} tekens, geen media [{3}]', [name, status, text.length, instagramHints(text, code)]));
      } catch (e) {
        trace.add('$name: ${_snippet('$e')}');
      }
    }
    throw DownloadFailure(
        limited
            ? tr('Instagram weigert tijdelijk (te veel verzoeken). Probeer het later opnieuw of via een ander netwerk (wifi/mobiel).')
            : tr('Geen foto of video gevonden. Instagram gaf de berichtgegevens niet vrij zonder inloggen.'),
        trace);
  }

  static const _codeAlphabet =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';

  /// Mediumnummer van een Instagram-bericht uit de berichtcode (de code is
  /// het nummer in base64-tekens; langere codes hebben een achtervoegsel).
  static String instagramMediaId(String code) {
    final c = code.length > 11 ? code.substring(0, 11) : code;
    var id = BigInt.zero;
    for (final ch in c.split('')) {
      final v = _codeAlphabet.indexOf(ch);
      if (v < 0) throw ArgumentError(tr('Ongeldige berichtcode'));
      id = id * BigInt.from(64) + BigInt.from(v);
    }
    return id.toString();
  }

  /// Omgekeerd (voor tests).
  static String instagramCodeFromId(String id) {
    var n = BigInt.parse(id);
    final out = <String>[];
    while (n > BigInt.zero) {
      out.insert(0, _codeAlphabet[(n % BigInt.from(64)).toInt()]);
      n = n ~/ BigInt.from(64);
    }
    return out.join();
  }

  /// Script dat in de (ingelogde) Instagram-pagina de berichtgegevens
  /// ophaalt met de sessie van de gebruiker, en het resultaat via het kanaal
  /// `Bestandskluis` teruggeeft.
  static String instagramBrowserScript(String code) {
    final id = instagramMediaId(code);
    return '''
(async function () {
  const send = (o) => Bestandskluis.postMessage(JSON.stringify(o));
  try {
    const r = await fetch('/api/v1/media/$id/info/', {
      credentials: 'include',
      headers: {'X-IG-App-ID': '$_igAppId', 'X-Requested-With': 'XMLHttpRequest'}
    });
    send({soort: 'api', status: r.status, tekst: await r.text()});
  } catch (e) {
    send({soort: 'fout', tekst: String(e)});
  }
  try {
    send({soort: 'html', tekst: document.documentElement.outerHTML});
  } catch (e) {}
})();
''';
  }

  static const _mediaKeys = [
    'video_versions',
    'image_versions2',
    'carousel_media',
    'video_url',
    'display_url',
    'edge_sidecar_to_children',
  ];

  /// Media uit de JSON-scriptblokken van een Instagram-pagina (nieuw formaat:
  /// `video_versions`, `image_versions2`, `carousel_media`). Alleen het
  /// bericht met code [code], niet "gerelateerde" berichten op de pagina.
  static List<MediaLink> parseInstagramScripts(String html, String code) {
    final candidates = <Map>[];
    var fallback = <Map>[];
    void walk(Object? o) {
      if (o is Map) {
        final hasMedia = _mediaKeys.any(o.containsKey);
        if (hasMedia) {
          if (o['code'] == code || o['shortcode'] == code) {
            candidates.add(o);
          } else if (o['code'] == null && o['shortcode'] == null) {
            fallback.add(o);
          }
        }
        o.values.forEach(walk);
      } else if (o is List) {
        o.forEach(walk);
      }
    }

    for (final m in RegExp(
            r'<script[^>]*type="application/json"[^>]*>(.*?)</script>',
            dotAll: true)
        .allMatches(html)) {
      final body = m.group(1)!;
      if (!body.contains(code) && !_mediaKeys.any(body.contains)) continue;
      try {
        walk(jsonDecode(body));
      } catch (_) {}
    }
    // Het bericht zelf, met de meeste onderdelen (carrousel boven enkel).
    for (final pick in [candidates, if (candidates.isEmpty) fallback]) {
      List<MediaLink> best = [];
      for (final c in pick) {
        final links = parseInstagramJson({
          'data': {'xdt_shortcode_media': c}
        });
        if (links.length > best.length) best = links;
      }
      if (best.isNotEmpty) return best;
    }
    return [];
  }

  /// Wat er in een Instagram-pagina te zien is, voor de diagnose.
  static String instagramHints(String html, String code) {
    int count(String s) => s.allMatches(html).length;
    return [
      tr('code {0}x', [count(code)]),
      'json-blokken ${count('type="application/json"')}',
      'video_versions ${count('video_versions')}',
      'image_versions2 ${count('image_versions2')}',
      'carousel ${count('carousel_media')}',
      if (html.contains('loginForm') || html.contains('/accounts/login')) 'inlogscherm',
    ].join(', ');
  }

  /// Media uit de embed-pagina van Instagram. De berichtgegevens staan daar
  /// als (dubbel ge-escapete) JSON in `contextJSON`, of als losse velden.
  static List<MediaLink> parseInstagramEmbed(String html) {
    final m = RegExp(r'"contextJSON"\s*:\s*("(?:[^"\\]|\\.)*")').firstMatch(html);
    if (m != null) {
      try {
        Object? ctx = jsonDecode(m.group(1)!); // tekst met JSON erin
        if (ctx is String) ctx = jsonDecode(ctx);
        final links = parseInstagramJson(ctx);
        if (links.isNotEmpty) return links;
      } catch (_) {}
    }
    // Losse velden, eventueel meermaals ge-escapet.
    var t = html;
    for (var i = 0; i < 3; i++) {
      t = t.replaceAll(r'\\', r'\').replaceAll(r'\"', '"').replaceAll(r'\/', '/');
    }
    final videos = [
      for (final v in RegExp(r'"video_url"\s*:\s*"([^"]+)"').allMatches(t))
        _unescape(v.group(1)!)
    ];
    if (videos.isNotEmpty) {
      return [for (final v in videos.toSet()) MediaLink(Uri.parse(v), kind: 'video')];
    }
    final images = [
      for (final v in RegExp(r'"display_url"\s*:\s*"([^"]+)"').allMatches(t))
        _unescape(v.group(1)!)
    ];
    return [for (final i in images.toSet()) MediaLink(Uri.parse(i), kind: 'foto')];
  }

  /// Media uit een Instagram-antwoord (GraphQL of `__a=1`). Bij een carrousel
  /// alle onderdelen; bij een video de video (niet de voorvertoning).
  static List<MediaLink> parseInstagramJson(Object? json) {
    final out = <MediaLink>[];
    final seen = <String>{};
    void addUrl(String? u, String kind) {
      if (u == null || u.isEmpty || !seen.add(u)) return;
      out.add(MediaLink(Uri.parse(u), kind: kind));
    }

    String? best(Object? list) {
      // image_versions2.candidates / video_versions: grootste eerst.
      if (list is! List || list.isEmpty) return null;
      final sorted = [...list.whereType<Map>()]
        ..sort((a, b) => ((b['width'] as num?) ?? 0).compareTo((a['width'] as num?) ?? 0));
      return sorted.isEmpty ? null : sorted.first['url'] as String?;
    }

    void item(Map m) {
      final isVideo = m['is_video'] == true ||
          m['video_url'] != null ||
          m['video_versions'] is List;
      if (isVideo) {
        addUrl((m['video_url'] as String?) ?? best(m['video_versions']), 'video');
      } else {
        addUrl((m['display_url'] as String?) ??
            best((m['image_versions2'] as Map?)?['candidates']), 'foto');
      }
    }

    Map? media;
    void find(Object? o) {
      if (media != null) return;
      if (o is Map) {
        for (final k in ['xdt_shortcode_media', 'shortcode_media']) {
          if (o[k] is Map) {
            media = o[k] as Map;
            return;
          }
        }
        final items = o['items'];
        if (items is List && items.isNotEmpty && items.first is Map) {
          media = items.first as Map;
          return;
        }
        o.values.forEach(find);
      } else if (o is List) {
        o.forEach(find);
      }
    }

    find(json);
    final m = media;
    if (m == null) return out;
    final sidecar = (m['edge_sidecar_to_children'] as Map?)?['edges'];
    final carousel = m['carousel_media'];
    if (sidecar is List && sidecar.isNotEmpty) {
      for (final e in sidecar) {
        final node = (e as Map)['node'];
        if (node is Map) item(node);
      }
    } else if (carousel is List && carousel.isNotEmpty) {
      for (final c in carousel) {
        if (c is Map) item(c);
      }
    } else {
      item(m);
    }
    return out;
  }

  static String _kindOf(String? type) {
    final t = (type ?? '').toLowerCase();
    if (t.startsWith('video/')) return 'video';
    if (t.startsWith('image/')) return 'foto';
    return 'bestand';
  }

  Future<String> _readText(HttpClientResponse res) async {
    final b = BytesBuilder(copy: false);
    await for (final c in res) {
      b.add(c);
      if (b.length > _maxPage) break;
    }
    return utf8.decode(b.takeBytes(), allowMalformed: true);
  }

  static String _unescape(String s) => s
      .replaceAll(r'\/', '/')
      .replaceAllMapped(RegExp(r'\\u([0-9a-fA-F]{4})'),
          (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)))
      .replaceAll('&amp;', '&')
      .replaceAll('&quot;', '"')
      .replaceAll('&#039;', "'");

  /// Media uit een HTML-pagina: Open Graph / Twitter-metatags, video-tags en
  /// (Instagram) `video_url`/`display_url` in de ingebedde gegevens.
  static List<MediaLink> parseHtml(String html, Uri base) {
    final videos = <String>[];
    final images = <String>[]; // metatags (vaak de voorvertoning van een video)
    final postImages = <String>[]; // losse foto's uit de berichtgegevens
    void add(List<String> to, String? raw) {
      if (raw == null || raw.isEmpty) return;
      final u = base.resolve(_unescape(raw.trim())).toString();
      if (u.startsWith('http') && !to.contains(u)) to.add(u);
    }

    final meta = RegExp(
        r'''<meta[^>]+(?:property|name)\s*=\s*["']([^"']+)["'][^>]*content\s*=\s*["']([^"']*)["']|<meta[^>]+content\s*=\s*["']([^"']*)["'][^>]*(?:property|name)\s*=\s*["']([^"']+)["']''',
        caseSensitive: false);
    for (final m in meta.allMatches(html)) {
      final key = (m.group(1) ?? m.group(4) ?? '').toLowerCase();
      final value = m.group(2) ?? m.group(3);
      if (key == 'og:video' ||
          key == 'og:video:url' ||
          key == 'og:video:secure_url' ||
          key == 'twitter:player:stream') {
        add(videos, value);
      } else if (key == 'og:image' ||
          key == 'og:image:url' ||
          key == 'og:image:secure_url' ||
          key == 'twitter:image') {
        add(images, value);
      }
    }
    for (final m in RegExp(r'''<(?:video|source)[^>]+src\s*=\s*["']([^"']+)["']''',
            caseSensitive: false)
        .allMatches(html)) {
      add(videos, m.group(1));
    }
    for (final m in RegExp(r'"video_url"\s*:\s*"([^"]+)"').allMatches(html)) {
      add(videos, m.group(1));
    }
    for (final m in RegExp(r'"display_url"\s*:\s*"([^"]+)"').allMatches(html)) {
      add(postImages, m.group(1));
    }
    for (final m in RegExp(r'''class="EmbeddedMediaImage"[^>]*src="([^"]+)"''')
        .allMatches(html)) {
      add(postImages, m.group(1));
    }
    // Bij een video is de metatag-afbeelding de voorvertoning: weglaten.
    // Foto's uit de berichtgegevens (carrousel) blijven er wel bij.
    return [
      for (final v in videos) MediaLink(Uri.parse(v), kind: 'video'),
      for (final i in postImages) MediaLink(Uri.parse(i), kind: 'foto'),
      if (videos.isEmpty && postImages.isEmpty)
        for (final i in images) MediaLink(Uri.parse(i), kind: 'foto'),
    ];
  }

  // --- Downloaden --------------------------------------------------------------

  static const _extFor = {
    'video/mp4': '.mp4',
    'video/webm': '.webm',
    'video/quicktime': '.mov',
    'image/jpeg': '.jpg',
    'image/png': '.png',
    'image/webp': '.webp',
    'image/gif': '.gif',
    'image/heic': '.heic',
    'audio/mpeg': '.mp3',
    'audio/mp4': '.m4a',
  };

  static String _fileName(Uri url, HttpClientResponse res, String kind) {
    var name = '';
    final cd = res.headers.value('content-disposition');
    final m = cd == null
        ? null
        : RegExp(r'''filename\*?=(?:UTF-8'')?["']?([^"';]+)''').firstMatch(cd);
    if (m != null) name = Uri.decodeComponent(m.group(1)!);
    if (name.isEmpty && url.pathSegments.isNotEmpty) {
      name = url.pathSegments.lastWhere((s) => s.isNotEmpty, orElse: () => '');
    }
    name = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final type = res.headers.contentType?.mimeType.toLowerCase();
    final ext = _extFor[type];
    if (name.isEmpty || !name.contains('.')) {
      final stamp = DateTime.now().toIso8601String().substring(0, 19).replaceAll(':', '-');
      name = '${kind == 'video' ? 'video' : kind == 'foto' ? 'foto' : 'download'}_$stamp${ext ?? ''}';
    }
    if (name.length > 120) {
      final e = p.extension(name);
      name = '${name.substring(0, 120 - e.length)}$e';
    }
    return name;
  }

  /// Downloadt [link] naar [targetDir]. Met [key] (een kluis) wordt tijdens
  /// het downloaden versleuteld. Hetzelfde bestand twee keer wordt
  /// herkend en niet opnieuw opgeslagen. [page] is de oorspronkelijke link
  /// (bijv. het Instagram-bericht) voor de dubbel-controle.
  Future<DownloadResult> download(MediaLink link, String targetDir,
      {SecretKey? key, Uri? page, void Function(int got, int? total)? onProgress}) async {
    final res = await _get(link.url);
    if (res.statusCode >= 400) {
      await res.drain<void>();
      throw HttpException(tr('Server antwoordt {0}', [res.statusCode]), uri: link.url);
    }
    final name = _fileName(link.url, res, link.kind);
    final total = res.contentLength >= 0 ? res.contentLength : null;
    await Directory(targetDir).create(recursive: true);
    final target = VaultManager.uniqueFile(targetDir, name, encryptWith: key);
    final part = File('${target.path}.part');
    final hash = const DartSha256().newHashSink();
    var got = 0;
    final plain = res.map((chunk) {
      hash.add(chunk);
      got += chunk.length;
      onProgress?.call(got, total);
      return chunk;
    });
    final sink = part.openWrite();
    try {
      await sink.addStream(
          key == null ? plain : VaultCrypto.encryptStream(plain, key));
      await sink.close();
    } catch (_) {
      await sink.close().catchError((_) {});
      if (await part.exists()) await part.delete();
      rethrow;
    }
    hash.close();
    final contentHash = 'c:${hash.hashSync().bytes.map((x) => x.toRadixString(16).padLeft(2, '0')).join()}';
    final seen = (await _history())[contentHash];
    if (seen != null) {
      await part.delete();
      return DownloadResult(null, name, got,
          duplicateOf: DateTime.fromMillisecondsSinceEpoch(seen));
    }
    await part.rename(target.path);
    await _remember([
      contentHash,
      'l:${_sha(utf8.encode(normalize(link.url)))}',
      if (page != null) 'l:${_sha(utf8.encode(normalize(page)))}',
    ]);
    return DownloadResult(target, name, got);
  }

  void close() => _http.close(force: true);
}

/// Download mislukt, met per geprobeerde route wat de website antwoordde.
class DownloadFailure implements Exception {
  DownloadFailure(this.message, this.trace);
  final String message;
  final List<String> trace;
  @override
  String toString() => message;
}
