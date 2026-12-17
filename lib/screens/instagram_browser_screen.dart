import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../services/downloader.dart';
import '../widgets/dialogs.dart';

/// Instagram in een venster in de app. Je logt zelf in op de pagina van
/// Instagram (de app ziet je wachtwoord niet); daarna haalt de app de
/// berichtgegevens op met jouw sessie, zodat ook video's en carrousels
/// werken. Geeft de gevonden foto's/video's terug.
class InstagramBrowserScreen extends StatefulWidget {
  const InstagramBrowserScreen({super.key, required this.url, required this.code});

  final Uri url;
  final String code;

  @override
  State<InstagramBrowserScreen> createState() => _InstagramBrowserScreenState();
}

class _InstagramBrowserScreenState extends State<InstagramBrowserScreen> {
  late final WebViewController _web;
  bool _loading = true;
  bool _login = false;
  bool _busy = false;
  bool _done = false;
  String? _note;

  @override
  void initState() {
    super.initState();
    _web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..addJavaScriptChannel('Bestandskluis', onMessageReceived: _onMessage)
      ..setNavigationDelegate(NavigationDelegate(
        onPageStarted: (_) => setState(() => _loading = true),
        onPageFinished: (url) {
          if (!mounted) return;
          final login = url.contains('/accounts/login') ||
              url.contains('/challenge') ||
              url.contains('/accounts/onetap');
          setState(() {
            _loading = false;
            _login = login;
          });
          // Op het bericht zelf: meteen proberen.
          if (!login && url.contains(widget.code)) _extract();
        },
        // Alleen Instagram (en Facebook-inlog) in dit venster.
        onNavigationRequest: (r) {
          final host = Uri.tryParse(r.url)?.host ?? '';
          final ok = host.endsWith('instagram.com') ||
              host.endsWith('facebook.com') ||
              host.endsWith('fbcdn.net') ||
              r.url.startsWith('about:');
          return ok ? NavigationDecision.navigate : NavigationDecision.prevent;
        },
      ))
      ..loadRequest(widget.url);
  }

  Future<void> _extract() async {
    if (_busy || _done) return;
    setState(() {
      _busy = true;
      _note = null;
      _gotApi = false;
    });
    try {
      await _web.runJavaScript(Downloader.instagramBrowserScript(widget.code));
    } catch (e) {
      if (mounted) setState(() => _busy = false);
    }
    // Als er binnen 20 s niets terugkomt: opnieuw laten proberen.
    Future.delayed(const Duration(seconds: 20), () {
      if (mounted && _busy && !_done) {
        setState(() {
          _busy = false;
          _note = 'Geen antwoord. Tik op Ophalen om het opnieuw te proberen.';
        });
      }
    });
  }

  bool _gotApi = false;

  void _onMessage(JavaScriptMessage msg) {
    if (_done || !mounted) return;
    Map<String, dynamic> m;
    try {
      m = jsonDecode(msg.message) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final text = m['tekst'] as String? ?? '';
    List<MediaLink> found = [];
    switch (m['soort']) {
      case 'api':
        _gotApi = true;
        if (m['status'] == 200) {
          try {
            found = Downloader.parseInstagramJson(jsonDecode(text));
          } catch (_) {}
        } else if (m['status'] == 401 || m['status'] == 403) {
          setState(() => _note = 'Log in bij Instagram en tik daarna op Ophalen.');
        }
      case 'html':
        found = Downloader.parseInstagramScripts(text, widget.code);
        if (found.isEmpty) found = Downloader.parseInstagramEmbed(text);
        if (found.isEmpty && _gotApi) {
          setState(() {
            _busy = false;
            _note ??= 'Nog niets gevonden. Log in (als dat nog niet is gebeurd) '
                'en tik op Ophalen.';
          });
        }
      default:
        return;
    }
    if (found.isNotEmpty) {
      _done = true;
      Navigator.pop(context, found);
    }
  }

  Future<void> _logout() async {
    final ok = await confirmDialog(context,
        title: 'Uitloggen bij Instagram',
        message: 'De Instagram-sessie in Bestandskluis wordt gewist.',
        confirm: 'Uitloggen');
    if (!ok) return;
    await WebViewCookieManager().clearCookies();
    await _web.clearCache();
    await _web.loadRequest(widget.url);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Instagram'),
        actions: [
          PopupMenuButton<String>(
            onSelected: (_) => _logout(),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'uit', child: Text('Uitloggen bij Instagram')),
            ],
          ),
        ],
        bottom: _loading
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2))
            : null,
      ),
      body: Column(children: [
        MaterialBanner(
          leading: Icon(_login ? Icons.login : Icons.info_outline),
          content: Text(_note ??
              (_login
                  ? 'Log in bij Instagram. Je logt in op de pagina van Instagram '
                      'zelf; Bestandskluis ziet je wachtwoord niet. Daarna gaat '
                      'het automatisch verder.'
                  : 'Zodra het bericht geladen is, worden de foto\'s en video\'s '
                      'opgehaald.')),
          actions: [
            FilledButton.icon(
              onPressed: _busy
                  ? null
                  : () async {
                      // Na inloggen eerst terug naar het bericht.
                      final cur = await _web.currentUrl() ?? '';
                      if (!cur.contains(widget.code)) {
                        await _web.loadRequest(widget.url);
                      } else {
                        await _extract();
                      }
                    },
              icon: _busy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.download),
              label: const Text('Ophalen'),
            ),
          ],
        ),
        Expanded(child: WebViewWidget(controller: _web)),
      ]),
    );
  }
}
