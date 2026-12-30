import 'dart:async';

import 'package:flutter/material.dart';

import '../app_services.dart';
import '../services/camera_mover.dart';
import '../services/system_bridge.dart';
import '../services/temp_files.dart';
import '../services/media_server.dart';
import '../services/thumbnails.dart';
import '../services/storage.dart';
import '../services/vault_meta.dart';
import '../widgets/dialogs.dart';
import '../widgets/vault_unlock.dart';
import 'browser_screen.dart';
import 'ftp_screen.dart';
import 'gallery_screen.dart';
import 'settings_screen.dart';
import 'downloader_screen.dart';
import 'share_target_screen.dart';
import '../l10n/tr.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  int _tab = 0;
  final Set<int> _visited = {0};
  DateTime? _pausedAt;
  StreamSubscription<Incoming>? _incoming;
  StreamSubscription<String>? _lockSub;
  (bool, bool)? _triggers;
  bool? _secure;
  Set<String> _unlocked = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    services.vaults.addListener(_onVaults);
    services.settings.addListener(_onSettings);
    services.vaultSettings.addListener(_updateTriggers);
    _incoming = SystemBridge.incoming.listen(_handle);
    _lockSub = SystemBridge.lockRequests.listen(_lockAll);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _onSettings();
      SystemBridge.setLanguage(services.settings.language);
      final first = await SystemBridge.initial();
      if (first != null) _handle(first);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    services.vaults.removeListener(_onVaults);
    services.settings.removeListener(_onSettings);
    services.vaultSettings.removeListener(_updateTriggers);
    _incoming?.cancel();
    _lockSub?.cancel();
    super.dispose();
  }

  void _onVaults() {
    _updateSecureScreen();
    _updateTriggers();
    // Net ontgrendeld: kijken of er camerafoto's naar die kluis moeten.
    final now = services.vaults.unlockedVaults.toSet();
    final opened = now.difference(_unlocked);
    if (opened.isNotEmpty) {
      _moveCameraPhotos();
      // Favorieten en albums alvast laden.
      for (final r in opened) {
        services.meta.load(r).catchError((_) => VaultMeta());
      }
    }
    // Vergrendeld: miniaturen uit het geheugen halen.
    if (_unlocked.difference(now).isNotEmpty) {
      Thumbnails.clear();
      MediaServer.instance.revokeAll();
    }
    _unlocked = now;
  }

  void _onSettings() {
    _updateSecureScreen();
    final s = services.settings;
    TempFiles.stripMetadata = s.stripMetadata;
    privateKeyboard = s.privateKeyboard;
    Storage.hideFromGallery = s.hideFromGallery;
    _updateTriggers();
  }

  /// Sensoren/ontvanger alleen aan als een open kluis erom vraagt.
  void _updateTriggers() {
    final vs = services.vaultSettings;
    final open = services.vaults.unlockedVaults;
    final t = (
      open.any(vs.lockOnScreenOff),
      open.any(vs.lockOnFaceDown),
    );
    if (t != _triggers) {
      _triggers = t;
      SystemBridge.setLockTriggers(screenOff: t.$1, faceDown: t.$2);
    }
  }

  /// Widget, scherm uit of telefoon omgedraaid.
  void _lockAll(String reason) {
    final open = services.vaults.unlockedVaults.toList();
    if (open.isEmpty) return;
    final vs = services.vaultSettings;
    // Widget: alles. Scherm uit / omgedraaid: de kluizen die dat willen.
    for (final r in open) {
      final lock = switch (reason) {
        'scherm' => vs.lockOnScreenOff(r),
        'omgedraaid' => vs.lockOnFaceDown(r),
        _ => true,
      };
      if (lock) services.vaults.lock(r);
    }
    TempFiles.clearViewCache();
    MediaServer.instance.revokeAll();
  }

  /// "Kluis openen" in de widget: laatst gebruikte kluis ontgrendelen.
  Future<void> _openVault() async {
    final known = services.known.paths;
    if (known.isEmpty) return;
    final last = services.settings.lastVault;
    final root = last != null && known.contains(last) ? last : known.first;
    setState(() => _tab = 0);
    if (!services.vaults.isUnlocked(root) && !await unlockVault(context, root)) {
      return;
    }
    BrowserScreen.openRequest.value = root;
  }

  /// Schermafbeeldingen blokkeren zolang er een kluis open is.
  void _updateSecureScreen() {
    final on = services.settings.secureScreen &&
        services.vaults.unlockedVaults.isNotEmpty;
    if (on != _secure) {
      _secure = on;
      SystemBridge.secureScreen(on);
    }
  }

  Future<void> _moveCameraPhotos() async {
    final n = await CameraMover.run();
    if (n > 0 && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('{0} nieuwe camerafoto(\'s) naar de kluis verplaatst', [n]))));
    }
  }

  Future<void> _handle(Incoming i) async {
    if (!mounted) return;
    switch (i) {
      case SharedFiles(:final paths):
        if (paths.isEmpty) return;
        final msg = await Navigator.of(context).push<String>(MaterialPageRoute(
            builder: (_) => ShareTargetScreen(paths: paths)));
        if (msg != null && mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(msg)));
        }
      case FtpLink(:final url):
        setState(() {
          _tab = 2;
          _visited.add(2);
        });
        await openFtpLink(context, url);
      case StopFtp():
        await services.ftp.stop();
      case OpenVault():
        await _openVault();
      case SharedText(:final text):
        setState(() => _tab = 0);
        await openDownloader(context, text: text);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _pausedAt = DateTime.now();
    } else if (state == AppLifecycleState.resumed) {
      final at = _pausedAt;
      _pausedAt = null;
      // Per kluis: vergrendelen als die lang genoeg op de achtergrond was.
      final away = at == null ? Duration.zero : DateTime.now().difference(at);
      final due = services.ftp.isRunning
          ? const <String>[]
          : [
              for (final r in services.vaults.unlockedVaults)
                if (services.vaultSettings.autoLockMinutes(r) > 0 &&
                    away > Duration(minutes: services.vaultSettings.autoLockMinutes(r)))
                  r
            ];
      if (due.isNotEmpty) {
        for (final r in due) {
          services.vaults.lock(r);
        }
        TempFiles.clearViewCache();
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(tr('Kluizen zijn automatisch vergrendeld'))));
      } else {
        _moveCameraPhotos();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: services.ftp,
      builder: (context, _) => PopScope(
        // Met een draaiende server de app niet afsluiten (dan stopt de
        // server), maar naar de achtergrond sturen.
        canPop: !services.ftp.isRunning,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && services.ftp.isRunning) SystemBridge.moveToBack();
        },
        child: Scaffold(
          body: IndexedStack(
            index: _tab,
            children: [
              const BrowserScreen(),
              // Pas laden bij eerste bezoek (anders vragen alle schermen
              // tegelijk om rechten).
              _visited.contains(1) ? const GalleryScreen() : const SizedBox(),
              _visited.contains(2) ? const FtpScreen() : const SizedBox(),
              _visited.contains(3) ? const SettingsScreen() : const SizedBox(),
            ],
          ),
          bottomNavigationBar: NavigationBar(
            selectedIndex: _tab,
            onDestinationSelected: (i) => setState(() {
              _tab = i;
              _visited.add(i);
            }),
            destinations: [
              NavigationDestination(
                  icon: Icon(Icons.folder_outlined),
                  selectedIcon: Icon(Icons.folder),
                  label: tr('Bestanden')),
              NavigationDestination(
                  icon: Icon(Icons.photo_library_outlined),
                  selectedIcon: Icon(Icons.photo_library),
                  label: tr('Galerij')),
              NavigationDestination(
                  icon: Badge(
                      isLabelVisible: services.ftp.isRunning,
                      child: const Icon(Icons.dns_outlined)),
                  selectedIcon: Badge(
                      isLabelVisible: services.ftp.isRunning,
                      child: const Icon(Icons.dns)),
                  label: 'FTP'),
              NavigationDestination(
                  icon: Icon(Icons.settings_outlined),
                  selectedIcon: Icon(Icons.settings),
                  label: tr('Instellingen')),
            ],
          ),
        ),
      ),
    );
  }
}
