import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../app_services.dart';
import '../services/memory_files.dart';
import '../services/metadata_strip.dart';
import '../services/secure_share.dart';
import '../services/temp_files.dart';
import 'dialogs.dart';
import '../l10n/tr.dart';

/// Deelt [files] als beveiligd HTML-pakket met een eenmalig wachtwoord.
/// De inhoud wordt in het geheugen ontsleuteld (kluis) en versleuteld; er
/// komt niets onversleuteld op schijf.
Future<void> secureShareFiles(BuildContext context, List<File> files) async {
  if (files.isEmpty) return;
  final password = SecureShare.newPassword();
  final result = await runWithProgress(context, tr('Beveiligd pakket maken…'),
      (update) async {
    final contents = <String, List<int>>{};
    var total = 0;
    for (final f in files) {
      final name = services.vaults.displayName(f.path);
      update(name);
      var bytes = await MemoryFiles.readBytes(f, services.ops.keyForFile(f));
      if (TempFiles.stripMetadata && MetadataStrip.supports(name)) {
        try {
          bytes = await MetadataStrip.strip(bytes);
        } catch (_) {}
      }
      total += bytes.length;
      if (total > SecureShare.maxBytes) {
        throw StateError(tr('Samen te groot voor deze manier van delen (max. 50 MB)'));
      }
      var unique = name;
      for (var i = 1; contents.containsKey(unique); i++) {
        unique = '${p.basenameWithoutExtension(name)} ($i)${p.extension(name)}';
      }
      contents[unique] = bytes;
    }
    final single = contents.length == 1;
    final fileName = single ? contents.keys.first : 'Bestanden.zip';
    final data = single ? contents.values.first : SecureShare.zip(contents);
    update(tr('Versleutelen…'));
    final html = await SecureShare.buildHtml(
        data: data,
        fileName: fileName,
        password: password,
        language: services.settings.language);
    return (name: '${p.basenameWithoutExtension(fileName)}.beveiligd.html', html: html);
  });
  if (result == null || !context.mounted) return;

  // Eerst het wachtwoord laten zien: dat moet apart worden verstuurd.
  final go = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      icon: const Icon(Icons.key),
      title: Text(tr('Wachtwoord voor de ontvanger')),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(
            tr('Stuur het bestand en dit wachtwoord via twee verschillende kanalen, bijvoorbeeld het bestand via WhatsApp en het wachtwoord via sms of telefonisch. De ontvanger opent het bestand in een browser; er is geen app of account nodig.')),
        const SizedBox(height: 16),
        SelectableText(password,
            textAlign: TextAlign.center,
            style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 20,
                fontWeight: FontWeight.bold,
                letterSpacing: 1)),
      ]),
      actions: [
        TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: password));
              showMessage(ctx, tr('Gekopieerd'));
            },
            child: Text(tr('Kopiëren'))),
        TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Annuleren'))),
        FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Bestand delen'))),
      ],
    ),
  );
  if (go != true) return;
  await TempFiles.shareGenerated(result.name, utf8.encode(result.html));
}
