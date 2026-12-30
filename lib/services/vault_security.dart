import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../crypto/vault_crypto.dart';
import '../l10n/tr.dart';

/// Een regel in het ontgrendellogboek.
class UnlockEvent {
  UnlockEvent(this.time, this.method, this.success);
  final DateTime time;

  /// 'vingerafdruk', 'telefoonslot', 'wachtwoord', 'pincode', 'herstelcode'.
  final String method;
  final bool success;

  Map<String, dynamic> toJson() =>
      {'t': time.millisecondsSinceEpoch, 'm': method, 'ok': success};
  static UnlockEvent fromJson(Map<String, dynamic> j) => UnlockEvent(
      DateTime.fromMillisecondsSinceEpoch(j['t'] as int),
      j['m'] as String,
      j['ok'] == true);
}

/// Extra beveiliging per kluis: logboek, pincode, twee stappen en het tellen
/// van foute pogingen.
///
/// Logboek en pincode staan in de door de Android Keystore beschermde opslag
/// van de app (niet in de kluismap, dus niet in back-ups).
class VaultSecurity extends ChangeNotifier {
  VaultSecurity({FlutterSecureStorage? store, this.pinIterations = 210000})
      : _store = store ?? const FlutterSecureStorage();

  final FlutterSecureStorage _store;
  final int pinIterations;

  /// Na zoveel foute pincodes werkt de pincode niet meer (wachtwoord nodig).
  static const maxPinFailures = 5;

  static String _n(String root) => p.normalize(root);

  // --- Logboek ---------------------------------------------------------------

  Future<List<UnlockEvent>> log(String root) async {
    try {
      final raw = await _store.read(key: 'log:${_n(root)}');
      if (raw == null) return [];
      return (jsonDecode(raw) as List)
          .map((e) => UnlockEvent.fromJson(e as Map<String, dynamic>))
          .toList()
          .reversed
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> record(String root, String method, {required bool success}) async {
    try {
      final key = 'log:${_n(root)}';
      final raw = await _store.read(key: key);
      final list = raw == null ? <dynamic>[] : jsonDecode(raw) as List;
      list.add(UnlockEvent(DateTime.now(), method, success).toJson());
      while (list.length > 300) {
        list.removeAt(0);
      }
      await _store.write(key: key, value: jsonEncode(list));
    } catch (_) {}
  }

  Future<void> clearLog(String root) async {
    try {
      await _store.delete(key: 'log:${_n(root)}');
    } catch (_) {}
  }

  // --- Foute pogingen (blijven bewaard na een herstart) -----------------------

  Future<int> failures(String root) async =>
      (await SharedPreferences.getInstance()).getInt('fout:${_n(root)}') ?? 0;

  Future<int> addFailure(String root) async {
    final prefs = await SharedPreferences.getInstance();
    final n = (prefs.getInt('fout:${_n(root)}') ?? 0) + 1;
    await prefs.setInt('fout:${_n(root)}', n);
    return n;
  }

  Future<void> resetFailures(String root) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('fout:${_n(root)}');
  }

  // --- Twee stappen ------------------------------------------------------------

  Future<bool> twoStep(String root) async =>
      (await SharedPreferences.getInstance()).getBool('tweestaps:${_n(root)}') ??
      false;

  Future<void> setTwoStep(String root, bool on) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('tweestaps:${_n(root)}', on);
    notifyListeners();
  }

  // --- Pincode -----------------------------------------------------------------

  static final _pinAad = utf8.encode('bestandskluis-pincode-v1');

  Future<bool> hasPin(String root) async {
    try {
      return await _store.read(key: 'pin:${_n(root)}') != null;
    } catch (_) {
      return false;
    }
  }

  /// Bewaart de kluissleutel, ingepakt met een sleutel uit de pincode. De
  /// opslag is zelf ook door de Keystore beschermd; na [maxPinFailures]
  /// foute pincodes wordt de pincode gewist.
  Future<void> setPin(String root, String pin, SecretKey vaultKey) async {
    if (!RegExp(r'^\d{4,12}$').hasMatch(pin)) {
      throw ArgumentError(tr('Gebruik 4 tot 12 cijfers'));
    }
    final salt = VaultCrypto.randomBytes(16);
    final kek = await VaultCrypto.deriveKey(pin, salt, pinIterations);
    final box = await AesGcm.with256bits().encrypt(await vaultKey.extractBytes(),
        secretKey: kek, nonce: VaultCrypto.randomBytes(12), aad: _pinAad);
    await _store.write(
        key: 'pin:${_n(root)}',
        value: jsonEncode({
          'salt': base64.encode(salt),
          'it': pinIterations,
          'k': base64.encode(box.concatenation()),
        }));
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('pinfout:${_n(root)}');
    notifyListeners();
  }

  Future<void> removePin(String root) async {
    try {
      await _store.delete(key: 'pin:${_n(root)}');
    } catch (_) {}
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('pinfout:${_n(root)}');
    notifyListeners();
  }

  /// De kluissleutel bij een juiste pincode, anders null. Na te veel foute
  /// pincodes wordt de pincode gewist ([PinDisabled]).
  Future<List<int>?> unlockWithPin(String root, String pin) async {
    final raw = await _store.read(key: 'pin:${_n(root)}');
    if (raw == null) throw const PinDisabled();
    final m = jsonDecode(raw) as Map<String, dynamic>;
    final kek = await VaultCrypto.deriveKey(
        pin, base64.decode(m['salt'] as String), m['it'] as int);
    try {
      final box = SecretBox.fromConcatenation(base64.decode(m['k'] as String),
          nonceLength: 12, macLength: 16);
      final key = await AesGcm.with256bits()
          .decrypt(box, secretKey: kek, aad: _pinAad);
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('pinfout:${_n(root)}');
      return key;
    } on SecretBoxAuthenticationError {
      final prefs = await SharedPreferences.getInstance();
      final n = (prefs.getInt('pinfout:${_n(root)}') ?? 0) + 1;
      await prefs.setInt('pinfout:${_n(root)}', n);
      if (n >= maxPinFailures) {
        await removePin(root);
        throw const PinDisabled();
      }
      return null;
    }
  }

  /// Alles van een kluis vergeten (opgeheven of vernietigd).
  Future<void> forget(String root) async {
    await removePin(root);
    await clearLog(root);
    await resetFailures(root);
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('tweestaps:${_n(root)}');
  }
}

/// De pincode werkt niet (meer): te vaak fout of niet ingesteld.
class PinDisabled implements Exception {
  const PinDisabled();
}
