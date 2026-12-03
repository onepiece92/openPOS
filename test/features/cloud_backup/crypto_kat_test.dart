// Known-answer tests for the Cloud backup primitives, plus a pin of our own
// byte formats.
//
// Every published vector below was copied from the source text named in its
// comment (downloaded 2026-12-03), not typed from memory:
//   * RFC 9106 (Argon2), section 5.3:
//     https://www.rfc-editor.org/rfc/rfc9106.txt
//   * phc-winner-argon2 reference tests, src/test.c (Argon2id, v=0x13):
//     https://raw.githubusercontent.com/P-H-C/phc-winner-argon2/master/src/test.c
//   * draft-irtf-cfrg-xchacha-03, sections 2.2.1 and A.3.1:
//     https://www.ietf.org/archive/id/draft-irtf-cfrg-xchacha-03.txt
//
// The "format pin" group has no published source: its expected bytes were
// captured from this repository's code at 41bf853 so that any accidental
// change to the wrap or .opcb layout fails here.

import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pos_app/features/cloud_backup/crypto/backup_crypto.dart';
import 'package:pos_app/features/cloud_backup/crypto/envelope.dart';
import 'package:pos_app/features/cloud_backup/crypto/kdf.dart';

/// Hex to bytes; ignores spaces, colons and newlines.
Uint8List _hex(String s) {
  final h = s.replaceAll(RegExp(r'[\s:]'), '');
  return Uint8List.fromList([
    for (var i = 0; i < h.length; i += 2)
      int.parse(h.substring(i, i + 2), radix: 16)
  ]);
}

String _toHex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

Uint8List _seq(int start, int n) =>
    Uint8List.fromList(List.generate(n, (i) => (start + i) & 0xff));

Uint8List _filled(int n, int v) => Uint8List.fromList(List.filled(n, v));

void main() {
  group('Argon2id KAT', () {
    // RFC 9106 section 5.3, "Argon2id Test Vectors" (version 19):
    // Memory 32 KiB, Passes 3, Parallelism 4 lanes, Tag length 32 bytes,
    // Password[32] = 01.., Salt[16] = 02.., Secret[8] = 03..,
    // Associated data[12] = 04..
    test('RFC 9106 5.3 (with secret and associated data)', () async {
      final algo =
          Argon2id(memory: 32, parallelism: 4, iterations: 3, hashLength: 32);
      final key = await algo.deriveKey(
        secretKey: SecretKey(_filled(32, 0x01)),
        nonce: _filled(16, 0x02),
        optionalSecret: _filled(8, 0x03),
        associatedData: _filled(12, 0x04),
      );
      expect(
          _toHex(await key.extractBytes()),
          _toHex(_hex('0d 64 0d f5 8d 78 76 6c 08 c0 37 a3 4a 8b 53 c9 d0'
              ' 1e f0 45 2d 75 b6 5e b5 25 20 e9 6b 01 e6 59')));
    });

    // phc-winner-argon2 src/test.c, Argon2id, version 0x13:
    //   hashtest(version, 2, 16, 1, "password", "somesalt",
    //     "09316115d5cf24ed5a15a31a3ba326e5cf32edc24702987c02b6566f61913cf7",
    //     "$argon2id$v=19$m=65536,t=2,p=1$c29tZXNhbHQ$CTFhFdXP...", Argon2_id)
    // (t=2, m=2^16 KiB = 64 MiB, p=1, 32-byte tag.)
    // Runs through OUR Argon2idKdf: String -> UTF-8 -> derive. The KDF
    // itself applies no bounds; KdfParams only carries the settings.
    test('our Argon2idKdf: phc test.c "password"/"somesalt" m=64 MiB t=2',
        () async {
      final out = await const Argon2idKdf().derive(
        'password',
        Uint8List.fromList(utf8.encode('somesalt')),
        const KdfParams(memoryKiB: 65536, iterations: 2, parallelism: 1),
      );
      expect(_toHex(out),
          '09316115d5cf24ed5a15a31a3ba326e5cf32edc24702987c02b6566f61913cf7');
    }, timeout: const Timeout(Duration(minutes: 3)));

    // Same file:
    //   hashtest(version, 2, 8, 2, "password", "somesalt",
    //     "6d093c501fd5999645e0ea3bf620d7b8be7fd2db59c20d9fff9539da2bf57037",
    //     "$argon2id$v=19$m=256,t=2,p=2$...", Argon2_id)
    // Cheap, and covers parallelism > 1 through our class.
    test('our Argon2idKdf: phc test.c m=256 KiB t=2 p=2', () async {
      final out = await const Argon2idKdf().derive(
        'password',
        Uint8List.fromList(utf8.encode('somesalt')),
        const KdfParams(memoryKiB: 256, iterations: 2, parallelism: 2),
      );
      expect(_toHex(out),
          '6d093c501fd5999645e0ea3bf620d7b8be7fd2db59c20d9fff9539da2bf57037');
    });
  });

  group('XChaCha20-Poly1305 KAT', () {
    // draft-irtf-cfrg-xchacha-03 A.3.1, AEAD_XCHACHA20_POLY1305.
    final plaintext =
        _hex('4c616469657320616e642047656e746c656d656e206f662074686520636c6173'
            '73206f66202739393a204966204920636f756c64206f6666657220796f75206f'
            '6e6c79206f6e652074697020666f7220746865206675747572652c2073756e73'
            '637265656e20776f756c642062652069742e');
    final aad = _hex('50515253c0c1c2c3c4c5c6c7');
    final key = _hex(
        '808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f');
    final iv = _hex('404142434445464748494a4b4c4d4e4f5051525354555657');
    const ciphertext =
        'bd6d179d3e83d43b9576579493c0e939572a1700252bfaccbed2902c21396cbb'
        '731c7f1b0b4aa6440bf3a82f4eda7e39ae64c6708c54c216cb96b72e1213b452'
        '2f8c9ba40db5d945b11b69b982c1bb9e3f3fac2bc369488f76b2383565d3fff9'
        '21f9664c97637da9768812f615c68b13b52e';
    const tag = 'c0875924c1c7987947deafd8780acf49';

    test('draft-irtf-cfrg-xchacha-03 A.3.1 encrypt', () async {
      final box = await Xchacha20.poly1305Aead()
          .encrypt(plaintext, secretKey: SecretKey(key), nonce: iv, aad: aad);
      expect(_toHex(box.cipherText), ciphertext);
      expect(_toHex(box.mac.bytes), tag);
    });

    test('draft-irtf-cfrg-xchacha-03 A.3.1 opens with our unwrapKey', () async {
      // Our wrap layout is nonce || ciphertext || mac, so the draft's vector
      // laid out that way must open with our own code.
      final wrapped = _hex(_toHex(iv) + ciphertext + tag);
      expect(await unwrapKey(key, wrapped, aad), plaintext);
    });
  });

  group('HChaCha20 KAT', () {
    // draft-irtf-cfrg-xchacha-03 2.2.1, "Test Vector for the HChaCha20
    // Block Function".
    test('draft-irtf-cfrg-xchacha-03 2.2.1', () async {
      final out = await Hchacha20().deriveKey(
        secretKey: SecretKey(_hex('00:01:02:03:04:05:06:07:08:09:0a:0b:0c:0d:'
            '0e:0f:10:11:12:13:14:15:16:17:18:19:1a:1b:1c:1d:1e:1f')),
        nonce: _hex('00:00:00:09:00:00:00:4a:00:00:00:00:31:41:59:27'),
      );
      expect(
          _toHex(await out.extractBytes()),
          _toHex(_hex('82413b42 27b27bfe d30e4250 8a877d73'
              ' a0f9e4d5 8a74a853 c12ec413 26d3ecdc')));
    });
  });

  // Format pins. wrapKey and BackupCrypto.encrypt draw their nonces, the DEK
  // and the chunk-nonce prefix from Random.secure() with no way to inject
  // them, so their output is not reproducible. What is pinned instead:
  //   * captured outputs must still open with today's code (the reader side
  //     of the format), and re-sealing a captured wrap under its own nonce
  //     must give the same bytes (the writer side of wrapKey's layout);
  //   * every deterministic part of a fresh .opcb (magic, version, chunk
  //     size, field lengths, total length) and of the key envelope JSON;
  //   * keyCheckOf, which is deterministic.
  group('format pin', () {
    // Captured from wrapKey(key = 00..1f, secret = 20..3f, aad = "pass").
    final pinKey = _seq(0x00, 32);
    final pinSecret = _seq(0x20, 32);
    const aadPass = [0x70, 0x61, 0x73, 0x73];
    final pinWrap =
        _hex('602ca9c28d5693c489cd8c1c43a1fd9325425e52c85bf41e8d7232d6bc7a328e'
            '8fb1988118a50eee430054340839b29de19c9dc604348b4a10195a0eaf0aa2fc'
            '690229d46a1097d6');

    test('wrap: captured nonce||ct||mac still unwraps', () async {
      expect(pinWrap.length, 24 + 32 + 16);
      expect(await unwrapKey(pinKey, pinWrap, aadPass), pinSecret);
    });

    test('wrap: re-sealing under the captured nonce gives the same bytes',
        () async {
      final box = await Xchacha20.poly1305Aead().encrypt(pinSecret,
          secretKey: SecretKey(pinKey),
          nonce: pinWrap.sublist(0, 24),
          aad: aadPass);
      expect(_toHex(box.concatenation()), _toHex(pinWrap));
      // A fresh wrap has the same length and opens the same way.
      final fresh = await wrapKey(pinKey, pinSecret, aadPass);
      expect(fresh.length, pinWrap.length);
      expect(await unwrapKey(pinKey, fresh, aadPass), pinSecret);
    });

    test('keyCheckOf is pinned', () async {
      expect(
          await keyCheckOf(_seq(0x40, 32)), '54f598336dc85122386ec689584e79cb');
    });

    test('key envelope JSON shape is pinned', () {
      final env = KeyEnvelope(
        params: KdfParams.standard,
        salt: _seq(0, 16),
        wrappedMkPass: _seq(0x10, 72),
        wrappedMkRecovery: _seq(0x60, 72),
        keyCheck: 'k',
      );
      final j = env.toJson();
      expect(j.keys.toList(), [
        'kdf',
        'kdf_params',
        'salt',
        'wrapped_mk_pass',
        'wrapped_mk_recovery',
        'key_check',
        'version',
      ]);
      expect(j['kdf'], 'argon2id');
      expect(j['kdf_params'], {'m': 65536, 't': 3, 'p': 1});
      expect(j['salt'], base64.encode(_seq(0, 16)));
      expect(j['version'], 1);
    });

    // A v1 .opcb captured from BackupCrypto(chunkSize: 1024).encrypt with
    // masterKey = 40..5f, plaintext[i] = (7i + 3) & 0xff for 1100 bytes, and
    // meta {schemaVersion 16, manual, 2026-12-03T00:00Z, size 1100,
    // sha256 "ab" * 32}.
    final pinMk = _seq(0x40, 32);
    final pinPlain =
        Uint8List.fromList(List.generate(1100, (i) => (i * 7 + 3) & 0xff));
    final pinOpcb = _hex(_opcbV1);

    test('.opcb v1: captured file still decrypts to the same data', () async {
      expect(pinOpcb.length, 1438);
      BackupMeta? meta;
      final out = BytesBuilder();
      await for (final p in const BackupCrypto().decrypt(
          encrypted: Stream.value(pinOpcb),
          masterKey: pinMk,
          onMeta: (m) => meta = m)) {
        out.add(p);
      }
      expect(out.toBytes(), pinPlain);
      expect(meta!.toJson(), {
        'schemaVersion': 16,
        'kind': 'manual',
        'createdAt': '2026-12-03T00:00:00.000Z',
        'size': 1100,
        'sha256': 'ab' * 32,
      });
    });

    test('.opcb v1: fresh file layout is pinned', () async {
      final meta = BackupMeta(
          schemaVersion: 16,
          kind: 'manual',
          createdAt: DateTime.utc(2026, 12, 3),
          size: 1100,
          sha256: 'ab' * 32);
      final b = BytesBuilder();
      await for (final p in const BackupCrypto(chunkSize: 1024).encrypt(
          plain: Stream.value(pinPlain), masterKey: pinMk, meta: meta)) {
        b.add(p);
      }
      final f = b.toBytes();
      final bd = ByteData.sublistView(f);
      final pin = ByteData.sublistView(pinOpcb);
      expect(f.length, pinOpcb.length);
      // "OPCB", version 1, chunk size 1024 big-endian: identical bytes.
      expect(f.sublist(0, 9), pinOpcb.sublist(0, 9));
      expect(f.sublist(0, 5), [0x4f, 0x50, 0x43, 0x42, 0x01]);
      expect(bd.getUint32(5), 1024);
      // 16-byte random nonce prefix at 9..25, then the wrapped DEK length:
      // 24 nonce + 32 DEK + 16 mac.
      expect(bd.getUint16(25), 72);
      expect(pin.getUint16(25), 72);
      final metaLen = bd.getUint32(27 + 72);
      expect(metaLen, pin.getUint32(27 + 72));
      // Then two chunks: 1024 + 16 and 76 + 16.
      expect(f.length - (27 + 72 + 4 + metaLen), (1024 + 16) + (76 + 16));
      // And it opens to the same plaintext.
      final out = BytesBuilder();
      await for (final p in const BackupCrypto()
          .decrypt(encrypted: Stream.value(f), masterKey: pinMk)) {
        out.add(p);
      }
      expect(out.toBytes(), pinPlain);
    });
  });
}

const _opcbV1 =
    '4f5043420100000400a4e41718cc69d9042864e1b60ffa4f4f0048a4e0d9101f'
    'aef8b397a05647f776aad00aec58eb37667535e103eea9e7592dcecaa60fe63e'
    '5cb81eedef1ef39737aea3748a66b4a07bab058b0f09236583fa8e1994d5290f'
    'f5bb1b000000cbb3594b0ba5399f03aba7a2035ae12dcd391700add5ca9757d7'
    '4c2b62534712c7c6eb85b63d551dd6428153b5e3f7f6ff2edcce90f32db18823'
    'b01d1c1482ccc0e43fca1c03558833e18c76097d3d440808fc8c14122126305a'
    '4d7977a6f694481193355eb7fa2db210f5e913a7867424b058a937c9289dcde0'
    '97def1d3a19bc818c69d92d5fa47d7e1284152738693099f4a829cc6dd06c119'
    'f3331f860910fda070ddf4069c225a581f3dd77767cacd73dabc9d91fe57f838'
    '146fa7653c525e27554046bfb4ad3b86daf2273793be3f92c92160548d3566d6'
    '82ad52dcd3faaf0caf176ec7b3d7bd1f116cd33269bafdad88d75570096bc560'
    '68ad8f9ad0b023ba22ce6098b5a79373f0f3d40bf4d2001b62de9dc30e8cd1cc'
    '8dd7dcc7f3b34e89e141581663f5de167282fdb7593ab80be08345af4f315b08'
    'feb55838471657914e62e58351bcbc5954a2c38d3ec44539745bcdb6f247fe2a'
    'd1fff359186d880f7829383bde342b844dfc9ac2cf9e72591024574e5bc10e21'
    '2e1c0c26135762e3f12ab75b2090fc9fac2e8f73a3ec2c584ffff6643b71d495'
    'fb8ff73f54def0f3c30c919da79ab970183f37fbcb3ab4442084344abaf5e08a'
    '5096e6b582d5f2b7b9dea1dee935773c57008d74bf83c2bb438f2f4c560f6f5f'
    'ab8fcce7ad9657691d5d34f4d365541c8d075994d9370b197062385b0c60e41c'
    'af32e794dea6fb2cba4d444222315507702b569fd7439d5a250a01b563ea145c'
    'e771132a7989d237f22572f947532288818a449415bd7c88443c9b09f50aa28b'
    'dfa427226a07f827f9a73407533447690cf50cbc02e5deef472226e0f3a63fa0'
    '0ba31bbf33b78e78e0dcfc0b08b633bb5573d3e4480c6143d3b25c7f5b7b4c20'
    '1cc1d7b6d562fc251d148c6665a71ea05431205cd6f6e49c246e8f02e50c30ce'
    '35a6f81b2fae4927aca730e9f8b9fb704b64fe2e863722ab4dc6b4ff1fe5208f'
    '4a1dae2371c66ae49e836aef17629b970ea3d718d576cdd7b6d54683ab42e421'
    'eb5ff49ffb47abaf45f966da75b0b7fad5a87efad96fca7aebdaada00557cd2e'
    'dd01c14b7b9734803d0f01678568194c2b2f0598ead5af862c583601d0fb12b4'
    '0f324ea5677ec9682289868bd87e533995c3ec40bd01dedb99735e43695c7fbb'
    '687c7a2525b8bf5ec1d98defafa2ae3b000c90621bfcecb0f4daac5db96d449f'
    '4965417fa8c1a965094563480ba267ebee70ce8ff1e1fe7025cd79f0a2d426c0'
    '6abeb519ab2a2bc9b0e22e563252a74f3f305c0dceffdb6edfa0ccb4093e3997'
    'e0dc6feca34b8bcc2a765f4672abd63a6e4ceb07948b04d635b54ae6fb7b857f'
    '0fa99971fb2257beba8ee93830c2966b5c92ff75d5225da74d99777741cfd59f'
    'efc92834ff901ea1c624ff712fcb9a05e621c0d97d20137409ac7bb2913e5ae0'
    '6dfcb35a55b803cd3dd9db1dea18e30cc4e17c8725f64e323428613303d6ffcc'
    '30b68d177f7022eaaa7f77a04c55ebec692800401e5e3f84e4745c6d18aab813'
    '1b240597405b574512c9b99403a52b921618a3831e572a332cd61214ffc246ff'
    'e76fdd4d325e66d8b0a54bf0de40dd19328029caf8f590cb9b626d6deba0a410'
    '4dbbe6e740c650918ae118cf6166c9df7d59d13f31a9d614ac1af21b75f59acd'
    '6927814b27ab5e769d1bcc5d4907e2a99ecfd1a37fd7d14070ecad64a5e5c055'
    'fc855fc446020d40e5c386c3f5fe5833ad95dd3488710442625b3d59d2233fd7'
    '0d6fb6758cbc8af3cd735c4a7cfd33b6a26e71a164387bcb3abb1427b975fc57'
    'a47469d4b18f5e6b941f085fa0aa7020269b4afdaeb40be53d5a5fad3017cb75'
    '29ff06a79f57f562ca598d0da62817917188663f3174485e5e44d1509b38';
