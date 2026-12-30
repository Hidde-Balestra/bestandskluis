import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'settings.dart';

/// Beveiligingsinstellingen per kluis. Ze zijn alleen te wijzigen vanuit
/// het instellingenscherm van een ontgrendelde kluis, zodat iemand met de
/// telefoon in handen de beveiliging niet kan uitzetten.
///
/// Zolang een kluis een instelling nog niet heeft, geldt de oude algemene
/// waarde (overstap van eerdere versies).
class VaultSettings extends ChangeNotifier {
  VaultSettings(this.legacy);

  /// Algemene instellingen van vóór v1.9 (alleen nog als startwaarde).
  final AppSettings legacy;
  SharedPreferences? _prefs;

  Future<void> load() async {
    _prefs = await SharedPreferences.getInstance();
    notifyListeners();
  }

  SharedPreferences get _p => _prefs!;
  static String _k(String root, String name) => 'kluis:${p.normalize(root)}:$name';

  bool _bool(String root, String name, bool fallback) =>
      _p.getBool(_k(root, name)) ?? fallback;

  Future<void> _setBool(String root, String name, bool v) async {
    await _p.setBool(_k(root, name), v);
    notifyListeners();
  }

  /// Ontgrendelen met vingerafdruk / telefoonslot.
  bool biometric(String root) => _bool(root, 'vingerafdruk', legacy.biometric);
  Future<void> setBiometric(String root, bool v) => _setBool(root, 'vingerafdruk', v);

  /// Minuten op de achtergrond voordat de kluis vergrendelt (0 = nooit).
  int autoLockMinutes(String root) =>
      _p.getInt(_k(root, 'autoVergrendel')) ?? legacy.autoLockMinutes;
  Future<void> setAutoLockMinutes(String root, int v) async {
    await _p.setInt(_k(root, 'autoVergrendel'), v);
    notifyListeners();
  }

  bool lockOnScreenOff(String root) =>
      _bool(root, 'schermUit', legacy.lockOnScreenOff);
  Future<void> setLockOnScreenOff(String root, bool v) =>
      _setBool(root, 'schermUit', v);

  bool lockOnFaceDown(String root) =>
      _bool(root, 'omgedraaid', legacy.lockOnFaceDown);
  Future<void> setLockOnFaceDown(String root, bool v) =>
      _setBool(root, 'omgedraaid', v);

  bool intruderPhoto(String root) =>
      _bool(root, 'indringersfoto', legacy.intruderPhoto);
  Future<void> setIntruderPhoto(String root, bool v) =>
      _setBool(root, 'indringersfoto', v);

  /// Wat er gebeurt na meer dan [AppSettings.failLimit] foute pogingen.
  FailAction failAction(String root) =>
      FailAction.values
          .where((a) => a.name == _p.getString(_k(root, 'naFouten')))
          .firstOrNull ??
      legacy.failAction;
  Future<void> setFailAction(String root, FailAction v) async {
    await _p.setString(_k(root, 'naFouten'), v.name);
    notifyListeners();
  }

  /// Alles van een kluis vergeten (opgeheven, vernietigd, hernoemd).
  Future<void> forget(String root) async {
    final prefix = 'kluis:${p.normalize(root)}:';
    for (final k in _p.getKeys().where((k) => k.startsWith(prefix)).toList()) {
      await _p.remove(k);
    }
    notifyListeners();
  }
}
