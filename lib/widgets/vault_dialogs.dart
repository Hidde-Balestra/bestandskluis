import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:intl/intl.dart';

import '../app_services.dart';
import '../services/vault_security.dart';
import 'dialogs.dart';
import 'vault_unlock.dart';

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
        title: const Text('Kluisinstellingen'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Ook bestandsnamen versleutelen'),
            subtitle: const Text(
                'Zonder wachtwoord is dan ook niet te zien hoe bestanden heten. '
                'Namen mogen maximaal ongeveer 150 tekens zijn.'),
            value: names,
            onChanged: (v) => setState(() {
              names = v;
              if (!v) folders = false;
            }),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Ook mapnamen versleutelen'),
            subtitle: const Text(
                'Ook de namen van mappen in de kluis zijn dan onleesbaar.'),
            value: folders,
            onChanged: names ? (v) => setState(() => folders = v) : null,
          ),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Annuleren')),
          FilledButton(
              onPressed: () =>
                  Navigator.pop(ctx, (names: names, folders: folders)),
              child: const Text('Volgende')),
        ],
      ),
    ),
  );
}

/// Maakt een nieuwe herstelcode en toont die.
Future<void> createAndShowRecoveryCode(
    BuildContext context, String root) async {
  final code = await runWithProgress(context, 'Herstelcode maken…',
      (_) => services.vaults.createRecoveryCode(root));
  if (code == null || !context.mounted) return;
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      icon: const Icon(Icons.key),
      title: const Text('Herstelcode'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        const Text('Schrijf deze code op en bewaar hem op een veilige plek, '
            'niet op deze telefoon. Ben je je wachtwoord kwijt, dan kun je de '
            'kluis hiermee openen en een nieuw wachtwoord instellen. '
            'Een eerdere herstelcode werkt nu niet meer.'),
        const SizedBox(height: 16),
        SelectableText(code,
            textAlign: TextAlign.center,
            style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 18,
                fontWeight: FontWeight.bold,
                letterSpacing: 1)),
      ]),
      actions: [
        TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: code));
              showMessage(ctx, 'Gekopieerd — wis hem daarna uit je klembord');
            },
            child: const Text('Kopiëren')),
        FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Ik heb hem bewaard')),
      ],
    ),
  );
}

/// Wachtwoord van een (ontgrendelde) kluis wijzigen.
Future<bool> changeVaultPassword(BuildContext context, String root,
    {String title = 'Nieuw wachtwoord'}) async {
  final pw = await askPassword(context, title: title, repeat: true);
  if (pw == null || !context.mounted) return false;
  final ok = await runWithProgress(context, 'Wachtwoord wijzigen…', (_) async {
    await services.vaults.changePassword(root, pw);
    return true;
  });
  if (ok == true && context.mounted) {
    showMessage(context, 'Wachtwoord is gewijzigd');
  }
  return ok == true;
}

/// Kluis openen met de herstelcode en daarna een nieuw wachtwoord instellen.
Future<bool> recoverVault(BuildContext context, String root) async {
  final code = await askText(context,
      title: 'Herstelcode invoeren', label: 'XXXX-XXXX-…', confirm: 'Openen');
  if (code == null || code.isEmpty || !context.mounted) return false;
  final ok = await runWithProgress(context, 'Controleren…',
      (_) => services.vaults.unlockWithRecoveryCode(root, code));
  if (!context.mounted) return false;
  if (ok != true) {
    if (ok == false) await registerFailedAttempt(root, method: 'herstelcode');
    if (context.mounted) showMessage(context, 'Onjuiste herstelcode');
    return false;
  }
  await services.known.add(root);
  await registerSuccess(root, 'herstelcode');
  if (!context.mounted) return true;
  await changeVaultPassword(context, root, title: 'Stel een nieuw wachtwoord in');
  return true;
}

/// Pincode instellen of wijzigen voor een (ontgrendelde) kluis.
Future<void> setupPin(BuildContext context, String root) async {
  final key = services.vaults.keyFor(root);
  if (key == null) return;
  final pin = await askPin(context,
      title: 'Pincode instellen',
      message: 'Kies 4 tot 12 cijfers. Na ${VaultSecurity.maxPinFailures} '
          'foute pogingen werkt de pincode niet meer en is het wachtwoord nodig.',
      repeat: true);
  if (pin == null || pin == askPinUsePassword || !context.mounted) return;
  final ok = await runWithProgress(context, 'Pincode opslaan…', (_) async {
    await services.security.setPin(root, pin, key);
    return true;
  });
  if (ok == true && context.mounted) {
    showMessage(context, 'Pincode ingesteld');
  }
}

Future<void> removePin(BuildContext context, String root) async {
  await services.security.removePin(root);
  if (context.mounted) showMessage(context, 'Pincode verwijderd');
}

Future<void> toggleTwoStep(BuildContext context, String root) async {
  final on = !await services.security.twoStep(root);
  if (on && !await services.biometric.available()) {
    if (context.mounted) {
      showMessage(context,
          'Stel eerst een schermvergrendeling (en vingerafdruk) in op je telefoon.');
    }
    return;
  }
  await services.security.setTwoStep(root, on);
  if (context.mounted) {
    showMessage(
        context,
        on
            ? 'Twee stappen aan: altijd eerst je vingerafdruk of telefoonslot, '
                'daarna je pincode of wachtwoord.'
            : 'Twee stappen uit');
  }
}

/// Logboek van ontgrendelpogingen van een kluis.
Future<void> showUnlockLog(BuildContext context, String root) async {
  final events = await services.security.log(root);
  if (!context.mounted) return;
  final fmt = DateFormat('d MMM yyyy HH:mm:ss', services.settings.language);
  String method(String m) => switch (m) {
        'vingerafdruk' => 'Vingerafdruk',
        'telefoonslot' => 'Telefoonslot',
        'pincode' => 'Pincode',
        'herstelcode' => 'Herstelcode',
        _ => 'Wachtwoord',
      };
  await Navigator.push(
    context,
    MaterialPageRoute(
      builder: (ctx) => Scaffold(
        appBar: AppBar(title: const Text('Ontgrendellogboek')),
        body: events.isEmpty
            ? const Center(child: Text('Nog niets vastgelegd'))
            : ListView(children: [
                for (final e in events)
                  ListTile(
                    leading: Icon(
                        e.success ? Icons.lock_open : Icons.block,
                        color: e.success
                            ? Colors.green
                            : Theme.of(ctx).colorScheme.error),
                    title: Text(
                        '${method(e.method)} — ${e.success ? 'geopend' : 'mislukt'}'),
                    subtitle: Text(fmt.format(e.time)),
                  ),
              ]),
      ),
    ),
  );
}
