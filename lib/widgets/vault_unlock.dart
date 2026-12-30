import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../app_services.dart';
import '../services/biometric_unlock.dart';
import '../services/media_server.dart';
import '../services/settings.dart';
import '../services/temp_files.dart';
import '../services/thumbnails.dart';
import '../services/vault_security.dart';
import 'dialogs.dart';
import 'vault_dialogs.dart';
import '../l10n/tr.dart';

/// Ontgrendelt de kluis [root].
///
/// - Normaal: eerst met de vingerafdruk (als die is ingesteld), anders met
///   de pincode of het wachtwoord.
/// - Met "twee stappen": altijd eerst de vingerafdruk of schermvergrendeling
///   van de telefoon, daarna de pincode of het wachtwoord.
Future<bool> unlockVault(BuildContext context, String root) async {
  final bio = services.biometric;
  final sec = services.security;
  final name = p.basename(root);
  var resaveBiometric = false;

  if (await sec.twoStep(root)) {
    if (!context.mounted) return false;
    final ok = await bio.authenticate(
        tr('Stap 1 van 2: bevestig dat jij het bent ("{0}")', [name]),
        biometricOnly: false);
    if (!ok) return false;
  } else if (services.vaultSettings.biometric(root) && bio.isEnrolled(root)) {
    final r = await bio.unlockKey(root, tr('Ontgrendel kluis "{0}"', [name]));
    final key = r.key;
    if (key != null) {
      if (await services.vaults.unlockWithKey(root, key)) {
        await registerSuccess(root,
            bio.modeOf(root) == BiometricMode.hardware ? 'vingerafdruk' : 'telefoonslot');
        if (context.mounted) await _succeeded(context, root);
        return true;
      }
      resaveBiometric = true; // kluis is opnieuw aangemaakt
    } else if (r.invalid) {
      resaveBiometric = true;
      if (context.mounted) {
        showMessage(context,
            tr('Je vingerafdrukken zijn gewijzigd. Voer één keer het wachtwoord in.'));
      }
    }
    if (!context.mounted) return false;
  }

  // Pincode (als ingesteld), anders het wachtwoord.
  var usePin = await sec.hasPin(root);
  while (true) {
    if (!context.mounted) return false;
    if (usePin) {
      final pin = await askPin(context, title: tr('Pincode'), message: name);
      if (!context.mounted) return false;
      if (pin == null) return false;
      if (pin == askPinUsePassword) {
        usePin = false;
        continue;
      }
      List<int>? master;
      try {
        master = await sec.unlockWithPin(root, pin);
      } on PinDisabled {
        if (context.mounted) {
          showMessage(context,
              tr('Te vaak een foute pincode. Gebruik je wachtwoord; je kunt daarna een nieuwe pincode instellen.'));
        }
        usePin = false;
        await registerFailedAttempt(root, method: 'pincode');
        continue;
      }
      if (master != null &&
          await services.vaults.unlockWithKey(root, SecretKey(master))) {
        await registerSuccess(root, 'pincode');
        if (context.mounted) await _succeeded(context, root);
        return true;
      }
      if (!context.mounted) return false;
      await registerFailedAttempt(root, method: 'pincode');
      if (context.mounted) showMessage(context, tr('Onjuiste pincode'));
      if (!services.vaults.isVaultRoot(root)) return false; // vernietigd
      continue;
    }

    final pw = await askPassword(context,
        title: tr('Kluis ontgrendelen'), message: name);
    if (pw == null || !context.mounted) return false;
    final ok = await runWithProgress(
        context, tr('Ontgrendelen…'), (_) => services.vaults.unlock(root, pw));
    if (!context.mounted) return ok == true;
    if (ok != true) {
      if (ok == false) {
        await registerFailedAttempt(root);
        if (context.mounted && services.vaults.isVaultRoot(root)) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(tr('Onjuist wachtwoord')),
            action: SnackBarAction(
                label: tr('Herstelcode'),
                onPressed: () => recoverVault(context, root)),
          ));
        }
      }
      return false;
    }
    if (resaveBiometric) await bio.removeKey(root);
    await registerSuccess(root, 'wachtwoord');
    if (!context.mounted) return true;
    await _succeeded(context, root);
    await rememberForBiometric(root);
    return true;
  }
}

Future<void> _succeeded(BuildContext context, String root) async {
  await services.known.add(root);
  await services.settings.setLastVault(root);
  final total = await services.intruders.unseenCount();
  if (!context.mounted) return;
  if (total > 0) {
    showMessage(context,
        tr('{0} mislukte ontgrendelpoging(en). Bekijk ze bij Instellingen → Mislukte pogingen.', [total]));
  }
}

/// Geslaagd: logboek bijwerken en de teller van foute pogingen op nul.
Future<void> registerSuccess(String root, String method) async {
  await services.security.record(root, method, success: true);
  await services.security.resetFailures(root);
}

/// Telt een mislukte poging (ook na een herstart). Bij de 3e (6e, …) wordt,
/// als dat is ingeschakeld, ongemerkt een foto met de voorcamera gemaakt.
/// Na meer dan [AppSettings.failLimit] pogingen volgt de ingestelde actie.
Future<void> registerFailedAttempt(String root,
    {String method = 'wachtwoord'}) async {
  final sec = services.security;
  final n = await sec.addFailure(root);
  await sec.record(root, method, success: false);
  final photo = services.vaultSettings.intruderPhoto(root) && n % 3 == 0;
  await services.intruders.record(p.basename(root), takePhoto: photo);
  if (n <= AppSettings.failLimit) return;
  switch (services.vaultSettings.failAction(root)) {
    case FailAction.none:
      return;
    case FailAction.panic:
      await panic();
    case FailAction.destroy:
      await destroyVault(root);
  }
}

/// Paniek: alles vergrendelen, alle sporen wissen (tijdelijke bestanden,
/// miniaturen, vingerafdruksleutels) en de app sluiten.
Future<void> panic() async {
  services.vaults.lockAll();
  MediaServer.instance.revokeAll();
  Thumbnails.clear();
  await Thumbnails.disk?.clear().catchError((_) {});
  await TempFiles.clearAll();
  await services.biometric.removeAll();
  await SystemNavigator.pop();
}

/// Vernietigt een kluis voorgoed (zie [VaultManager.destroy]).
Future<void> destroyVault(String root) async {
  await services.biometric.removeKey(root);
  await services.security.forget(root);
  await services.vaultSettings.forget(root);
  await services.known.remove(root);
  await services.vaults.destroy(root);
  Thumbnails.clear();
  await Thumbnails.disk?.clear().catchError((_) {});
}

/// Bewaart de sleutel van een ontgrendelde kluis voor de vingerafdruk, als
/// die optie aan staat.
Future<void> rememberForBiometric(String root) async {
  if (!services.vaultSettings.biometric(root)) return;
  final key = services.vaults.keyFor(root);
  if (key == null || services.biometric.isEnrolled(root)) return;
  try {
    await services.biometric.saveKey(root, key);
  } catch (_) {
    // Opslag niet beschikbaar: dan blijft alleen het wachtwoord werken.
  }
}

/// Bewaarde vingerafdruksleutel van [root] vergeten (kluis opgeheven,
/// hernoemd of verwijderd).
Future<void> forgetBiometric(String root) => services.biometric.removeKey(root);

/// Beschrijving van hoe een kluis met de vingerafdruk werkt.
String biometricModeLabel(BiometricMode? mode) => switch (mode) {
      BiometricMode.hardware => tr('Sleutel gebonden aan je vingerafdruk'),
      BiometricMode.credential =>
        tr('Sleutel gebonden aan de schermvergrendeling van je telefoon'),
      BiometricMode.app => tr('Ontgrendeling gecontroleerd door de app'),
      null => tr('Nog niet ingesteld'),
    };
