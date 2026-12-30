import 'dart:io';

import 'package:bestandskluis/crypto/vault_crypto.dart';
import 'package:bestandskluis/crypto/vault_manager.dart';
import 'package:bestandskluis/ftp/ftp_client.dart';
import 'package:bestandskluis/ftp/ftp_server.dart';
import 'package:bestandskluis/services/file_ops.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late VaultManager vm;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('mappen');
    vm = VaultManager(iterations: 1000);
  });
  tearDown(() async => tmp.delete(recursive: true));

  List<String> dirNames(Directory d) => d
      .listSync()
      .whereType<Directory>()
      .map((e) => p.basename(e.path))
      .toList();

  test('mapnamen versleuteld, leesbaar met sleutel, terug bij opheffen', () async {
    final vault = Directory(p.join(tmp.path, 'kluis'))..createSync();
    final sub = Directory(p.join(vault.path, 'Belasting', '2025'))
      ..createSync(recursive: true);
    File(p.join(sub.path, 'aangifte.pdf')).writeAsStringSync('geheim');
    await vm.create(vault.path, 'pw', encryptFolders: true);
    final key = vm.keyFor(vault.path)!;
    expect((await vm.info(vault.path)).encryptedFolders, isTrue);

    // Op schijf: geen leesbare mapnamen.
    final top = dirNames(vault);
    expect(top, hasLength(1));
    expect(top.single, endsWith(VaultCrypto.folderExtension));
    expect(top.single, isNot(contains('Belasting')));
    final encTop = Directory(p.join(vault.path, top.single));
    final encSub = Directory(p.join(encTop.path, dirNames(encTop).single));
    expect(p.basename(encSub.path), isNot(contains('2025')));

    // Leesbaar in de app.
    expect(vm.displayName(encTop.path), 'Belasting');
    expect(vm.displayPath(encSub.path), p.join(vault.path, 'Belasting', '2025'));
    final file = encSub.listSync().whereType<File>().single;
    expect(VaultCrypto.plainName(p.basename(file.path), key), 'aangifte.pdf');

    // Vergrendeld: niet leesbaar.
    vm.lockAll();
    expect(vm.displayName(encTop.path), p.basename(encTop.path));
    expect(await vm.unlock(vault.path, 'pw'), isTrue);

    // Opheffen: alles weer gewoon.
    await vm.removeVault(vault.path);
    expect(File(p.join(vault.path, 'Belasting', '2025', 'aangifte.pdf'))
        .readAsStringSync(), 'geheim');
  });

  test('map in en uit de kluis verplaatsen en hernoemen', () async {
    final vault = Directory(p.join(tmp.path, 'kluis'))..createSync();
    await vm.create(vault.path, 'pw', encryptFolders: true);
    final ops = FileOps(vm);
    final src = Directory(p.join(tmp.path, 'Vakantie'))..createSync();
    File(p.join(src.path, 'foto.jpg')).writeAsBytesSync([1, 2, 3]);

    await ops.transfer([src], vault.path, move: true);
    final inside = Directory(p.join(vault.path, dirNames(vault).single));
    expect(vm.displayName(inside.path), 'Vakantie');

    final renamed = await ops.rename(inside, 'Zomer');
    expect(vm.displayName(renamed.path), 'Zomer');
    expect(p.basename(renamed.path), isNot(contains('Zomer')));

    final out = Directory(p.join(tmp.path, 'uit'))..createSync();
    await ops.transfer([renamed], out.path, move: false);
    expect(File(p.join(out.path, 'Zomer', 'foto.jpg')).readAsBytesSync(), [1, 2, 3]);
  });

  test('FTP toont leesbare mapnamen en maakt versleutelde mappen', () async {
    final root = Directory(p.join(tmp.path, 'root'))..createSync();
    final vault = Directory(p.join(root.path, 'Kluis'))..createSync();
    Directory(p.join(vault.path, 'Werk')).createSync();
    File(p.join(vault.path, 'Werk', 'plan.txt')).writeAsStringSync('plan');
    await vm.create(vault.path, 'pw', encryptFolders: true);
    final server = FtpServer(
        config: FtpServerConfig(
            rootPath: root.path, port: 0, username: 'u', password: 'p'),
        vaults: vm,
        bindAddress: InternetAddress.loopbackIPv4);
    await server.start();
    final c = await FtpClient.connect('127.0.0.1',
        port: server.port, user: 'u', password: 'p');
    try {
      expect((await c.list('/Kluis')).map((e) => e.name), ['Werk']);
      expect((await c.list('/Kluis/Werk')).map((e) => e.name), ['plan.txt']);
      final dl = File(p.join(tmp.path, 'dl.txt'));
      await c.download('/Kluis/Werk/plan.txt', dl);
      expect(dl.readAsStringSync(), 'plan');

      await c.mkdir('/Kluis/Nieuw');
      expect(dirNames(vault).any((n) => n.contains('Nieuw')), isFalse);
      final up = File(p.join(tmp.path, 'up.txt'))..writeAsStringSync('x');
      await c.upload(up, '/Kluis/Nieuw/up.txt');
      expect((await c.list('/Kluis/Nieuw')).map((e) => e.name), ['up.txt']);
    } finally {
      await c.quit();
      await server.dispose();
    }
  });
}
