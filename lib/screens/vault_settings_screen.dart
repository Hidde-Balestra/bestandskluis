import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../app_services.dart';
import '../l10n/tr.dart';
import '../services/camera_mover.dart';
import '../services/intruders.dart';
import '../services/settings.dart';
import '../widgets/dialogs.dart';
import '../widgets/vault_dialogs.dart';
import '../widgets/vault_unlock.dart';

/// Opent de instellingen van een kluis (alleen als die ontgrendeld is).
Future<void> openVaultSettings(BuildContext context, String root) async {
  if (!services.vaults.isUnlocked(root)) {
    if (!await unlockVault(context, root) || !context.mounted) return;
  }
  await Navigator.push(context,
      MaterialPageRoute(builder: (_) => VaultSettingsScreen(root: root)));
}

/// Beveiligingsinstellingen van één kluis. Alleen bereikbaar en te wijzigen
/// zolang de kluis ontgrendeld is; vergrendelt de kluis, dan sluit het scherm.
class VaultSettingsScreen extends StatefulWidget {
  const VaultSettingsScreen({super.key, required this.root});
  final String root;

  @override
  State<VaultSettingsScreen> createState() => _VaultSettingsScreenState();
}

class _VaultSettingsScreenState extends State<VaultSettingsScreen> {
  String get root => widget.root;
  bool _hasPin = false;
  bool _twoStep = false;

  @override
  void initState() {
    super.initState();
    services.vaults.addListener(_onVaults);
    _loadSecurity();
  }

  @override
  void dispose() {
    services.vaults.removeListener(_onVaults);
    super.dispose();
  }

  void _onVaults() {
    // Vergrendeld (bijv. automatisch): scherm meteen sluiten.
    if (!services.vaults.isUnlocked(root) && mounted) Navigator.pop(context);
  }

  Future<void> _loadSecurity() async {
    final pin = await services.security.hasPin(root);
    final two = await services.security.twoStep(root);
    if (mounted) {
      setState(() {
        _hasPin = pin;
        _twoStep = two;
      });
    }
  }

  // --- Ontgrendelen ---------------------------------------------------------

  Future<void> _toggleBiometric(bool on) async {
    final vs = services.vaultSettings;
    if (!on) {
      await vs.setBiometric(root, false);
      await forgetBiometric(root);
      return;
    }
    if (!await services.biometric.available()) {
      if (mounted) {
        showMessage(context,
            tr('Er is geen schermvergrendeling ingesteld. Stel eerst een pincode en vingerafdruk in bij de Android-instellingen.'));
      }
      return;
    }
    await vs.setBiometric(root, true);
    await rememberForBiometric(root); // vraagt om vingerafdruk/telefoonslot
    if (mounted) setState(() {});
  }

  // --- Vergrendelen -----------------------------------------------------------

  static String autoLockLabel(int m) => switch (m) {
        0 => tr('Nooit'),
        1 => tr('Na 1 minuut op de achtergrond'),
        _ => tr('Na {0} minuten op de achtergrond', [m]),
      };

  Future<void> _chooseAutoLock() async {
    final vs = services.vaultSettings;
    final v = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(tr('Automatisch vergrendelen')),
        children: [
          RadioGroup<int>(
            groupValue: vs.autoLockMinutes(root),
            onChanged: (v) => Navigator.pop(ctx, v),
            child: Column(children: [
              for (final m in AppSettings.autoLockChoices)
                RadioListTile<int>(value: m, title: Text(autoLockLabel(m))),
            ]),
          ),
        ],
      ),
    );
    if (v != null) await vs.setAutoLockMinutes(root, v);
  }

  // --- Bescherming ------------------------------------------------------------

  Future<void> _chooseFailAction() async {
    final vs = services.vaultSettings;
    final v = await showDialog<FailAction>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(tr('Na meer dan {0} foute pogingen', [AppSettings.failLimit])),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(tr(
                'Telt foute wachtwoorden, pincodes en herstelcodes per kluis, ook na een herstart. Een geslaagde ontgrendeling zet de teller op nul.')),
          ),
          RadioGroup<FailAction>(
            groupValue: vs.failAction(root),
            onChanged: (v) => Navigator.pop(ctx, v),
            child: Column(children: [
              RadioListTile(value: FailAction.none, title: Text(tr('Niets doen'))),
              RadioListTile(
                  value: FailAction.panic,
                  title: Text(tr('Paniek')),
                  subtitle: Text(tr(
                      'Alle kluizen op slot, miniaturen en tijdelijke bestanden gewist, vingerafdruksleutels verwijderd, app sluit'))),
              RadioListTile(
                  value: FailAction.destroy,
                  title: Text(tr('Kluis vernietigen')),
                  subtitle: Text(tr(
                      'De kluis wordt voorgoed onleesbaar en verwijderd. Ook met het juiste wachtwoord of de herstelcode is er daarna niets meer van terug te halen (alleen uit een back-up).'))),
            ]),
          ),
        ],
      ),
    );
    if (v == null || !mounted) return;
    if (v == FailAction.destroy) {
      final ok = await confirmDialog(context,
          title: tr('Weet je het zeker?'),
          message: tr(
              'Na meer dan {0} foute pogingen wordt de kluis definitief vernietigd. Zorg voor een back-up van wat je niet kwijt wilt.',
              [AppSettings.failLimit]),
          confirm: tr('Aanzetten'),
          destructive: true);
      if (!ok) return;
    }
    await vs.setFailAction(root, v);
  }

  static String failLabel(FailAction a) => switch (a) {
        FailAction.none => tr('Niets doen'),
        FailAction.panic => tr(
            'Paniek: alles vergrendelen, sporen en vingerafdruksleutels wissen, app sluiten'),
        FailAction.destroy => tr('De kluis voorgoed vernietigen'),
      };

  Future<void> _toggleIntruder(bool on) async {
    if (on && !await Intruders.requestCamera()) {
      if (mounted) showMessage(context, tr('Camera-toestemming is nodig'));
      return;
    }
    await services.vaultSettings.setIntruderPhoto(root, on);
  }

  // --- Overig -----------------------------------------------------------------

  Future<void> _toggleCamera(bool on) async {
    final s = services.settings;
    if (on) {
      await s.setCameraVault(root);
      if (!mounted) return;
      showMessage(
          context,
          tr('Foto\'s en video\'s die je vanaf nu maakt gaan naar "{0}" zodra je de app opent en de kluis ontgrendeld is.',
              [p.basename(root)]));
      await CameraMover.run();
    } else if (p.equals(s.cameraVault ?? '', root)) {
      await s.setCameraVault(null);
    }
  }

  Future<void> _toggleBackup(bool on) async {
    final b = services.backup;
    final list = {...b.vaults};
    on ? list.add(root) : list.removeWhere((v) => p.equals(v, root));
    await b.save(vaults: list.toList());
  }

  Widget _header(String text) => ListTile(
      dense: true,
      title: Text(text,
          style: TextStyle(
              color: Theme.of(context).colorScheme.primary,
              fontWeight: FontWeight.w600)));

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(tr('Kluisinstellingen'))),
      body: ListenableBuilder(
        listenable: Listenable.merge([
          services.vaultSettings,
          services.settings,
          services.biometric,
          services.backup,
          services.security,
        ]),
        builder: (context, _) {
          final vs = services.vaultSettings;
          final bioOn = vs.biometric(root);
          return ListView(children: [
            ListTile(
              leading: const Icon(Icons.lock_open),
              title: Text(p.basename(root),
                  style: Theme.of(context).textTheme.titleMedium),
              subtitle: Text(tr(
                  'Deze instellingen gelden alleen voor deze kluis en zijn alleen te wijzigen zolang hij ontgrendeld is.')),
            ),
            _header(tr('Ontgrendelen')),
            SwitchListTile(
              secondary: const Icon(Icons.fingerprint),
              title: Text(tr('Ontgrendelen met vingerafdruk')),
              subtitle: Text(bioOn
                  ? biometricModeLabel(services.biometric.modeOf(root))
                  : tr('Uit')),
              value: bioOn,
              onChanged: _toggleBiometric,
            ),
            ListTile(
              leading: const Icon(Icons.pin_outlined),
              title: Text(_hasPin ? tr('Pincode wijzigen') : tr('Pincode instellen')),
              subtitle: Text(tr('Snel ontgrendelen met cijfers')),
              onTap: () async {
                await setupPin(context, root);
                await _loadSecurity();
              },
            ),
            if (_hasPin)
              ListTile(
                leading: const Icon(Icons.backspace_outlined),
                title: Text(tr('Pincode verwijderen')),
                onTap: () async {
                  await removePin(context, root);
                  await _loadSecurity();
                },
              ),
            SwitchListTile(
              secondary: const Icon(Icons.security),
              title: Text(tr('Twee stappen vereisen')),
              subtitle: Text(tr(
                  'Altijd eerst vingerafdruk of telefoonslot, daarna pincode of wachtwoord')),
              value: _twoStep,
              onChanged: (_) async {
                await toggleTwoStep(context, root);
                await _loadSecurity();
              },
            ),
            ListTile(
              leading: const Icon(Icons.password),
              title: Text(tr('Wachtwoord wijzigen')),
              onTap: () => changeVaultPassword(context, root),
            ),
            ListTile(
              leading: const Icon(Icons.key),
              title: Text(tr('Herstelcode maken')),
              onTap: () => createAndShowRecoveryCode(context, root),
            ),
            ListTile(
              leading: const Icon(Icons.history),
              title: Text(tr('Ontgrendellogboek')),
              onTap: () => showUnlockLog(context, root),
            ),
            _header(tr('Vergrendelen')),
            ListTile(
              leading: const Icon(Icons.timer_outlined),
              title: Text(tr('Automatisch vergrendelen')),
              subtitle: Text(autoLockLabel(vs.autoLockMinutes(root)) +
                  (vs.autoLockMinutes(root) == 0
                      ? ''
                      : tr(' (niet zolang de FTP-server draait)'))),
              onTap: _chooseAutoLock,
            ),
            SwitchListTile(
              secondary: const Icon(Icons.screen_lock_portrait_outlined),
              title: Text(tr('Vergrendelen als het scherm uitgaat')),
              value: vs.lockOnScreenOff(root),
              onChanged: (v) => vs.setLockOnScreenOff(root, v),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.flip_to_back),
              title: Text(tr('Vergrendelen bij omdraaien')),
              subtitle: Text(tr(
                  'Leg de telefoon met het scherm naar beneden en de kluis gaat op slot')),
              value: vs.lockOnFaceDown(root),
              onChanged: (v) => vs.setLockOnFaceDown(root, v),
            ),
            _header(tr('Bescherming')),
            ListTile(
              leading: const Icon(Icons.gpp_maybe_outlined),
              title: Text(tr('Na meer dan {0} foute pogingen', [AppSettings.failLimit])),
              subtitle: Text(failLabel(vs.failAction(root))),
              onTap: _chooseFailAction,
            ),
            SwitchListTile(
              secondary: const Icon(Icons.no_photography_outlined),
              title: Text(tr('Indringersfoto')),
              subtitle: Text(tr(
                  'Na 3 verkeerde wachtwoorden wordt ongemerkt een foto met de voorcamera gemaakt en versleuteld bewaard')),
              value: vs.intruderPhoto(root),
              onChanged: _toggleIntruder,
            ),
            _header(tr('Overig')),
            SwitchListTile(
              secondary: const Icon(Icons.photo_camera_outlined),
              title: Text(tr('Nieuwe camerafoto\'s naar deze kluis')),
              subtitle: Text(tr('Als de app open is en de kluis ontgrendeld')),
              value: p.equals(services.settings.cameraVault ?? '', root),
              onChanged: _toggleCamera,
            ),
            SwitchListTile(
              secondary: const Icon(Icons.backup_outlined),
              title: Text(tr('Meenemen in de back-up')),
              subtitle: Text(services.backup.connection == null
                  ? tr('Stel eerst een back-upserver in bij Instellingen')
                  : tr('Alleen versleutelde bestanden worden verstuurd; de kluis hoeft niet open te zijn')),
              value: services.backup.vaults.any((v) => p.equals(v, root)),
              onChanged: _toggleBackup,
            ),
            const SizedBox(height: 24),
          ]);
        },
      ),
    );
  }
}
