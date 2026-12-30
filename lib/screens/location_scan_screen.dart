import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../app_services.dart';
import '../crypto/vault_manager.dart';
import '../services/metadata_strip.dart';
import '../services/storage.dart';
import '../services/system_bridge.dart';
import '../widgets/dialogs.dart';
import '../l10n/tr.dart';

class _Hit {
  _Hit(this.file, this.lat, this.lng);
  final File file;
  final double lat;
  final double lng;
}

/// Zoekt foto's op het toestel waarin een GPS-locatie staat en haalt die
/// eruit. Alleen de locatie: datum, camera en draaiing blijven staan en de
/// foto wordt niet opnieuw opgeslagen (geen kwaliteitsverlies).
class LocationScanScreen extends StatefulWidget {
  const LocationScanScreen({super.key});
  @override
  State<LocationScanScreen> createState() => _LocationScanScreenState();
}

class _LocationScanScreenState extends State<LocationScanScreen> {
  final _hits = <_Hit>[];
  final _picked = <String>{};
  bool _scanning = true;
  bool _cancel = false;
  int _checked = 0;

  @override
  void initState() {
    super.initState();
    _scan();
  }

  @override
  void dispose() {
    _cancel = true;
    super.dispose();
  }

  Future<void> _scan() async {
    final roots = await Storage.roots();
    final dirs = [
      for (final r in roots)
        for (final sub in ['DCIM', 'Pictures', 'Download', 'Documents'])
          Directory(p.join(r.path, sub)),
    ].where((d) => d.existsSync()).toList();
    for (final d in dirs) {
      await _walk(d);
      if (_cancel) return;
    }
    if (mounted) setState(() => _scanning = false);
  }

  Future<void> _walk(Directory dir) async {
    final queue = [dir];
    while (queue.isNotEmpty && !_cancel) {
      final d = queue.removeLast();
      // Kluizen niet: daar staat alles versleuteld.
      if (services.vaults.vaultRootFor(d.path) != null) continue;
      try {
        await for (final e in d.list(followLinks: false)) {
          final name = p.basename(e.path);
          if (name.startsWith('.') || name == VaultManager.trashDirName) continue;
          if (e is Directory) {
            queue.add(e);
            continue;
          }
          final lower = name.toLowerCase();
          if (e is! File || !(lower.endsWith('.jpg') || lower.endsWith('.jpeg'))) {
            continue;
          }
          _checked++;
          final head = await _head(e);
          final pos = head == null ? null : MetadataStrip.readGps(head);
          if (pos != null) {
            _hits.add(_Hit(e, pos.lat, pos.lng));
            _picked.add(e.path);
          }
          if (_checked % 25 == 0 && mounted) setState(() {});
        }
      } on FileSystemException {
        continue;
      }
    }
    if (mounted) setState(() {});
  }

  /// Begin van het bestand (daar staat EXIF).
  static Future<Uint8List?> _head(File f) async {
    try {
      final raf = await f.open();
      try {
        return await raf.read(256 * 1024);
      } finally {
        await raf.close();
      }
    } catch (_) {
      return null;
    }
  }

  Future<void> _removeSelected() async {
    final files = _hits.where((h) => _picked.contains(h.file.path)).toList();
    final ok = await confirmDialog(context,
        title: tr('Locatie verwijderen'),
        message: tr('De GPS-locatie wordt uit {0} foto(\'s) gehaald. De foto\'s zelf, de datum en de cameragegevens blijven ongewijzigd.', [files.length]),
        confirm: tr('Verwijderen'));
    if (!ok || !mounted) return;
    var done = 0, failed = 0;
    await runWithProgress(context, tr('Locatie verwijderen…'), (update) async {
      final changed = <String>[];
      for (final h in files) {
        update('${done + failed + 1} / ${files.length}');
        try {
          final st = await h.file.stat();
          final bytes = await h.file.readAsBytes();
          final clean = MetadataStrip.removeGps(bytes);
          if (clean != null) {
            // Via een tijdelijk bestand, zodat een onderbreking de foto niet
            // beschadigt.
            final tmp = File('${h.file.path}.part');
            await tmp.writeAsBytes(clean, flush: true);
            await tmp.rename(h.file.path);
            await h.file.setLastModified(st.modified);
            changed.add(h.file.path);
          }
          done++;
        } catch (_) {
          failed++;
        }
      }
      await SystemBridge.scanFiles(changed);
    });
    if (!mounted) return;
    showMessage(
        context,
        failed == 0
            ? tr('Locatie verwijderd uit {0} foto(\'s)', [done])
            : tr('Locatie verwijderd uit {0} foto(\'s); {1} mislukt', [done, failed]));
    setState(() {
      _hits.removeWhere((h) => _picked.contains(h.file.path));
      _picked.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final all = _hits.isNotEmpty && _picked.length == _hits.length;
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Locatie in foto\'s')),
        actions: [
          if (_hits.isNotEmpty)
            TextButton(
                onPressed: () => setState(() => all
                    ? _picked.clear()
                    : _picked.addAll(_hits.map((h) => h.file.path))),
                child: Text(all ? tr('Niets') : tr('Alles'))),
        ],
        bottom: _scanning
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2))
            : null,
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Text(_scanning
              ? tr('{0} foto\'s bekeken, {1} met locatie…', [_checked, _hits.length])
              : _hits.isEmpty
                  ? tr('Geen foto\'s met een locatie gevonden ({0} bekeken).', [_checked])
                  : tr('{0} van de {1} foto\'s bevatten een locatie. Iedereen met wie je zo\'n foto deelt, kan zien waar hij is gemaakt.', [_hits.length, _checked])),
        ),
        Expanded(
          child: GridView.builder(
            padding: const EdgeInsets.all(4),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 130, mainAxisSpacing: 4, crossAxisSpacing: 4),
            itemCount: _hits.length,
            itemBuilder: (context, i) {
              final h = _hits[i];
              final on = _picked.contains(h.file.path);
              return GestureDetector(
                onTap: () => setState(() =>
                    on ? _picked.remove(h.file.path) : _picked.add(h.file.path)),
                child: Stack(fit: StackFit.expand, children: [
                  Image.file(h.file,
                      fit: BoxFit.cover,
                      cacheWidth: 260,
                      errorBuilder: (_, _, _) => const Icon(Icons.image)),
                  if (!on) Container(color: Colors.black45),
                  Positioned(
                    right: 4,
                    top: 4,
                    child: Icon(on ? Icons.check_circle : Icons.radio_button_unchecked,
                        color: Colors.white),
                  ),
                  Positioned(
                    left: 4,
                    bottom: 4,
                    child: Text(
                        '${h.lat.toStringAsFixed(2)}, ${h.lng.toStringAsFixed(2)}',
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            shadows: [Shadow(blurRadius: 3)])),
                  ),
                ]),
              );
            },
          ),
        ),
      ]),
      bottomNavigationBar: _picked.isEmpty
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: FilledButton.icon(
                  onPressed: _removeSelected,
                  icon: const Icon(Icons.location_off),
                  label: Text(tr('Locatie verwijderen ({0})', [_picked.length])),
                ),
              ),
            ),
    );
  }
}
