import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'system_bridge.dart';
import '../l10n/tr.dart';

/// Hoe de sleutel van een kluis voor snel ontgrendelen is bewaard.
enum BiometricMode {
  /// In een Keystore-sleutel die Android alleen na een geslaagde
  /// vingerafdrukscan vrijgeeft (Android 9+). Een nieuw toegevoegde
  /// vingerafdruk maakt de sleutel ongeldig.
  hardware,

  /// In een Keystore-sleutel die Android vrijgeeft na de schermvergrendeling
  /// van de telefoon (vingerafdruk of pincode/patroon). Voor als apps geen
  /// vingerafdruk krijgen, zoals in de privéruimte op sommige toestellen.
  credential,

  /// In Keystore-beschermde opslag; de app vraagt de vingerafdruk of
  /// schermvergrendeling. Alleen als de andere twee niet werken.
  app,
}

/// Uitkomst van ontgrendelen met de vingerafdruk.
class BiometricResult {
  const BiometricResult(SecretKey this.key) : invalid = false;
  const BiometricResult.canceled()
      : key = null,
        invalid = false;
  const BiometricResult.invalid()
      : key = null,
        invalid = true;

  final SecretKey? key;

  /// De bewaarde sleutel is niet meer bruikbaar; opnieuw aanmelden nodig.
  final bool invalid;
}

/// Kluizen ontgrendelen met de vingerafdruk (of, als Android die niet aan
/// apps geeft, met de schermvergrendeling van de telefoon).
///
/// Na een ontgrendeling met wachtwoord wordt de kluissleutel (niet het
/// wachtwoord) bewaard, bij voorkeur in een Keystore-sleutel die Android pas
/// na verificatie vrijgeeft: zonder scan of pincode kan zelfs de app de
/// sleutel niet lezen.
class BiometricUnlock extends ChangeNotifier {
  static const _prefix = 'kluissleutel:';
  static const _modesKey = 'vingerafdruk.modi';

  final _auth = LocalAuthentication();

  /// Terugval-opslag (geen verificatie nodig om te lezen).
  final _soft = const FlutterSecureStorage();

  /// Aan de vingerafdruk gebonden opslag.
  FlutterSecureStorage get _hard => FlutterSecureStorage(
    aOptions: AndroidOptions.biometric(
      enforceBiometrics: true,
      requireBiometricsPerOperation: true,
      biometricType: AndroidBiometricType.strongBiometricOnly,
      storageNamespace: 'kluissleutels_vingerafdruk',
      biometricPromptTitle: tr('Kluis ontgrendelen'),
      biometricPromptSubtitle: tr('Gebruik je vingerafdruk'),
      biometricPromptNegativeButton: tr('Wachtwoord gebruiken'),
    ),
  );

  /// Aan de schermvergrendeling (vingerafdruk of pincode) gebonden opslag.
  FlutterSecureStorage get _cred => FlutterSecureStorage(
    aOptions: AndroidOptions.biometric(
      enforceBiometrics: true,
      requireBiometricsPerOperation: true,
      biometricType: AndroidBiometricType.biometricOrDeviceCredential,
      storageNamespace: 'kluissleutels_schermslot',
      biometricPromptTitle: tr('Kluis ontgrendelen'),
      biometricPromptSubtitle: tr('Gebruik de ontgrendeling van je telefoon'),
      biometricPromptNegativeButton: tr('Wachtwoord gebruiken'),
    ),
  );

  Map<String, BiometricMode> _modes = {};

  /// Kluizen waarvan een sleutel voor snel ontgrendelen is bewaard.
  Set<String> get enrolled => _modes.keys.toSet();

  static String _norm(String root) => p.normalize(root);
  static String _id(String root) => '$_prefix${_norm(root)}';

  bool isEnrolled(String root) => _modes.containsKey(_norm(root));
  BiometricMode? modeOf(String root) => _modes[_norm(root)];

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_modesKey);
    _modes = {};
    if (raw != null) {
      (jsonDecode(raw) as Map<String, dynamic>).forEach((k, v) {
        _modes[k] = BiometricMode.values
                .where((m) => m.name == v)
                .firstOrNull ??
            BiometricMode.app;
      });
    } else {
      // Overstap van v1.2: sleutels in de gewone opslag.
      try {
        final all = await _soft.readAll();
        for (final k in all.keys) {
          if (k.startsWith(_prefix)) {
            _modes[k.substring(_prefix.length)] = BiometricMode.app;
          }
        }
      } catch (_) {}
      await _saveModes();
    }
    notifyListeners();
  }

  Future<void> _saveModes() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        _modesKey, jsonEncode(_modes.map((k, v) => MapEntry(k, v.name))));
  }

  /// Of sterke biometrie (vingerafdruk) voor apps beschikbaar is.
  Future<bool> strongAvailable() async {
    final s = await SystemBridge.biometricStatus();
    if (s.containsKey('sterk')) return s['sterk'] == 0;
    try {
      return (await _auth.getAvailableBiometrics()).isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Of snel ontgrendelen kan: met vingerafdruk, of anders met de
  /// schermvergrendeling van de telefoon.
  Future<bool> available() async {
    try {
      if (await strongAvailable()) return true;
      return await _auth.isDeviceSupported();
    } catch (_) {
      return false;
    }
  }

  /// Systeemprompt: vingerafdruk, of (zonder [biometricOnly]) ook de
  /// schermvergrendeling.
  Future<bool> authenticate(String reason, {bool biometricOnly = true}) async {
    try {
      return await _auth.authenticate(
        localizedReason: reason,
        biometricOnly: biometricOnly,
        persistAcrossBackgrounding: true,
      );
    } catch (_) {
      return false;
    }
  }

  /// Bewaart de sleutel; vraagt daarbij om verificatie. Probeert eerst de
  /// vingerafdruk, dan de schermvergrendeling, dan de terugval.
  Future<BiometricMode> saveKey(String root, SecretKey key) async {
    final value = base64.encode(await key.extractBytes());
    BiometricMode? mode;
    if (await strongAvailable()) {
      try {
        await _hard.write(key: _id(root), value: value);
        mode = BiometricMode.hardware;
      } catch (_) {}
    }
    if (mode == null) {
      try {
        await _cred.write(key: _id(root), value: value);
        mode = BiometricMode.credential;
      } catch (_) {}
    }
    if (mode == null) {
      await _soft.write(key: _id(root), value: value);
      mode = BiometricMode.app;
    }
    // Oude kopieën in andere opslag opruimen.
    if (mode != BiometricMode.hardware) {
      await _hard.delete(key: _id(root)).catchError((_) {});
    }
    if (mode != BiometricMode.credential) {
      await _cred.delete(key: _id(root)).catchError((_) {});
    }
    if (mode != BiometricMode.app) {
      await _soft.delete(key: _id(root)).catchError((_) {});
    }
    _modes[_norm(root)] = mode;
    await _saveModes();
    notifyListeners();
    return mode;
  }

  /// Leest de sleutel na verificatie.
  Future<BiometricResult> unlockKey(String root, String reason) async {
    final mode = modeOf(root);
    if (mode == null) return const BiometricResult.invalid();
    try {
      final String? v;
      switch (mode) {
        case BiometricMode.hardware:
          v = await _hard.read(key: _id(root));
        case BiometricMode.credential:
          v = await _cred.read(key: _id(root));
        case BiometricMode.app:
          if (!await authenticate(reason, biometricOnly: false)) {
            return const BiometricResult.canceled();
          }
          v = await _soft.read(key: _id(root));
      }
      // Geen waarde: de Keystore-sleutel is ongeldig geworden (bijv. een
      // nieuwe vingerafdruk of schermvergrendeling) en de opslag is gewist.
      if (v == null) return const BiometricResult.invalid();
      return BiometricResult(SecretKey(base64.decode(v)));
    } catch (e) {
      final s = e.toString().toLowerCase();
      if (s.contains('invalidated') || s.contains('permanently')) {
        return const BiometricResult.invalid();
      }
      return const BiometricResult.canceled();
    }
  }

  Future<void> removeKey(String root) async {
    await _hard.delete(key: _id(root)).catchError((_) {});
    await _cred.delete(key: _id(root)).catchError((_) {});
    await _soft.delete(key: _id(root)).catchError((_) {});
    _modes.remove(_norm(root));
    await _saveModes();
    notifyListeners();
  }

  static Future<String?> _probe(FlutterSecureStorage s) async {
    const id = 'vingerafdruk-test';
    try {
      await s.write(key: id, value: 'ok');
      final v = await s.read(key: id);
      await s.delete(key: id).catchError((_) {});
      return v == 'ok' ? null : tr('Testwaarde kwam niet terug');
    } catch (e) {
      await s.delete(key: id).catchError((_) {});
      return '$e';
    }
  }

  /// Proef met de vingerafdruk-gebonden opslag; null = werkt.
  Future<String?> selfTest() => _probe(_hard);

  /// Proef met de aan de schermvergrendeling gebonden opslag; null = werkt.
  Future<String?> selfTestCredential() => _probe(_cred);

  /// Alle bewaarde kluissleutels wissen.
  Future<void> removeAll() async {
    for (final root in _modes.keys.toList()) {
      await removeKey(root);
    }
  }
}
