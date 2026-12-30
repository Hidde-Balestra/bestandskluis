import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:intl/intl.dart';

import '../app_services.dart';
import '../services/vault_security.dart';
import 'dialogs.dart';
import 'vault_unlock.dart';
import '../l10n/tr.dart';

/// Instellingen voor een nieuwe kluis.
typedef VaultOptions = ({bool names, bool folders});

/// Vraagt of ook bestands- en mapnamen versleuteld moeten worden. Null =
/// geannuleerd.
Future<VaultOptions?> askEncryptNames(BuildContext context) {
  var names = true;
  var folders = true;
  return showDialog<VaultOptions>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => AlertDialog(
        title: Text(tr('Kluisinstellingen')),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Ook bestandsnamen versleutelen')),
            subtitle: Text(
                tr('Zonder wachtwoord is dan ook niet te zien hoe bestanden heten. Namen mogen maximaal ongeveer 150 tekens zijn.')),
            value: names,
            onChanged: (v) => setState(() {
              names = v;
              if (!v) folders = false;
            }),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Ook mapnamen versleutelen')),
            subtitle: Text(
                tr('Ook de namen van mappen in de kluis zijn dan onleesbaar.')),
            value: folders,
            onChanged: names ? (v) => setState(() => folders = v) : null,
          ),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('Annuleren'))),
          FilledButton(
              onPressed: () =>
                  Navigator.pop(ctx, (names: names, folders: folders)),
              child: Text(tr('Volgende'))),
        ],
      ),
    ),
  );
}

/// Maakt een nieuwe herstelcode en toont die.
Future<void> createAndShowRecoveryCode(
    BuildContext context, String root) async {
  final code = await runWithProgress(context, tr('Herstelcode maken…'),
      (_) => services.vaults.createRecoveryCode(root));
  if (code == null || !context.mounted) return;
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      icon: Icon(Icons.key),
      title: Text(tr('Herstelcode')),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(tr('Schrijf deze code op en bewaar hem op een veilige plek, niet op deze telefoon. Ben je je wachtwoord kwijt, dan kun je de kluis hiermee openen en een nieuw wachtwoord instellen. Een eerdere herstelcode werkt nu niet meer.')),
        SizedBox(height: 16),
        SelectableText(code,
            textAlign: TextAlign.center,
            style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 18,
                fontWeight: FontWeight.bold,
                letterSpacing: 1)),
      ]),
      actions: [
        TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: code));
              showMessage(ctx, tr('Gekopieerd — wis hem daarna uit je klembord'));
            },
            child: Text(tr('Kopiëren'))),
        FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('Ik heb hem bewaard'))),
      ],
    ),
  );
}

/// Wachtwoord van een (ontgrendelde) kluis wijzigen.
Future<bool> changeVaultPassword(BuildContext context, String root,
    {String? title}) async {
  final pw = await askPassword(context,
      title: title ?? tr('Nieuw wachtwoord'), repeat: true);
  if (pw == null || !context.mounted) return false;
  final ok = await runWithProgress(context, tr('Wachtwoord wijzigen…'), (_) async {
    await services.vaults.changePassword(root, pw);
    return true;
  });
  if (ok == true && context.mounted) {
    showMessage(context, tr('Wachtwoord is gewijzigd'));
  }
  return ok == true;
}

/// Kluis openen met de herstelcode en daarna een nieuw wachtwoord instellen.
Future<bool> recoverVault(BuildContext context, String root) async {
  final code = await askText(context,
      title: tr('Herstelcode invoeren'), label: tr('XXXX-XXXX-…'), confirm: tr('Openen'));
  if (code == null || code.isEmpty || !context.mounted) return false;
  final ok = await runWithProgress(context, tr('Controleren…'),
      (_) => services.vaults.unlockWithRecoveryCode(root, code));
  if (!context.mounted) return false;
  if (ok != true) {
    if (ok == false) await registerFailedAttempt(root, method: 'herstelcode');
    if (context.mounted) showMessage(context, tr('Onjuiste herstelcode'));
    return false;
  }
  await services.known.add(root);
  await registerSuccess(root, 'herstelcode');
  if (!context.mounted) return true;
  await changeVaultPassword(context, root, title: tr('Stel een nieuw wachtwoord in'));
  return true;
}

/// Pincode instellen of wijzigen voor een (ontgrendelde) kluis.
Future<void> setupPin(BuildContext context, String root) async {
  final key = services.vaults.keyFor(root);
  if (key == null) return;
  final pin = await askPin(context,
      title: tr('Pincode instellen'),
      message: tr('Kies 4 tot 12 cijfers. Na {0} foute pogingen werkt de pincode niet meer en is het wachtwoord nodig.', [VaultSecurity.maxPinFailures]),
      repeat: true);
  if (pin == null || pin == askPinUsePassword || !context.mounted) return;
  final ok = await runWithProgress(context, tr('Pincode opslaan…'), (_) async {
    await services.security.setPin(root, pin, key);
    return true;
  });
  if (ok == true && context.mounted) {
    showMessage(context, tr('Pincode ingesteld'));
  }
}

Future<void> removePin(BuildContext context, String root) async {
  await services.security.removePin(root);
  if (context.mounted) showMessage(context, tr('Pincode verwijderd'));
}

Future<void> toggleTwoStep(BuildContext context, String root) async {
  final on = !await services.security.twoStep(root);
  if (on && !await services.biometric.available()) {
    if (context.mounted) {
      showMessage(context,
          tr('Stel eerst een schermvergrendeling (en vingerafdruk) in op je telefoon.'));
    }
    return;
  }
  await services.security.setTwoStep(root, on);
  if (context.mounted) {
    showMessage(
        context,
        on
            ? tr('Twee stappen aan: altijd eerst je vingerafdruk of telefoonslot, daarna je pincode of wachtwoord.')
            : tr('Twee stappen uit'));
  }
}

/// Logboek van ontgrendelpogingen van een kluis.
Future<void> showUnlockLog(BuildContext context, String root) async {
  final events = await services.security.log(root);
  if (!context.mounted) return;
  final fmt = DateFormat('d MMM yyyy HH:mm:ss', services.settings.language);
  String method(String m) => switch (m) {
        'vingerafdruk' => tr('Vingerafdruk'),
        'telefoonslot' => tr('Telefoonslot'),
        'pincode' => tr('Pincode'),
        'herstelcode' => tr('Herstelcode'),
        _ => tr('Wachtwoord'),
      };
  await Navigator.push(
    context,
    MaterialPageRoute(
      builder: (ctx) => Scaffold(
        appBar: AppBar(title: Text(tr('Ontgrendellogboek'))),
        body: events.isEmpty
            ? Center(child: Text(tr('Nog niets vastgelegd')))
            : ListView(children: [
                for (final e in events)
                  ListTile(
                    leading: Icon(
                        e.success ? Icons.lock_open : Icons.block,
                        color: e.success
                            ? Colors.green
                            : Theme.of(ctx).colorScheme.error),
                    title: Text(
                        '${method(e.method)} — ${e.success ? tr('geopend') : tr('mislukt')}'),
                    subtitle: Text(fmt.format(e.time)),
                  ),
              ]),
      ),
    ),
  );
}
