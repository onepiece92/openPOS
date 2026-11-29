// Ported from the Open POS Cloud backup companion (app/lib/crypto/), same
// file format and envelope. The security review may swap the primitives for
// libsodium later; the format stays.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'package:pos_app/features/cloud_backup/crypto/envelope.dart';
import 'package:pos_app/features/cloud_backup/crypto/errors.dart';

/// `.opcb` file format (version 1), all integers big-endian:
///
///   "OPCB" | version u8 | chunkSize u32 | noncePrefix[16]
///   | wrappedDekLen u16 | wrappedDek (DEK wrapped by the master key)
///   | metaLen u32 | meta (JSON, XChaCha20-Poly1305 under the DEK)
///   | chunk* where every chunk is ciphertext||mac(16)
///
/// Chunk i uses nonce = noncePrefix || i (u64) and AAD = [isFinal]. Every
/// chunk but the last holds exactly [chunkSize] plaintext bytes, so the last
/// chunk is the one with nothing after it. A truncated file ends on a chunk
/// that was sealed as "not final", which fails authentication.
class BackupMeta {
  BackupMeta({
    required this.schemaVersion,
    required this.kind,
    required this.createdAt,
    required this.size,
    required this.sha256,
  });

  final int? schemaVersion; // Open POS schemaVersion, if known
  final String kind; // 'manual' | 'auto'
  final DateTime createdAt;
  final int size;
  final String sha256; // hex of the plaintext zip

  Map<String, dynamic> toJson() => {
        'schemaVersion': schemaVersion,
        'kind': kind,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'size': size,
        'sha256': sha256,
      };

  factory BackupMeta.fromJson(Map<String, dynamic> j) => BackupMeta(
        schemaVersion: j['schemaVersion'] as int?,
        kind: j['kind'] as String,
        createdAt: DateTime.parse(j['createdAt'] as String),
        size: j['size'] as int,
        sha256: j['sha256'] as String,
      );
}

class BackupCrypto {
  const BackupCrypto({this.chunkSize = defaultChunkSize});

  static const defaultChunkSize = 64 * 1024;
  static const _magic = [0x4f, 0x50, 0x43, 0x42]; // OPCB
  static const _macLen = 16;
  static const _aadMeta = [0x6d, 0x65, 0x74, 0x61]; // meta
  static const _aadDek = [0x64, 0x65, 0x6b]; // dek

  final int chunkSize;

  static final _aead = Xchacha20.poly1305Aead();

  /// SHA-256 (hex) of a file, streamed.
  static Future<String> sha256OfFile(File f) async {
    final sink = Sha256().newHashSink();
    await for (final c in f.openRead()) {
      sink.add(c);
    }
    sink.close();
    final h = await sink.hash();
    return _hex(h.bytes);
  }

  static String _hex(List<int> b) =>
      b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

  static Uint8List _nonce(Uint8List prefix, int i) {
    final n = Uint8List(24)..setRange(0, 16, prefix);
    ByteData.sublistView(n).setUint64(16, i);
    return n;
  }

  /// Encrypts [plain] and yields the `.opcb` bytes in pieces.
  /// Memory use is one chunk, not the whole file.
  Stream<List<int>> encrypt({
    required Stream<List<int>> plain,
    required Uint8List masterKey,
    required BackupMeta meta,
  }) async* {
    final dek = randomBytes(32);
    final prefix = randomBytes(16);
    final wrappedDek = await wrapKey(masterKey, dek, _aadDek);
    final metaBox = await _aead.encrypt(
      utf8.encode(jsonEncode(meta.toJson())),
      secretKey: SecretKey(dek),
      nonce: randomBytes(24),
      aad: _aadMeta,
    );
    final metaBytes = metaBox.concatenation();

    final head = BytesBuilder()
      ..add(_magic)
      ..addByte(1)
      ..add(_u32(chunkSize))
      ..add(prefix)
      ..add(_u16(wrappedDek.length))
      ..add(wrappedDek)
      ..add(_u32(metaBytes.length))
      ..add(metaBytes);
    yield head.toBytes();

    final key = SecretKey(dek);
    var index = 0;
    // Hold one full chunk back so the last one can be sealed as final.
    Uint8List? pending;
    await for (final piece in _rechunk(plain, chunkSize)) {
      if (pending != null) {
        yield await _seal(key, prefix, index++, pending, false);
      }
      pending = piece;
    }
    yield await _seal(key, prefix, index, pending ?? Uint8List(0), true);
  }

  Future<List<int>> _seal(SecretKey key, Uint8List prefix, int i,
      Uint8List data, bool isFinal) async {
    final box = await _aead.encrypt(data,
        secretKey: key, nonce: _nonce(prefix, i), aad: [isFinal ? 1 : 0]);
    return [...box.cipherText, ...box.mac.bytes];
  }

  /// Decrypts an `.opcb` stream. Yields plaintext; throws
  /// [CorruptBackupException] / [WrongSecretException]. Read [meta] with
  /// [readMeta] first if you need it. Plaintext is only trustworthy once the
  /// stream completed without error.
  Stream<List<int>> decrypt({
    required Stream<List<int>> encrypted,
    required Uint8List masterKey,
    void Function(BackupMeta meta)? onMeta,
  }) async* {
    final r = _Reader(encrypted);
    final magic = await r.take(5);
    if (magic == null ||
        !_listEq(magic.sublist(0, 4), _magic) ||
        magic[4] != 1) {
      throw CorruptBackupException('Not an Open POS Cloud Backup file.');
    }
    final cs = ByteData.sublistView(await r.need(4)).getUint32(0);
    if (cs < 1024 || cs > 16 * 1024 * 1024) {
      throw CorruptBackupException('Bad chunk size.');
    }
    final prefix = await r.need(16);
    final dekLen = ByteData.sublistView(await r.need(2)).getUint16(0);
    final wrappedDek = await r.need(dekLen);
    final metaLen = ByteData.sublistView(await r.need(4)).getUint32(0);
    if (metaLen > 1 << 20) throw CorruptBackupException('Bad header.');
    final metaBytes = await r.need(metaLen);

    final dek = await unwrapKey(masterKey, wrappedDek, _aadDek);
    final key = SecretKey(dek);
    try {
      final clear = await _aead.decrypt(
          SecretBox.fromConcatenation(metaBytes,
              nonceLength: 24, macLength: _macLen),
          secretKey: key,
          aad: _aadMeta);
      onMeta?.call(BackupMeta.fromJson(
          jsonDecode(utf8.decode(clear)) as Map<String, dynamic>));
    } on SecretBoxAuthenticationError {
      throw CorruptBackupException('Header failed its integrity check.');
    }

    final blockLen = cs + _macLen;
    var index = 0;
    Uint8List? block = await r.take(blockLen);
    if (block == null) throw CorruptBackupException('Backup is truncated.');
    while (true) {
      final next = block!.length == blockLen ? await r.take(blockLen) : null;
      final isFinal = next == null;
      yield await _open(key, prefix, index++, block, isFinal);
      if (isFinal) break;
      block = next;
    }
  }

  Future<List<int>> _open(SecretKey key, Uint8List prefix, int i,
      Uint8List block, bool isFinal) async {
    if (block.length < _macLen) {
      throw CorruptBackupException('Backup is truncated.');
    }
    try {
      return await _aead.decrypt(
        SecretBox(block.sublist(0, block.length - _macLen),
            nonce: _nonce(prefix, i),
            mac: Mac(block.sublist(block.length - _macLen))),
        secretKey: key,
        aad: [isFinal ? 1 : 0],
      );
    } on SecretBoxAuthenticationError {
      throw CorruptBackupException(
          'Backup is damaged or incomplete (chunk $i).');
    }
  }

  // ---- file helpers ----------------------------------------------------

  /// Encrypts [src] into [dest]. Returns the metadata that was sealed.
  Future<BackupMeta> encryptFile({
    required File src,
    required File dest,
    required Uint8List masterKey,
    String kind = 'manual',
    int? schemaVersion,
    DateTime? now,
    bool Function()? cancelled,
  }) async {
    final meta = BackupMeta(
      schemaVersion: schemaVersion,
      kind: kind,
      createdAt: now ?? DateTime.now(),
      size: await src.length(),
      sha256: await sha256OfFile(src),
    );
    final sink = dest.openWrite();
    try {
      // [cancelled] is checked between chunks: a stop lands within one.
      await for (final c
          in encrypt(plain: src.openRead(), masterKey: masterKey, meta: meta)) {
        if (cancelled?.call() ?? false) throw CancelledException();
        sink.add(c);
      }
    } finally {
      await sink.close();
    }
    return meta;
  }

  /// Decrypts [src] into [dest] and verifies size and SHA-256. On any
  /// failure [dest] is deleted, so no partial plaintext is left behind.
  Future<BackupMeta> decryptFile({
    required File src,
    required File dest,
    required Uint8List masterKey,
  }) async {
    BackupMeta? meta;
    final sha = Sha256().newHashSink();
    var size = 0;
    final sink = dest.openWrite();
    try {
      await for (final c in decrypt(
          encrypted: src.openRead(),
          masterKey: masterKey,
          onMeta: (m) => meta = m)) {
        sha.add(c);
        size += c.length;
        sink.add(c);
      }
      await sink.close();
      sha.close();
      final digest = _hex((await sha.hash()).bytes);
      if (meta == null || size != meta!.size || digest != meta!.sha256) {
        throw CorruptBackupException('Backup does not match its checksum.');
      }
      return meta!;
    } catch (_) {
      try {
        await sink.close();
      } catch (_) {}
      if (await dest.exists()) await dest.delete();
      rethrow;
    }
  }

  // ---- helpers ---------------------------------------------------------

  static Uint8List _u32(int v) =>
      Uint8List(4)..buffer.asByteData().setUint32(0, v);
  static Uint8List _u16(int v) =>
      Uint8List(2)..buffer.asByteData().setUint16(0, v);
  static bool _listEq(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// Re-slices an arbitrary byte stream into exact [size] pieces (the last one
/// may be shorter). Exposed for upload chunking and tests.
Stream<Uint8List> rechunk(Stream<List<int>> s, int size) => _rechunk(s, size);

Stream<Uint8List> _rechunk(Stream<List<int>> s, int size) async* {
  final buf = BytesBuilder(copy: false);
  var have = 0;
  await for (final piece in s) {
    var data = piece is Uint8List ? piece : Uint8List.fromList(piece);
    while (data.isNotEmpty) {
      final room = size - have;
      if (data.length < room) {
        buf.add(data);
        have += data.length;
        data = Uint8List(0);
      } else {
        buf.add(data.sublist(0, room));
        yield buf.takeBytes();
        have = 0;
        data = data.sublist(room);
      }
    }
  }
  if (have > 0) yield buf.takeBytes();
}

/// Pull-style exact-length reader over a byte stream.
class _Reader {
  _Reader(Stream<List<int>> s) : _it = StreamIterator(s);
  final StreamIterator<List<int>> _it;
  Uint8List _buf = Uint8List(0);

  /// Up to [n] bytes; fewer only at end of stream; null if none left.
  Future<Uint8List?> take(int n) async {
    while (_buf.length < n && await _it.moveNext()) {
      _buf = Uint8List.fromList([..._buf, ..._it.current]);
    }
    if (_buf.isEmpty) return null;
    final k = n < _buf.length ? n : _buf.length;
    final out = _buf.sublist(0, k);
    _buf = _buf.sublist(k);
    return out;
  }

  Future<Uint8List> need(int n) async {
    final b = n == 0 ? Uint8List(0) : await take(n);
    if (b == null || b.length != n) {
      throw CorruptBackupException('Backup is truncated.');
    }
    return b;
  }
}
