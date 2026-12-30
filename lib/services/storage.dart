import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import '../l10n/tr.dart';

class StorageRoot {
  const StorageRoot(this.name, this.path);
  final String name;
  final String path;
}

/// Toegang tot de opslag van het apparaat.
class Storage {
  Storage._();

  /// Vraagt volledige bestandstoegang (Android 11+: "Toegang tot alle
  /// bestanden"; ouder: lees/schrijfrechten).
  static Future<bool> ensurePermission() async {
    if (!Platform.isAndroid) return true;
    if (await hasPermission()) return true;
    final manage = await Permission.manageExternalStorage.request();
    if (manage.isGranted) return true;
    final legacy = await Permission.storage.request();
    return legacy.isGranted;
  }

  static Future<bool> hasPermission() async {
    if (!Platform.isAndroid) return true;
    return await Permission.manageExternalStorage.isGranted ||
        await Permission.storage.isGranted;
  }

  /// Interne opslag en eventuele SD-kaarten.
  static Future<List<StorageRoot>> roots() async {
    if (!Platform.isAndroid) {
      final home = Platform.environment['HOME'] ??
          Platform.environment['USERPROFILE'] ??
          Directory.current.path;
      return [StorageRoot(tr('Thuismap'), home)];
    }
    final dirs = await getExternalStorageDirectories() ?? [];
    final roots = <StorageRoot>[];
    for (final d in dirs) {
      final i = d.path.indexOf('/Android/');
      final path = i > 0 ? d.path.substring(0, i) : d.path;
      if (roots.any((r) => r.path == path)) continue;
      roots.add(StorageRoot(
          path == '/storage/emulated/0' || roots.isEmpty
              ? tr('Interne opslag')
              : tr('SD-kaart ({0})', [p.basename(path)]),
          path));
    }
    if (roots.isEmpty) {
      roots.add(StorageRoot(tr('Interne opslag'), '/storage/emulated/0'));
    }
    return roots;
  }

  static Future<String> downloadDir() async {
    final roots = await Storage.roots();
    final d = Directory(p.join(roots.first.path, 'Download'));
    if (await d.exists()) return d.path;
    return (await getApplicationDocumentsDirectory()).path;
  }

  /// Of onversleutelde downloads van de app verborgen blijven voor de
  /// galerij en Google Foto's (via een .nomedia-bestand). Gezet vanuit de
  /// instellingen.
  static bool hideFromGallery = true;

  /// Map voor onversleutelde downloads van de app (Download/Bestandskluis),
  /// met of zonder .nomedia volgens [hideFromGallery].
  static Future<String> appDownloadDir() async {
    final d = Directory(p.join(await downloadDir(), 'Bestandskluis'));
    await d.create(recursive: true);
    await applyNoMedia(d.path);
    return d.path;
  }

  /// Zet of verwijdert het .nomedia-bestand in [dir].
  static Future<void> applyNoMedia(String dir) async {
    final f = File(p.join(dir, '.nomedia'));
    try {
      if (hideFromGallery) {
        if (!await f.exists()) await f.writeAsString('');
      } else if (await f.exists()) {
        await f.delete();
      }
    } catch (_) {}
  }
}
