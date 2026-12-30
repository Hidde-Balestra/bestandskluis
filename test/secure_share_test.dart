import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:bestandskluis/services/secure_share.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('wachtwoord: 16 tekens, groepjes van 4, geen verwarrende tekens', () {
    final pw = SecureShare.newPassword();
    expect(pw, matches(RegExp(r'^([A-HJ-NP-Z2-9]{4}-){3}[A-HJ-NP-Z2-9]{4}$')));
    expect(SecureShare.newPassword(), isNot(pw));
  });

  test('HTML-pakket: openen met het juiste wachtwoord, niet met een fout', () async {
    final data = utf8.encode('Geheime notitie ' * 100);
    final pw = SecureShare.newPassword();
    final html = await SecureShare.buildHtml(
        data: data,
        fileName: 'notitie </script> & co.txt',
        password: pw,
        iterations: 1000);
    // Geen leesbare inhoud in het bestand.
    expect(html, isNot(contains('Geheime notitie')));
    expect(html, contains('crypto.subtle'));
    // De bestandsnaam breekt het script niet af.
    expect('</script>'.allMatches(html).length, 3);

    final opened = await SecureShare.open(html, pw);
    expect(opened.data, data);
    expect(opened.name, 'notitie </script> & co.txt');
    await expectLater(SecureShare.open(html, 'FOUT-FOUT-FOUT-FOUT'),
        throwsA(isA<SecretBoxAuthenticationError>()));
  });

  test('meerdere bestanden als zip', () {
    final z = SecureShare.zip({'a.txt': utf8.encode('A'), 'b.txt': utf8.encode('B')});
    final a = ZipDecoder().decodeBytes(z);
    expect(a.files.map((f) => f.name), ['a.txt', 'b.txt']);
  });

  test('te groot wordt geweigerd', () async {
    await expectLater(
        SecureShare.buildHtml(
            data: List.filled(SecureShare.maxBytes + 1, 0),
            fileName: 'x',
            password: 'p',
            iterations: 1000),
        throwsStateError);
  });
}
