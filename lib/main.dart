import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:workmanager/workmanager.dart';

import 'app_services.dart';
import 'screens/home_screen.dart';
import 'services/backup.dart';
import 'services/thumb_disk_cache.dart';
import 'services/thumbnails.dart';
import 'services/storage.dart';
import 'services/system_bridge.dart';
import 'services/temp_files.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeDateFormatting('nl');
  services = AppServices();
  // Overgebleven ontsleutelde kopieën van een vorige sessie opruimen.
  await TempFiles.clearAll();
  final roots = await Storage.roots();
  await services.ftp.load(roots.first.path);
  await services.known.load();
  await services.settings.load();
  await services.biometric.load();
  await services.intruders.load();
  // Sleutels van kluizen die niet meer bestaan opruimen.
  for (final root in services.biometric.enrolled) {
    if (!services.vaults.isVaultRoot(root)) await services.biometric.removeKey(root);
  }
  await services.backup.load();
  TempFiles.stripMetadata = services.settings.stripMetadata;
  // Versleutelde schijfcache voor miniaturen (begrensd op 300 MB).
  final support = await getApplicationSupportDirectory();
  Thumbnails.disk =
      ThumbDiskCache(Directory(p.join(support.path, 'miniaturen')));
  unawaited(Thumbnails.disk!.prune().catchError((_) => 0));
  // Prullenbak: items ouder dan 30 dagen opruimen (op de achtergrond).
  unawaited(services.trash
      .purgeExpired(services.known.paths)
      .catchError((_) => 0));
  SystemBridge.init();
  try {
    await Workmanager().initialize(backupDispatcher);
  } catch (_) {
    // Achtergrondtaken niet beschikbaar.
  }
  runApp(const BestandskluisApp());
}

class BestandskluisApp extends StatelessWidget {
  const BestandskluisApp({super.key});

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF2E6B5E);
    return MaterialApp(
      title: 'Bestandskluis',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
          colorSchemeSeed: seed, useMaterial3: true, brightness: Brightness.light),
      darkTheme: ThemeData(
          colorSchemeSeed: seed, useMaterial3: true, brightness: Brightness.dark),
      home: const HomeScreen(),
    );
  }
}

