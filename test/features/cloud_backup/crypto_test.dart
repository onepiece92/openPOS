import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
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
    sha256: '',
    deviceId: '11111111-aaaa-4bbb-8ccc-000000000001',
    deviceName: 'Front till');

const _user = '6f1c2a9e-1111-4c2d-9b7a-0123456789ab';
const _otherUser = '0a0b0c0d-2222-4e3f-8a9b-abcdefabcdef';
const _backup = 'abcdef01-2345-4678-9abc-def012345678';
const _otherBackup = '12345678-9abc-4def-8123-456789abcdef';

Future<Uint8List> _enc(BackupCrypto c, Uint8List mk, Uint8List plain,
    {String user = _user, String backup = _backup, BackupMeta? meta}) async {
  final b = BytesBuilder();
  await for (final p in c.encrypt(
      plain: Stream.value(plain),
      masterKey: mk,
      meta: meta ?? _meta(plain.length),
      userId: user,
      backupId: backup)) {
    b.add(p);
  }
  return b.toBytes();
}

Future<Uint8List> _dec(BackupCrypto c, Uint8List mk, Uint8List enc,
    {String user = _user,
    String backup = _backup,
    void Function(BackupMeta)? onMeta}) async {
  final b = BytesBuilder();
  await for (final p in c.decrypt(
      encrypted: Stream.value(enc),
      masterKey: mk,
      expectedUserId: user,
      expectedBackupId: backup,
      onMeta: onMeta)) {
    b.add(p);
  }
  return b.toBytes();
}

/// [enc] with its meta box resealed: same header and DEK, other JSON.
/// Needs the DEK, so it unwraps it with [mk] the way the reader does.
Future<Uint8List> _withMetaJson(
    Uint8List mk, Uint8List enc, Map<String, dynamic> json) async {
  final aead = Xchacha20.poly1305Aead();
  final h = enc.sublist(0, BackupCrypto.headerLength);
  final bd = ByteData.sublistView(enc);
  final dekLen = bd.getUint16(57);
  final wrapped = enc.sublist(59, 59 + dekLen);
  final dek =
      await unwrapKey(mk, wrapped, [...utf8.encode('opcb/v2/dek'), ...h]);
  final metaAt = 59 + dekLen;
  final metaLen = bd.getUint32(metaAt);
  final box = await aead.encrypt(utf8.encode(jsonEncode(json)),
      secretKey: SecretKey(dek),
      nonce: randomBytes(24),
      aad: [...utf8.encode('opcb/v2/meta'), ...h]);
  final meta = box.concatenation();
  return Uint8List.fromList([
    ...enc.sublist(0, metaAt),
    ...(ByteData(4)..setUint32(0, meta.length)).buffer.asUint8List(),
    ...meta,
    ...enc.sublist(metaAt + 4 + metaLen),
  ]);
}

/// Records the params of every derive. Not Argon2: a cheap stand-in so a
/// 64 MiB [KdfParams.standard] derive costs nothing.
class _RecordingKdf implements PassphraseKdf {
  final seen = <KdfParams>[];

  @override
  Future<Uint8List> derive(
      String passphrase, Uint8List salt, KdfParams params) async {
    seen.add(params);
    final h = await Sha256().hash([
      ...utf8.encode(passphrase),
      ...salt,
      ...utf8.encode(jsonEncode(params.toJson())),
    ]);
    return Uint8List.fromList(h.bytes);
  }
}

void main() {
  const km = KeyManager(newParams: KdfParams.testing);
  const c = BackupCrypto(chunkSize: 1024);

  group('key envelope', () {
    test('passphrase unlocks the master key; wrong one fails', () async {
      final k = await km.createKeys('correct horse battery');
      final mk =
          await km.unlockWithPassphrase(k.envelope, 'correct horse battery');
      expect(mk, k.masterKey);
      expect(() => km.unlockWithPassphrase(k.envelope, 'wrong one'),
          throwsA(isA<WrongSecretException>()));
    });

    test('24 recovery words unwrap the master key', () async {
      final k = await km.createKeys('a passphrase');
      expect(k.recoveryWords.length, 24);
      final mk = await km.unlockWithRecovery(k.envelope,
          k.recoveryWords.map((w) => ' ${w.toUpperCase()} ').toList());
      expect(mk, k.masterKey);
    });

    test('wrong or invalid recovery words fail', () async {
      final k = await km.createKeys('a passphrase');
      final other = await km.createKeys('x passphrase');
      expect(() => km.unlockWithRecovery(k.envelope, other.recoveryWords),
          throwsA(isA<WrongSecretException>()));
      expect(() => km.unlockWithRecovery(k.envelope, ['abandon', 'abandon']),
          throwsA(isA<WrongSecretException>()));
    });

    test('envelope survives JSON; passphrase change keeps recovery', () async {
      final k = await km.createKeys('first passphrase');
      final env = KeyEnvelope.fromJson(k.envelope.toJson());
      final env2 = await km.rewrapPassphrase(env, k.masterKey, 'second one!');
      expect(await km.unlockWithPassphrase(env2, 'second one!'), k.masterKey);
      expect(() => km.unlockWithPassphrase(env2, 'first passphrase'),
          throwsA(isA<WrongSecretException>()));
      expect(await km.unlockWithRecovery(env2, k.recoveryWords), k.masterKey);
    });

    test('rewrap ignores weak server-supplied params; uses standard', () async {
      // The server hands back an envelope at the weakest settings it may
      // ask for. The new pass wrap must still use KdfParams.standard.
      const minimum = KdfParams(
          memoryKiB: KdfParams.minMemoryKiB, iterations: 1, parallelism: 1);
      expect(minimum.withinBounds, isTrue);
      final kdf = _RecordingKdf();
      final app = KeyManager(kdf: kdf); // the app's default newParams
      final mk = randomBytes(32);
      final weak = KeyEnvelope(
        params: minimum,
        salt: randomBytes(16),
        wrappedMkPass: randomBytes(72),
        wrappedMkRecovery: randomBytes(72),
        keyCheck: await keyCheckOf(mk),
      );
      final env2 = await app.rewrapPassphrase(weak, mk, 'a new passphrase');
      expect(kdf.seen, hasLength(1));
      expect(kdf.seen.single.toJson(), KdfParams.standard.toJson());
      expect(env2.params.toJson(), KdfParams.standard.toJson());
      expect(env2.params.toJson(), isNot(minimum.toJson()));
      // The stored params really are the ones the wrap was made with.
      expect(await app.unlockWithPassphrase(env2, 'a new passphrase'), mk);
      expect(kdf.seen.last.toJson(), KdfParams.standard.toJson());
      expect(env2.wrappedMkRecovery, weak.wrappedMkRecovery);
    });

    test('rewrap uses the injected newParams, not the envelope', () async {
      const minimum = KdfParams(
          memoryKiB: KdfParams.minMemoryKiB, iterations: 1, parallelism: 1);
      final kdf = _RecordingKdf();
      final k = await KeyManager(kdf: kdf, newParams: KdfParams.testing)
          .createKeys('first passphrase');
      final served = KeyEnvelope.fromJson(
          {...k.envelope.toJson(), 'kdf_params': minimum.toJson()});
      final env2 = await KeyManager(kdf: kdf, newParams: KdfParams.testing)
          .rewrapPassphrase(served, k.masterKey, 'second one!');
      expect(env2.params.toJson(), KdfParams.testing.toJson());
      expect(kdf.seen.map((p) => p.memoryKiB),
          everyElement(KdfParams.testing.memoryKiB));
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

    test('a key that does not open the DEK: damaged, not a wrong passphrase',
        () async {
      // The caller is already unlocked, so this is a damaged or altered
      // file; "wrong passphrase" would send the user to reset good keys.
      final enc = await _enc(c, mk, _data(2000));
      await expectLater(
          _dec(c, randomBytes(32), enc),
          throwsA(isA<CorruptBackupException>()
              .having((e) => e, 'not', isNot(isA<WrongSecretException>()))));
    });

    test('flipped byte is detected', () async {
      final enc = await _enc(c, mk, _data(3000));
      enc[enc.length - 40] ^= 1;
      expect(() => _dec(c, mk, enc), throwsA(isA<CorruptBackupException>()));
    });

    test('truncation mid-chunk is detected', () async {
      final enc = await _enc(c, mk, _data(4000));
      // The last chunk is 928 + 16 bytes, so this cuts inside chunk 2.
      final cut = enc.sublist(0, enc.length - (1024 + 16));
      expect(() => _dec(c, mk, cut), throwsA(isA<CorruptBackupException>()));
    });

    // 4000 bytes in 1024-byte chunks: 1024, 1024, 1024, 928.
    int chunksAt(Uint8List enc, int chunks, int lastPlain) =>
        enc.length - ((chunks - 1) * 1040 + lastPlain + 16);

    test('truncation exactly on a chunk boundary is detected', () async {
      final enc = await _enc(c, mk, _data(4000));
      final at = chunksAt(enc, 4, 928);
      // Header plus exactly chunks 0 and 1: chunk 1 was sealed not final.
      final cut = enc.sublist(0, at + 2 * 1040);
      await expectLater(
          _dec(c, mk, cut), throwsA(isA<CorruptBackupException>()));
      // Header only: no chunk at all.
      await expectLater(_dec(c, mk, enc.sublist(0, at)),
          throwsA(isA<CorruptBackupException>()));
    });

    test('dropping exactly the final chunk is detected', () async {
      final enc = await _enc(c, mk, _data(4000));
      final cut = enc.sublist(0, enc.length - (928 + 16));
      await expectLater(
          _dec(c, mk, cut), throwsA(isA<CorruptBackupException>()));
    });

    test('data appended after the final chunk is detected', () async {
      final enc = await _enc(c, mk, _data(4000));
      for (final extra in [1, 96, 1040, 5000]) {
        final longer = Uint8List.fromList([...enc, ...List.filled(extra, 7)]);
        await expectLater(
            _dec(c, mk, longer), throwsA(isA<CorruptBackupException>()),
            reason: '+$extra bytes');
      }
    });

    test('a duplicated chunk is detected', () async {
      final enc = await _enc(c, mk, _data(4000));
      final at = chunksAt(enc, 4, 928);
      final c1 = enc.sublist(at + 1040, at + 2080);
      final dup = Uint8List.fromList(
          [...enc.sublist(0, at + 2080), ...c1, ...enc.sublist(at + 2080)]);
      await expectLater(
          _dec(c, mk, dup), throwsA(isA<CorruptBackupException>()));
    });

    test('zero-length input: an empty backup round-trips, an empty file fails',
        () async {
      final enc = await _enc(c, mk, Uint8List(0));
      // One final chunk holding only its tag.
      final at = enc.length - 16;
      expect(ByteData.sublistView(enc).getUint16(57), 72);
      expect(await _dec(c, mk, enc), isEmpty);
      await expectLater(_dec(c, mk, enc.sublist(0, at)),
          throwsA(isA<CorruptBackupException>()));
      await expectLater(
          _dec(c, mk, Uint8List(0)), throwsA(isA<CorruptBackupException>()));
    });

    test('a plaintext an exact multiple of the chunk size: no empty chunk',
        () async {
      final plain = _data(3 * 1024);
      final enc = await _enc(c, mk, plain);
      final at = enc.length - 3 * 1040;
      // Header, wrapped DEK, meta: then exactly three full chunks, the
      // third sealed final.
      final metaLen = ByteData.sublistView(enc).getUint32(57 + 2 + 72);
      expect(at, 57 + 2 + 72 + 4 + metaLen);
      expect(await _dec(c, mk, enc), plain);
      // Dropping the (full) final chunk ends on one sealed not final.
      await expectLater(_dec(c, mk, enc.sublist(0, enc.length - 1040)),
          throwsA(isA<CorruptBackupException>()));
    });

    test('hostile lengths read as a damaged file', () async {
      final enc = await _enc(c, mk, _data(500));
      final bd = ByteData.sublistView(enc);
      const metaAt = 57 + 2 + 72;
      Uint8List withU16(int at, int v) =>
          Uint8List.fromList(enc)..buffer.asByteData().setUint16(at, v);
      Uint8List withU32(int at, int v) =>
          Uint8List.fromList(enc)..buffer.asByteData().setUint32(at, v);
      expect(bd.getUint16(57), 72);
      for (final v in [0, 1, 39, 71, 73, 65535]) {
        await expectLater(
            _dec(c, mk, withU16(57, v)), throwsA(isA<CorruptBackupException>()),
            reason: 'wrappedDekLen $v');
      }
      for (final v in [0, 1, 39, (1 << 20) + 1, 0xffffffff]) {
        await expectLater(_dec(c, mk, withU32(metaAt, v)),
            throwsA(isA<CorruptBackupException>()),
            reason: 'metaLen $v');
      }
    });

    test('reordered chunks are detected', () async {
      final enc = await _enc(c, mk, _data(3 * 1024 + 10));
      final head = enc.length - (3 * (1040) + 26);
      final a = enc.sublist(head, head + 1040);
      final b = enc.sublist(head + 1040, head + 2080);
      final swapped = Uint8List.fromList(
          [...enc.sublist(0, head), ...b, ...a, ...enc.sublist(head + 2080)]);
      expect(
          () => _dec(c, mk, swapped), throwsA(isA<CorruptBackupException>()));
    });

    test('garbage is rejected', () async {
      expect(() => _dec(c, mk, _data(100)),
          throwsA(isA<CorruptBackupException>()));
    });
  });

  group('format v2: bound to its account and backup', () {
    final mk = randomBytes(32);

    test('round trip: ids in the header, meta sealed with v 2', () async {
      final plain = _data(3000);
      final enc = await _enc(c, mk, plain);
      expect(enc[4], 2);
      expect(enc.sublist(25, 41), BackupCrypto.uuidBytes(_user));
      expect(enc.sublist(41, 57), BackupCrypto.uuidBytes(_backup));
      BackupMeta? meta;
      // Any case of the same ids is the same id.
      expect(
          await _dec(c, mk, enc,
              user: _user.toUpperCase(), onMeta: (m) => meta = m),
          plain);
      expect(meta!.toJson()['v'], 2);
      expect(meta!.schemaVersion, 16);
      expect(meta!.deviceName, 'Front till');
    });

    test('another account: BackupMismatchException, before any key use',
        () async {
      final enc = await _enc(c, mk, _data(2000));
      // Even with a wrong key: the ids are compared first.
      for (final key in [mk, randomBytes(32)]) {
        await expectLater(
            _dec(c, key, enc, user: _otherUser),
            throwsA(isA<BackupMismatchException>().having(
                (e) => e.message,
                'message',
                "This file isn't the backup you chose. "
                    'Nothing was restored.')));
      }
    });

    test('another backup id: BackupMismatchException', () async {
      final enc = await _enc(c, mk, _data(2000));
      await expectLater(_dec(c, mk, enc, backup: _otherBackup),
          throwsA(isA<BackupMismatchException>()));
      await expectLater(_dec(c, mk, enc, backup: 'not-a-uuid'),
          throwsA(isA<BackupMismatchException>()));
    });

    test('a hand-edited header id fails authentication (H is in the AAD)',
        () async {
      final enc = await _enc(c, mk, _data(2000));
      // Rewrite the backup id in the header to the one asked for: the id
      // check passes, the AEAD does not.
      final edited = Uint8List.fromList(enc)
        ..setRange(41, 57, BackupCrypto.uuidBytes(_otherBackup)!);
      await expectLater(
          _dec(c, mk, edited, backup: _otherBackup),
          throwsA(isA<CorruptBackupException>().having((e) => e.message,
              'message', 'Header failed its integrity check.')));
      final user = Uint8List.fromList(enc)
        ..setRange(25, 41, BackupCrypto.uuidBytes(_otherUser)!);
      await expectLater(_dec(c, mk, user, user: _otherUser),
          throwsA(isA<CorruptBackupException>()));
    });

    test('a flipped chunk size or nonce prefix fails', () async {
      final enc = await _enc(c, mk, _data(3000));
      // Chunk size 1024 -> 1025 (still in bounds).
      final cs = Uint8List.fromList(enc)..[8] ^= 1;
      expect(ByteData.sublistView(cs).getUint32(5), 1025);
      await expectLater(_dec(c, mk, cs), throwsA(isA<CryptoException>()));
      for (final at in [9, 17, 24]) {
        final np = Uint8List.fromList(enc)..[at] ^= 0x80;
        await expectLater(_dec(c, mk, np), throwsA(isA<CryptoException>()));
      }
    });

    test('a version 1 file is refused as a test version', () async {
      final enc = await _enc(c, mk, _data(100))
        ..[4] = 1;
      await expectLater(
          _dec(c, mk, enc),
          throwsA(isA<OldBackupFormatException>().having(
              (e) => e.message,
              'message',
              'This backup was made by a test version of Open POS and '
                  "can't be restored. Delete it and back up again.")));
    });

    test('meta without schemaVersion, or not v 2, is refused', () async {
      final plain = _data(500);
      final enc = await _enc(c, mk, plain);
      final good = _meta(500).toJson();
      // The reseal helper itself is sound: the same JSON opens.
      expect(await _dec(c, mk, await _withMetaJson(mk, enc, good)), plain);
      for (final bad in [
        {...good}..remove('schemaVersion'),
        {...good, 'schemaVersion': null},
        {...good, 'schemaVersion': '16'},
        {...good}..remove('v'),
        {...good, 'v': 1},
        {...good, 'v': 3},
      ]) {
        await expectLater(_dec(c, mk, await _withMetaJson(mk, enc, bad)),
            throwsA(isA<CorruptBackupException>()),
            reason: '$bad');
      }
      expect(() => BackupMeta.fromJson({...good}..remove('schemaVersion')),
          throwsA(isA<CorruptBackupException>()));
    });

    test('encrypt refuses ids that are not UUIDs', () async {
      expect(() => _enc(c, mk, _data(10), user: 'me'), throwsArgumentError);
      expect(
          () => _enc(c, mk, _data(10), backup: 'latest'), throwsArgumentError);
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
      await big.encryptFile(
          src: src,
          dest: enc,
          masterKey: mk,
          userId: _user,
          backupId: _backup,
          schemaVersion: 16);
      final meta = await big.decryptFile(
          src: enc,
          dest: out,
          masterKey: mk,
          expectedUserId: _user,
          expectedBackupId: _backup);
      expect(out.readAsBytesSync(), src.readAsBytesSync());
      expect(meta.size, 200000);
    });

    test('failed decrypt leaves no plaintext file', () async {
      final mk = randomBytes(32);
      final src = File('${dir.path}/a.zip')..writeAsBytesSync(_data(5000));
      final enc = File('${dir.path}/a.opcb');
      final out = File('${dir.path}/b.zip');
      await c.encryptFile(
          src: src,
          dest: enc,
          masterKey: mk,
          userId: _user,
          backupId: _backup,
          schemaVersion: 16);
      await expectLater(
          c.decryptFile(
              src: enc,
              dest: out,
              masterKey: randomBytes(32),
              expectedUserId: _user,
              expectedBackupId: _backup),
          throwsA(isA<CorruptBackupException>()));
      expect(out.existsSync(), isFalse);
      // Another backup's id: refused, and no plaintext left either.
      await expectLater(
          c.decryptFile(
              src: enc,
              dest: out,
              masterKey: mk,
              expectedUserId: _user,
              expectedBackupId: _otherBackup),
          throwsA(isA<BackupMismatchException>()));
      expect(out.existsSync(), isFalse);
    });
  });
}
