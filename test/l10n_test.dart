import 'dart:io';

import 'package:bestandskluis/l10n/en.dart';
import 'package:bestandskluis/l10n/tr.dart';
import 'package:flutter_test/flutter_test.dart';

/// Alle tr('…')-teksten in lib/ (bron-escapes omgezet zoals Dart dat doet).
Set<String> usedKeys() {
  final keys = <String>{};
  final re = RegExp(r"""\btr\(\s*(?:'((?:[^'\\]|\\.)*)'|"((?:[^"\\]|\\.)*)")""");
  for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
    if (!f.path.endsWith('.dart') || f.path.contains('l10n')) continue;
    for (final m in re.allMatches(f.readAsStringSync())) {
      final raw = m.group(1) ?? m.group(2)!;
      keys.add(raw
          .replaceAll(r"\'", "'")
          .replaceAll(r'\"', '"')
          .replaceAll(r'\n', '\n')
          .replaceAll(r'\$', r'$')
          .replaceAll(r'\\', '\\'));
    }
  }
  return keys;
}

void main() {
  test('elke tekst heeft een Engelse vertaling', () {
    final missing = usedKeys().where((k) => !en.containsKey(k)).toList()..sort();
    expect(missing, isEmpty, reason: 'Ontbrekend in lib/l10n/en.dart:\n${missing.join('\n')}');
  });

  test('plaatshouders kloppen', () {
    for (final e in en.entries) {
      final a = RegExp(r'\{\d+\}').allMatches(e.key).map((m) => m[0]).toSet();
      final b = RegExp(r'\{\d+\}').allMatches(e.value).map((m) => m[0]).toSet();
      expect(b, a, reason: e.key);
    }
  });

  test('tr: Engels standaard, Nederlands als optie', () {
    appLanguage = 'en';
    expect(tr('Kluis "{0}"', ['foto']), 'Vault "foto"');
    appLanguage = 'nl';
    expect(tr('Kluis "{0}"', ['foto']), 'Kluis "foto"');
    appLanguage = 'en';
  });
}
