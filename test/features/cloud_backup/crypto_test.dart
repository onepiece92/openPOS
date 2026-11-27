import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pos_app/features/cloud_backup/crypto/backup_crypto.dart';
import 'package:pos_app/features/cloud_backup/crypto/envelope.dart';
import 'package:pos_app/features/cloud_backup/crypto/errors.dart';
import 'package:pos_app/features/cloud_backup/crypto/kdf.dart';

Uint8List _data(int n) {
  final r = Random(7);
  return Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
}

BackupMeta _meta(int size) => BackupMeta(
    schemaVersion: 16,
    kind: 'manual',
    createdAt: DateTime.utc(2026, 11, 27),
    size: size,
    sha256: '');

Future<Uint8List> _enc(BackupCrypto c, Uint8List mk, Uint8List plain) async {
  final b = BytesBuilder();
  await for (final p in c.encrypt(
      plain: Stream.value(plain), masterKey: mk, meta: _meta(plain.length))) {
    b.add(p);
  }
  return b.toBytes();
}

Future<Uint8List> _dec(BackupCrypto c, Uint8List mk, Uint8List enc) async {
  final b = BytesBuilder();
  await for (final p
      in c.decrypt(encrypted: Stream.value(enc), masterKey: mk)) {
    b.add(p);
  }
  return b.toBytes();
}

void main() {
  const km = KeyManager();
  const c = BackupCrypto(chunkSize: 1024);

  group('key envelope', () {
    test('passphrase unlocks the master key; wrong one fails', () async {
      final k = await km.createKeys('correct horse battery',
          params: KdfParams.testing);
      final mk = await km.unlockWithPassphrase(
          k.envelope, 'correct horse battery');
      expect(mk, k.masterKey);
      expect(() => km.unlockWithPassphrase(k.envelope, 'wrong one'),
          throwsA(isA<WrongSecretException>()));
    });

    test('24 recovery words unwrap the master key', () async {
      final k = await km.createKeys('a passphrase', params: KdfParams.testing);
      expect(k.recoveryWords.length, 24);
      final mk = await km.unlockWithRecovery(
          k.envelope, k.recoveryWords.map((w) => ' ${w.toUpperCase()} ').toList());
      expect(mk, k.masterKey);
    });

    test('wrong or invalid recovery words fail', () async {
      final k = await km.createKeys('a passphrase', params: KdfParams.testing);
      final other =
          await km.createKeys('x passphrase', params: KdfParams.testing);
      expect(() => km.unlockWithRecovery(k.envelope, other.recoveryWords),
          throwsA(isA<WrongSecretException>()));
      expect(() => km.unlockWithRecovery(k.envelope, ['abandon', 'abandon']),
          throwsA(isA<WrongSecretException>()));
    });

    test('envelope survives JSON; passphrase change keeps recovery', () async {
      final k = await km.createKeys('first passphrase',
          params: KdfParams.testing);
      final env = KeyEnvelope.fromJson(k.envelope.toJson());
      final env2 = await km.rewrapPassphrase(env, k.masterKey, 'second one!',
          params: KdfParams.testing);
      expect(await km.unlockWithPassphrase(env2, 'second one!'), k.masterKey);
      expect(() => km.unlockWithPassphrase(env2, 'first passphrase'),
          throwsA(isA<WrongSecretException>()));
      expect(await km.unlockWithRecovery(env2, k.recoveryWords), k.masterKey);
    });
  });

  group('backup encryption', () {
    final mk = randomBytes(32);

    for (final n in [0, 1, 1023, 1024, 1025, 5000, 4096]) {
      test('round-trips $n bytes', () async {
        final plain = _data(n);
        final enc = await _enc(c, mk, plain);
        expect(await _dec(c, mk, enc), plain);
      });
    }

    test('ciphertext does not contain the plaintext', () async {
      final plain = Uint8List.fromList(List.filled(3000, 65));
      final enc = await _enc(c, mk, plain);
      expect(String.fromCharCodes(enc).contains('A' * 50), isFalse);
    });

    test('wrong master key fails', () async {
      final enc = await _enc(c, mk, _data(2000));
      expect(() => _dec(c, randomBytes(32), enc),
          throwsA(isA<WrongSecretException>()));
    });

    test('flipped byte is detected', () async {
      final enc = await _enc(c, mk, _data(3000));
      enc[enc.length - 40] ^= 1;
      expect(() => _dec(c, mk, enc), throwsA(isA<CorruptBackupException>()));
    });

    test('truncation on a chunk boundary is detected', () async {
      final enc = await _enc(c, mk, _data(4000));
      final cut = enc.sublist(0, enc.length - (1024 + 16));
      expect(() => _dec(c, mk, cut), throwsA(isA<CorruptBackupException>()));
    });

    test('reordered chunks are detected', () async {
      final enc = await _enc(c, mk, _data(3 * 1024 + 10));
      final head = enc.length - (3 * (1040) + 26);
      final a = enc.sublist(head, head + 1040);
      final b = enc.sublist(head + 1040, head + 2080);
      final swapped = Uint8List.fromList(
          [...enc.sublist(0, head), ...b, ...a, ...enc.sublist(head + 2080)]);
      expect(() => _dec(c, mk, swapped),
          throwsA(isA<CorruptBackupException>()));
    });

    test('garbage is rejected', () async {
      expect(() => _dec(c, mk, _data(100)),
          throwsA(isA<CorruptBackupException>()));
    });
  });

  group('chunking', () {
    test('rechunk emits exact sizes regardless of input pieces', () async {
      final input = Stream.fromIterable([_data(300), _data(1), _data(2500)]);
      final sizes = await rechunk(input, 1000).map((e) => e.length).toList();
      expect(sizes, [1000, 1000, 801]);
    });

    test('encrypted output is in chunk-sized blocks', () async {
      final mk = randomBytes(32);
      final enc = await _enc(c, mk, _data(2500));
      // header is fixed-size: 5+4+16+2+72+4+meta
      final plainBlocks = (2500 / 1024).ceil();
      expect(enc.length > 2500 + plainBlocks * 16, isTrue);
    });
  });

  group('files', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('opcb'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('encryptFile / decryptFile round-trip and checksum', () async {
      final mk = randomBytes(32);
      final src = File('${dir.path}/a.zip')..writeAsBytesSync(_data(200000));
      final enc = File('${dir.path}/a.opcb');
      final out = File('${dir.path}/b.zip');
      const big = BackupCrypto();
      await big.encryptFile(src: src, dest: enc, masterKey: mk);
      final meta = await big.decryptFile(src: enc, dest: out, masterKey: mk);
      expect(out.readAsBytesSync(), src.readAsBytesSync());
      expect(meta.size, 200000);
    });

    test('failed decrypt leaves no plaintext file', () async {
      final mk = randomBytes(32);
      final src = File('${dir.path}/a.zip')..writeAsBytesSync(_data(5000));
      final enc = File('${dir.path}/a.opcb');
      final out = File('${dir.path}/b.zip');
      await c.encryptFile(src: src, dest: enc, masterKey: mk);
      await expectLater(
          c.decryptFile(src: enc, dest: out, masterKey: randomBytes(32)),
          throwsA(isA<WrongSecretException>()));
      expect(out.existsSync(), isFalse);
    });
  });
}
