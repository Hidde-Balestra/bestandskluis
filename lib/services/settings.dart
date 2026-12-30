import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// App-instellingen (bewaard in SharedPreferences).
class AppSettings extends ChangeNotifier {
  static const _biometricKey = 'instellingen.vingerafdruk';
  static const _autoLockKey = 'instellingen.autoVergrendelMinuten';
  static const _intruderKey = 'instellingen.indringersfoto';
  static const _secureScreenKey = 'instellingen.schermbeveiliging';
  static const _cameraVaultKey = 'instellingen.cameraNaarKluis';
  static const _cameraSinceKey = 'instellingen.cameraSinds';
  static const _sortKey = 'instellingen.sorteren';
  static const _stripKey = 'instellingen.exifVerwijderen';
  static const _screenOffKey = 'instellingen.vergrendelSchermUit';
  static const _faceDownKey = 'instellingen.vergrendelOmgedraaid';
  static const _lastVaultKey = 'instellingen.laatsteKluis';
  static const _slideKey = 'instellingen.diavoorstellingSeconden';
  static const _mutedKey = 'instellingen.videoGedempt';
  static const _failActionKey = 'instellingen.naFoutePogingen';
  static const _noMediaKey = 'instellingen.verbergVoorGalerij';
  static const _privateKbKey = 'instellingen.priveToetsenbord';
  static const _languageKey = 'instellingen.taal';

  /// Aantal foute pogingen waarna [failAction] wordt uitgevoerd.
  static const failLimit = 15;

  /// Keuzes voor automatisch vergrendelen; 0 = nooit.
  static const autoLockChoices = [1, 5, 15, 30, 0];

  late SharedPreferences _prefs;
  bool _biometric = false;
  int _autoLockMinutes = 5;
  bool _intruderPhoto = false;
  bool _secureScreen = true;
  String? _cameraVault;
  DateTime? _cameraSince;
  String _sort = 'naam';
  bool _stripMetadata = true;
  bool _lockOnScreenOff = false;
  bool _lockOnFaceDown = false;
  String? _lastVault;
  int _slideSeconds = 4;
  bool _videoMuted = false;
  FailAction _failAction = FailAction.none;
  bool _hideFromGallery = true;
  bool _privateKeyboard = true;
  String _language = 'en';

  /// Wat er gebeurt na meer dan [failLimit] foute pogingen.
  FailAction get failAction => _failAction;

  /// Onversleutelde downloads niet in de galerij (.nomedia).
  bool get hideFromGallery => _hideFromGallery;

  /// Toetsenbord mag getypte woorden niet onthouden.
  bool get privateKeyboard => _privateKeyboard;

  /// Taal van de app: 'en' (standaard) of 'nl'.
  String get language => _language;

  /// Video's zonder geluid afspelen (onthouden).
  bool get videoMuted => _videoMuted;

  /// Locatie en EXIF uit foto's halen bij delen.
  bool get stripMetadata => _stripMetadata;

  /// Kluizen vergrendelen zodra het scherm uitgaat.
  bool get lockOnScreenOff => _lockOnScreenOff;

  /// Kluizen vergrendelen als de telefoon met het scherm naar beneden ligt.
  bool get lockOnFaceDown => _lockOnFaceDown;

  /// Laatst ontgrendelde kluis (voor de widget).
  String? get lastVault => _lastVault;

  /// Seconden per foto in de diavoorstelling.
  int get slideSeconds => _slideSeconds;

  /// Kluizen met vingerafdruk ontgrendelen.
  bool get biometric => _biometric;

  /// Minuten op de achtergrond voordat kluizen vergrendelen; 0 = nooit.
  int get autoLockMinutes => _autoLockMinutes;

  /// Foto met de voorcamera bij herhaald verkeerd wachtwoord.
  bool get intruderPhoto => _intruderPhoto;

  /// Schermafbeeldingen blokkeren en app verbergen in "recente apps" zolang
  /// een kluis open is.
  bool get secureScreen => _secureScreen;

  /// Kluis waar nieuwe camerafoto's automatisch heen gaan (of null).
  String? get cameraVault => _cameraVault;

  /// Alleen foto's van na dit moment worden automatisch verplaatst.
  DateTime? get cameraSince => _cameraSince;

  /// Sortering in de bestandsbrowser: naam, datum, grootte (met "-" ervoor
  /// = aflopend).
  String get sort => _sort;

  Future<void> load() async {
    _prefs = await SharedPreferences.getInstance();
    _biometric = _prefs.getBool(_biometricKey) ?? false;
    _autoLockMinutes = _prefs.getInt(_autoLockKey) ?? 5;
    _intruderPhoto = _prefs.getBool(_intruderKey) ?? false;
    _secureScreen = _prefs.getBool(_secureScreenKey) ?? true;
    _cameraVault = _prefs.getString(_cameraVaultKey);
    final since = _prefs.getInt(_cameraSinceKey);
    _cameraSince =
        since == null ? null : DateTime.fromMillisecondsSinceEpoch(since);
    _sort = _prefs.getString(_sortKey) ?? 'naam';
    _stripMetadata = _prefs.getBool(_stripKey) ?? true;
    _lockOnScreenOff = _prefs.getBool(_screenOffKey) ?? false;
    _lockOnFaceDown = _prefs.getBool(_faceDownKey) ?? false;
    _lastVault = _prefs.getString(_lastVaultKey);
    _slideSeconds = _prefs.getInt(_slideKey) ?? 4;
    _videoMuted = _prefs.getBool(_mutedKey) ?? false;
    _failAction = FailAction.values
            .where((a) => a.name == _prefs.getString(_failActionKey))
            .firstOrNull ??
        FailAction.none;
    _hideFromGallery = _prefs.getBool(_noMediaKey) ?? true;
    _privateKeyboard = _prefs.getBool(_privateKbKey) ?? true;
    _language = _prefs.getString(_languageKey) ?? 'en';
    notifyListeners();
  }

  Future<void> setBiometric(bool value) async {
    _biometric = value;
    notifyListeners();
    await _prefs.setBool(_biometricKey, value);
  }

  Future<void> setAutoLockMinutes(int value) async {
    _autoLockMinutes = value;
    notifyListeners();
    await _prefs.setInt(_autoLockKey, value);
  }

  Future<void> setIntruderPhoto(bool value) async {
    _intruderPhoto = value;
    notifyListeners();
    await _prefs.setBool(_intruderKey, value);
  }

  Future<void> setSecureScreen(bool value) async {
    _secureScreen = value;
    notifyListeners();
    await _prefs.setBool(_secureScreenKey, value);
  }

  Future<void> setCameraVault(String? root) async {
    _cameraVault = root;
    if (root == null) {
      await _prefs.remove(_cameraVaultKey);
      await _prefs.remove(_cameraSinceKey);
      _cameraSince = null;
    } else {
      await _prefs.setString(_cameraVaultKey, root);
      _cameraSince = DateTime.now();
      await _prefs.setInt(_cameraSinceKey, _cameraSince!.millisecondsSinceEpoch);
    }
    notifyListeners();
  }

  Future<void> setCameraSince(DateTime t) async {
    _cameraSince = t;
    await _prefs.setInt(_cameraSinceKey, t.millisecondsSinceEpoch);
  }

  Future<void> setSort(String value) async {
    _sort = value;
    notifyListeners();
    await _prefs.setString(_sortKey, value);
  }

  Future<void> setStripMetadata(bool v) async {
    _stripMetadata = v;
    notifyListeners();
    await _prefs.setBool(_stripKey, v);
  }

  Future<void> setLockOnScreenOff(bool v) async {
    _lockOnScreenOff = v;
    notifyListeners();
    await _prefs.setBool(_screenOffKey, v);
  }

  Future<void> setLockOnFaceDown(bool v) async {
    _lockOnFaceDown = v;
    notifyListeners();
    await _prefs.setBool(_faceDownKey, v);
  }

  Future<void> setLastVault(String root) async {
    if (_lastVault == root) return;
    _lastVault = root;
    await _prefs.setString(_lastVaultKey, root);
  }

  Future<void> setSlideSeconds(int v) async {
    _slideSeconds = v;
    notifyListeners();
    await _prefs.setInt(_slideKey, v);
  }

  Future<void> setVideoMuted(bool v) async {
    _videoMuted = v;
    notifyListeners();
    await _prefs.setBool(_mutedKey, v);
  }

  Future<void> setFailAction(FailAction v) async {
    _failAction = v;
    notifyListeners();
    await _prefs.setString(_failActionKey, v.name);
  }

  Future<void> setHideFromGallery(bool v) async {
    _hideFromGallery = v;
    notifyListeners();
    await _prefs.setBool(_noMediaKey, v);
  }

  Future<void> setPrivateKeyboard(bool v) async {
    _privateKeyboard = v;
    notifyListeners();
    await _prefs.setBool(_privateKbKey, v);
  }

  Future<void> setLanguage(String v) async {
    _language = v;
    notifyListeners();
    await _prefs.setString(_languageKey, v);
  }
}

/// Wat er gebeurt na meer dan [AppSettings.failLimit] foute pogingen.
enum FailAction {
  /// Niets (standaard).
  none,

  /// Paniek: alles vergrendelen, sporen wissen, vingerafdruksleutels weg.
  panic,

  /// De kluis vernietigen (sleutel wissen, daarna de bestanden).
  destroy,
}
