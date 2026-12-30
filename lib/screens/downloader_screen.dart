
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../app_services.dart';
import '../services/downloader.dart';
import '../services/storage.dart';
import '../util/format.dart';
import '../widgets/dialogs.dart';
import '../widgets/vault_unlock.dart';
import 'instagram_browser_screen.dart';

/// Een regel in de lijst van deze sessie (niet bewaard).
class _Job {
  _Job(this.url);
  final Uri url;
  String status = 'Zoeken…';
  double? progress;
  bool done = false;
  bool failed = false;
  bool duplicate = false;
  String? name;

  /// Bij een mislukte download: wat de website per route antwoordde.
  List<String>? trace;
}

/// Foto's en video's downloaden van een link (bijv. een openbaar
/// Instagram-bericht), naar Downloads of rechtstreeks versleuteld in een
/// kluis. Dubbele downloads worden herkend.
class DownloaderScreen extends StatefulWidget {
  const DownloaderScreen({super.key, this.initialText});

  /// Gedeelde tekst of link om meteen te downloaden.
  final String? initialText;

  @override
  State<DownloaderScreen> createState() => _DownloaderScreenState();
}

class _DownloaderScreenState extends State<DownloaderScreen> {
  static const _targetKey = 'downloader.doel';
  final _url = TextEditingController();
  final _dl = Downloader();
  final _jobs = <_Job>[];

  /// null = Downloads/Bestandskluis, anders een kluis.
  String? _target;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final prefs = await SharedPreferences.getInstance();
    final t = prefs.getString(_targetKey);
    _target = t != null && services.known.paths.contains(t) ? t : null;
    setState(() => _loaded = true);
    final text = widget.initialText;
    if (text != null) {
      final u = Downloader.findUrl(text);
      if (u != null) {
        _url.text = u.toString();
        await _start();
      } else if (mounted) {
        showMessage(context, 'Geen link gevonden in de gedeelde tekst');
      }
    }
  }

  @override
  void dispose() {
    _dl.close();
    _url.dispose();
    super.dispose();
  }

  Future<void> _setTarget(String? t) async {
    setState(() => _target = t);
    final prefs = await SharedPreferences.getInstance();
    if (t == null) {
      await prefs.remove(_targetKey);
    } else {
      await prefs.setString(_targetKey, t);
    }
  }

  Future<void> _paste() async {
    final d = await Clipboard.getData(Clipboard.kTextPlain);
    final u = Downloader.findUrl(d?.text ?? '');
    if (u == null) {
      if (mounted) showMessage(context, 'Geen link op het klembord');
      return;
    }
    _url.text = u.toString();
    await _start();
  }

  Future<void> _start() async {
    final url = Downloader.findUrl(_url.text.trim());
    if (url == null) {
      showMessage(context, 'Plak een link die met http(s):// begint');
      return;
    }
    // Al eerder gedownload?
    final seen = await Downloader.seenLink(url);
    if (seen != null && mounted) {
      final again = await confirmDialog(context,
          title: 'Al gedownload',
          message: 'Deze link is op ${DateFormat('d MMM yyyy HH:mm', 'nl').format(seen)} '
              'al gedownload. Toch opnieuw?',
          confirm: 'Opnieuw');
      if (!again) return;
    }
    if (!mounted) return;
    // Doelmap en (bij een kluis) sleutel.
    String dir;
    final target = _target;
    if (target != null) {
      if (!services.vaults.isUnlocked(target) &&
          !await unlockVault(context, target)) {
        return;
      }
      dir = target;
    } else {
      dir = await Storage.appDownloadDir();
    }
    final key = target == null ? null : services.vaults.keyFor(target);
    final job = _Job(url);
    setState(() {
      _jobs.insert(0, job);
      _url.clear();
    });
    try {
      List<MediaLink> links;
      try {
        links = await _dl.resolve(url);
      } on DownloadFailure {
        // Instagram zonder inloggen: via het Instagram-venster (met je eigen
        // sessie) ophalen.
        final code = Downloader.instagramCode(url);
        if (code == null || !mounted) rethrow;
        setState(() => job.status = 'Openen in Instagram-venster…');
        final viaBrowser = await Navigator.push<List<MediaLink>>(
            context,
            MaterialPageRoute(
                builder: (_) => InstagramBrowserScreen(url: url, code: code)));
        if (viaBrowser == null || viaBrowser.isEmpty) rethrow;
        links = viaBrowser;
      }
      // Meerdere foto's/video's (bijv. een carrousel): laat kiezen.
      if (links.length > 1 && mounted) {
        setState(() => job.status = 'Kies wat je wilt downloaden…');
        final chosen = await Navigator.push<List<MediaLink>>(
            context,
            MaterialPageRoute(
                fullscreenDialog: true,
                builder: (_) => _PickMediaScreen(links: links)));
        if (chosen == null || chosen.isEmpty) {
          setState(() {
            job.done = true;
            job.status = 'Geannuleerd';
          });
          return;
        }
        links = chosen;
      }
      var saved = 0, dupes = 0;
      for (var i = 0; i < links.length; i++) {
        final l = links[i];
        setState(() => job.status = links.length > 1
            ? 'Downloaden ${i + 1} / ${links.length}…'
            : 'Downloaden…');
        final r = await _dl.download(l, dir, key: key, page: url,
            onProgress: (got, total) {
          if (mounted) {
            setState(() {
              job.progress = total == null || total == 0 ? null : got / total;
              job.status = total == null
                  ? formatSize(got)
                  : '${formatSize(got)} / ${formatSize(total)}';
            });
          }
        });
        if (r.duplicate) {
          dupes++;
        } else {
          saved++;
          job.name = r.name;
        }
      }
      setState(() {
        job.done = true;
        job.progress = 1;
        job.duplicate = saved == 0 && dupes > 0;
        job.status = saved == 0
            ? 'Dubbel: dit bestand heb je al gedownload'
            : [
                '$saved opgeslagen${target != null ? ' (versleuteld in "${p.basename(target)}")' : ''}',
                if (dupes > 0) '$dupes dubbel overgeslagen',
              ].join(' · ');
      });
    } on DownloadFailure catch (e) {
      setState(() {
        job.failed = true;
        job.done = true;
        job.status = e.message;
        job.trace = e.trace;
      });
    } catch (e) {
      var msg = '$e';
      for (final pre in ['Bad state: ', 'HttpException: ']) {
        if (msg.startsWith(pre)) msg = msg.substring(pre.length);
      }
      setState(() {
        job.failed = true;
        job.done = true;
        job.status = msg;
      });
    }
  }

  /// Wat de website per route antwoordde; te kopiëren om door te sturen.
  Future<void> _showTrace(_Job j) async {
    final text = [
      'Bestandskluis downloader',
      'Link: ${Downloader.normalize(j.url)}',
      ...?j.trace,
    ].join('\n');
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Details'),
        content: SingleChildScrollView(
          child: SelectableText(text,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: text));
              showMessage(ctx, 'Gekopieerd');
            },
            child: const Text('Kopiëren'),
          ),
          FilledButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Sluiten')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final vaults = services.known.paths;
    return Scaffold(
      appBar: AppBar(title: const Text('Downloaden')),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.all(16), children: [
              TextField(
                controller: _url,
                enableIMEPersonalizedLearning: !privateKeyboard,
                enableSuggestions: !privateKeyboard,
                autocorrect: !privateKeyboard,
                keyboardType: TextInputType.url,
                decoration: InputDecoration(
                  labelText: 'Link',
                  hintText: 'https://www.instagram.com/reel/…',
                  suffixIcon: IconButton(
                      tooltip: 'Plakken',
                      icon: const Icon(Icons.content_paste),
                      onPressed: _paste),
                ),
                onSubmitted: (_) => _start(),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String?>(
                initialValue: _target,
                decoration: const InputDecoration(labelText: 'Opslaan in'),
                items: [
                  const DropdownMenuItem(
                      value: null,
                      child: Text('Downloads (niet versleuteld)')),
                  for (final v in vaults)
                    DropdownMenuItem(
                        value: v,
                        child: Row(children: [
                          const Icon(Icons.lock, size: 16),
                          const SizedBox(width: 6),
                          Flexible(
                              child: Text('Kluis "${p.basename(v)}"',
                                  overflow: TextOverflow.ellipsis)),
                        ])),
                ],
                onChanged: _setTarget,
              ),
              if (_target != null)
                const Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: Text(
                      'Wordt tijdens het downloaden versleuteld; er komt geen '
                      'onversleutelde kopie op je telefoon.',
                      style: TextStyle(fontSize: 12)),
                ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _start,
                icon: const Icon(Icons.download),
                label: const Text('Downloaden'),
              ),
              const SizedBox(height: 8),
              const Text(
                'Tip: tik in Instagram (of een andere app) op Delen → '
                'Bestandskluis, dan begint de download meteen. Werkt met '
                'openbare berichten en directe links naar foto\'s en video\'s. '
                'Download alleen wat je mag bewaren.',
                style: TextStyle(fontSize: 12),
              ),
              if (_jobs.isNotEmpty) ...[
                const Divider(height: 32),
                for (final j in _jobs)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                        j.failed
                            ? Icons.error_outline
                            : j.duplicate
                                ? Icons.copy_all
                                : j.done
                                    ? Icons.check_circle_outline
                                    : Icons.downloading,
                        color: j.failed
                            ? Theme.of(context).colorScheme.error
                            : null),
                    title: Text(j.name ?? j.url.host,
                        overflow: TextOverflow.ellipsis),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(j.status),
                        if (j.trace != null && j.trace!.isNotEmpty)
                          TextButton.icon(
                            style: TextButton.styleFrom(
                                padding: EdgeInsets.zero,
                                visualDensity: VisualDensity.compact),
                            onPressed: () => _showTrace(j),
                            icon: const Icon(Icons.bug_report_outlined, size: 18),
                            label: const Text('Details'),
                          ),
                        if (!j.done)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: LinearProgressIndicator(value: j.progress),
                          ),
                      ],
                    ),
                  ),
              ],
              const SizedBox(height: 24),
              TextButton.icon(
                onPressed: () async {
                  final ok = await confirmDialog(context,
                      title: 'Geschiedenis wissen',
                      message: 'Daarna worden eerdere downloads niet meer als '
                          'dubbel herkend. (De geschiedenis bevat alleen '
                          'vingerafdrukken (hashes), geen links of namen.)',
                      confirm: 'Wissen');
                  if (ok) await Downloader.clearHistory();
                },
                icon: const Icon(Icons.history),
                label: const Text('Downloadgeschiedenis wissen'),
              ),
            ]),
    );
  }
}

/// Opent de downloader (eventueel met gedeelde tekst).
Future<void> openDownloader(BuildContext context, {String? text}) =>
    Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => DownloaderScreen(initialText: text)));

/// Kiezen welke foto's/video's van een bericht met meerdere items worden
/// gedownload. De voorvertoningen worden alleen in het geheugen geladen.
class _PickMediaScreen extends StatefulWidget {
  const _PickMediaScreen({required this.links});
  final List<MediaLink> links;

  @override
  State<_PickMediaScreen> createState() => _PickMediaScreenState();
}

class _PickMediaScreenState extends State<_PickMediaScreen> {
  late final Set<int> _picked = {
    for (var i = 0; i < widget.links.length; i++) i
  };

  void _toggle(int i) => setState(() {
        if (!_picked.remove(i)) _picked.add(i);
      });

  @override
  Widget build(BuildContext context) {
    final all = _picked.length == widget.links.length;
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text('${_picked.length} van ${widget.links.length} gekozen'),
        actions: [
          TextButton(
            onPressed: () => setState(() => all
                ? _picked.clear()
                : _picked.addAll(
                    List.generate(widget.links.length, (i) => i))),
            child: Text(all ? 'Niets' : 'Alles'),
          ),
        ],
      ),
      body: GridView.builder(
        padding: const EdgeInsets.all(4),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 160, mainAxisSpacing: 4, crossAxisSpacing: 4),
        itemCount: widget.links.length,
        itemBuilder: (context, i) {
          final l = widget.links[i];
          final on = _picked.contains(i);
          return GestureDetector(
            onTap: () => _toggle(i),
            child: Stack(fit: StackFit.expand, children: [
              Container(
                color: scheme.surfaceContainerHighest,
                child: l.kind == 'video'
                    ? const Icon(Icons.movie, size: 48)
                    : Image.network(l.url.toString(),
                        fit: BoxFit.cover,
                        cacheWidth: 320,
                        errorBuilder: (_, _, _) =>
                            const Icon(Icons.image, size: 48)),
              ),
              if (l.kind == 'video')
                const Positioned(
                    left: 6,
                    bottom: 6,
                    child: Icon(Icons.play_circle_fill, color: Colors.white)),
              if (!on) Container(color: Colors.black45),
              Positioned(
                right: 4,
                top: 4,
                child: Icon(on ? Icons.check_circle : Icons.radio_button_unchecked,
                    color: on ? scheme.primary : Colors.white),
              ),
              Positioned(
                left: 6,
                top: 4,
                child: Text('${i + 1}',
                    style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        shadows: [Shadow(blurRadius: 3)])),
              ),
            ]),
          );
        },
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: FilledButton.icon(
            onPressed: _picked.isEmpty
                ? null
                : () => Navigator.pop(context, [
                      for (var i = 0; i < widget.links.length; i++)
                        if (_picked.contains(i)) widget.links[i]
                    ]),
            icon: const Icon(Icons.download),
            label: Text('Downloaden (${_picked.length})'),
          ),
        ),
      ),
    );
  }
}
