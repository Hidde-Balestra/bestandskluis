import 'package:bestandskluis/crypto/vault_crypto.dart';
import 'package:bestandskluis/services/vault_security.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late VaultSecurity sec;
  const root = '/opslag/Kluizen/foto';

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    sec = VaultSecurity(pinIterations: 1000);
  });

  test('pincode: juist, fout, en na 5 keer fout uitgeschakeld', () async {
    final master = VaultCrypto.randomBytes(32);
    expect(await sec.hasPin(root), isFalse);
    await expectLater(sec.setPin(root, '12a', SecretKey(master)), throwsArgumentError);
    await sec.setPin(root, '482915', SecretKey(master));
    expect(await sec.hasPin(root), isTrue);

    expect(await sec.unlockWithPin(root, '482915'), master);
    for (var i = 0; i < VaultSecurity.maxPinFailures - 1; i++) {
      expect(await sec.unlockWithPin(root, '000000'), isNull);
    }
    // Een goede pincode zet de teller terug.
    expect(await sec.unlockWithPin(root, '482915'), master);
    for (var i = 0; i < VaultSecurity.maxPinFailures - 1; i++) {
      await sec.unlockWithPin(root, '111111');
    }
    await expectLater(
        sec.unlockWithPin(root, '111111'), throwsA(isA<PinDisabled>()));
    expect(await sec.hasPin(root), isFalse);
  });

  test('foute pogingen blijven geteld tot een geslaagde poging', () async {
    expect(await sec.failures(root), 0);
    for (var i = 1; i <= 16; i++) {
      expect(await sec.addFailure(root), i);
    }
    // "Herstart": nieuwe instantie leest dezelfde teller.
    expect(await VaultSecurity(pinIterations: 1000).failures(root), 16);
    await sec.resetFailures(root);
    expect(await sec.failures(root), 0);
  });

  test('logboek: nieuwste eerst, vergeten wist alles', () async {
    await sec.record(root, 'wachtwoord', success: false);
    await sec.record(root, 'vingerafdruk', success: true);
    final log = await sec.log(root);
    expect(log.map((e) => '${e.method} ${e.success}'),
        ['vingerafdruk true', 'wachtwoord false']);
    await sec.setTwoStep(root, true);
    expect(await sec.twoStep(root), isTrue);
    await sec.forget(root);
    expect(await sec.log(root), isEmpty);
    expect(await sec.twoStep(root), isFalse);
  });
}
