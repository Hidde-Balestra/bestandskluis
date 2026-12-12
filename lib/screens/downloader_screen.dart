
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
      dir = p.join(await Storage.downloadDir(), 'Bestandskluis');
    }
    final key = target == null ? null : services.vaults.keyFor(target);
    final job = _Job(url);
    setState(() {
      _jobs.insert(0, job);
      _url.clear();
    });
    try {
      final links = await _dl.resolve(url);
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
