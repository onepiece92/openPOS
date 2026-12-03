// Ported from the Open POS Cloud backup companion (app/lib/crypto/), same
// envelope. The security review may swap the primitives for libsodium
// later; the format stays.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:uuid/uuid.dart';

import 'package:pos_app/features/cloud_backup/crypto/envelope.dart';
import 'package:pos_app/features/cloud_backup/crypto/errors.dart';

/// `.opcb` file format, version 2. All integers big-endian.
///
/// The header H is the first [BackupCrypto.headerLength] (57) bytes:
///
///   "OPCB" | version u8 (2) | chunkSize u32 | noncePrefix[16]
///   | userId[16] | backupId[16]
///
/// userId is the account's auth uid and backupId the app's own v4 id for
/// this backup (the server's backups.id), both as raw UUID bytes. Then:
///
///   wrappedDekLen u16 | wrappedDek (nonce24 || ct32 || tag16)
///   | metaLen u32 | metaBox (nonce24 || ct || tag16)
///   | chunk* where every chunk is ct || tag16
///
/// Every AEAD binds H, so no header byte can change without failing:
///   DEK wrap (under the master key): AAD = "opcb/v2/dek"   || H
///   meta (JSON, under the DEK):      AAD = "opcb/v2/meta"  || H
///   chunk i (under the DEK):         AAD = "opcb/v2/chunk" || H || isFinal u8
/// with chunk nonce = noncePrefix || i (u64). Every chunk but the last holds
/// exactly chunkSize plaintext bytes, so the last chunk is the one with
/// nothing after it. A truncated file ends on a chunk sealed as "not
/// final", which fails authentication.
///
/// Before any AEAD the reader compares the header's ids with the ones it
/// was asked for ([BackupMismatchException]): the server cannot pass off
/// another backup, or another account's, as the chosen one.
///
/// Version 1 (no ids, constant AADs) was only ever made by test builds and
/// is refused ([OldBackupFormatException]).
class BackupMeta {
  BackupMeta({
    required this.schemaVersion,
    required this.kind,
    required this.createdAt,
    required this.size,
    required this.sha256,
    this.deviceId,
    this.deviceName,
  });

  /// The sealed meta's format version.
  static const version = 2;

  /// Open POS's database schemaVersion: authoritative for "newer app".
  final int schemaVersion;
  final String kind; // 'manual' | 'auto'
  final DateTime createdAt;
  final int size;
  final String sha256; // hex of the plaintext zip

  /// The install that made it (see CloudDevice).
  final String? deviceId;
  final String? deviceName;

  Map<String, dynamic> toJson() => {
        'v': version,
        'schemaVersion': schemaVersion,
        'kind': kind,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'size': size,
        'sha256': sha256,
        'deviceId': deviceId,
        'deviceName': deviceName,
      };

  /// Throws [CorruptBackupException] unless `v` is 2 and every required
  /// field (schemaVersion included) is there.
  factory BackupMeta.fromJson(Map<String, dynamic> j) {
    final sv = j['schemaVersion'];
    if (j['v'] != version || sv is! int) {
      throw CorruptBackupException('Backup details are missing.');
    }
    try {
      return BackupMeta(
        schemaVersion: sv,
        kind: j['kind'] as String,
        createdAt: DateTime.parse(j['createdAt'] as String),
        size: j['size'] as int,
        sha256: j['sha256'] as String,
        deviceId: j['deviceId'] as String?,
        deviceName: j['deviceName'] as String?,
      );
    } on TypeError {
      throw CorruptBackupException('Backup details are missing.');
    } on FormatException {
      throw CorruptBackupException('Backup details are missing.');
    }
  }
}

class BackupCrypto {
  const BackupCrypto({this.chunkSize = defaultChunkSize});

  static const defaultChunkSize = 64 * 1024;
  static const formatVersion = 2;

  /// Length of the header H that every AAD binds.
  static const headerLength = 4 + 1 + 4 + 16 + 16 + 16;

  /// The wrapped DEK: nonce 24 + key 32 + tag 16.
  static const wrappedDekLength = 24 + 32 + 16;
  static const _magic = [0x4f, 0x50, 0x43, 0x42]; // OPCB
  static const _macLen = 16;
  static final _aadDek = utf8.encode('opcb/v2/dek');
  static final _aadMeta = utf8.encode('opcb/v2/meta');
  static final _aadChunk = utf8.encode('opcb/v2/chunk');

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

  /// The 16 raw bytes of a UUID string (any case), or null when it is not
  /// one.
  static Uint8List? uuidBytes(String s) {
    try {
      return Uuid.parseAsByteList(s, validationMode: ValidationMode.nonStrict);
    } on FormatException {
      return null;
    }
  }

  static Uint8List _uuidOrThrow(String s, String name) =>
      uuidBytes(s) ?? (throw ArgumentError.value(s, name, 'not a UUID'));

  static Uint8List _header(
      int chunkSize, Uint8List prefix, Uint8List user, Uint8List backup) {
    return (BytesBuilder()
          ..add(_magic)
          ..addByte(formatVersion)
          ..add(_u32(chunkSize))
          ..add(prefix)
          ..add(user)
          ..add(backup))
        .toBytes();
  }

  static List<int> _cat(List<int> a, List<int> b) => [...a, ...b];

  /// Encrypts [plain] for account [userId] as backup [backupId] and yields
  /// the `.opcb` bytes in pieces. Memory use is one chunk, not the whole
  /// file.
  Stream<List<int>> encrypt({
    required Stream<List<int>> plain,
    required Uint8List masterKey,
    required BackupMeta meta,
    required String userId,
    required String backupId,
  }) async* {
    final h = _header(chunkSize, randomBytes(16),
        _uuidOrThrow(userId, 'userId'), _uuidOrThrow(backupId, 'backupId'));
    final prefix = h.sublist(9, 25);
    final dek = randomBytes(32);
    final wrappedDek = await wrapKey(masterKey, dek, _cat(_aadDek, h));
    final metaBox = await _aead.encrypt(
      utf8.encode(jsonEncode(meta.toJson())),
      secretKey: SecretKey(dek),
      nonce: randomBytes(24),
      aad: _cat(_aadMeta, h),
    );
    final metaBytes = metaBox.concatenation();

    final head = BytesBuilder()
      ..add(h)
      ..add(_u16(wrappedDek.length))
      ..add(wrappedDek)
      ..add(_u32(metaBytes.length))
      ..add(metaBytes);
    yield head.toBytes();

    final key = SecretKey(dek);
    final chunkAad = _cat(_aadChunk, h);
    var index = 0;
    // Hold one full chunk back so the last one can be sealed as final.
    Uint8List? pending;
    await for (final piece in _rechunk(plain, chunkSize)) {
      if (pending != null) {
        yield await _seal(key, prefix, chunkAad, index++, pending, false);
      }
      pending = piece;
    }
    yield await _seal(
        key, prefix, chunkAad, index, pending ?? Uint8List(0), true);
  }

  Future<List<int>> _seal(SecretKey key, Uint8List prefix, List<int> aad, int i,
      Uint8List data, bool isFinal) async {
    final box = await _aead.encrypt(data,
        secretKey: key,
        nonce: _nonce(prefix, i),
        aad: [...aad, isFinal ? 1 : 0]);
    return [...box.cipherText, ...box.mac.bytes];
  }

  /// Decrypts an `.opcb` stream that must be backup [expectedBackupId] of
  /// account [expectedUserId]. Yields plaintext; throws
  /// [OldBackupFormatException] (version 1), [BackupMismatchException]
  /// (other ids, before any decryption) or [CorruptBackupException]
  /// (anything else, a DEK that will not open included: the caller is
  /// already unlocked). [onMeta] gets the sealed metadata before the
  /// first plaintext. Plaintext is only trustworthy once the stream
  /// completed without error.
  Stream<List<int>> decrypt({
    required Stream<List<int>> encrypted,
    required Uint8List masterKey,
    required String expectedUserId,
    required String expectedBackupId,
    void Function(BackupMeta meta)? onMeta,
  }) async* {
    final r = _Reader(encrypted);
    final magic = await r.take(5);
    if (magic == null ||
        magic.length < 5 ||
        !_listEq(magic.sublist(0, 4), _magic)) {
      throw CorruptBackupException('Not an Open POS Cloud Backup file.');
    }
    if (magic[4] == 1) throw OldBackupFormatException();
    if (magic[4] != formatVersion) {
      throw CorruptBackupException('This backup was made by a newer version '
          'of Open POS. Update the app to restore it.');
    }
    final h = Uint8List.fromList([...magic, ...await r.need(4 + 16 + 32)]);
    // The ids first: a file that is not the chosen backup is refused
    // before any key is used on it.
    final wantUser = uuidBytes(expectedUserId);
    final wantBackup = uuidBytes(expectedBackupId);
    if (wantUser == null ||
        wantBackup == null ||
        !_listEq(h.sublist(25, 41), wantUser) ||
        !_listEq(h.sublist(41, 57), wantBackup)) {
      throw BackupMismatchException();
    }
    final cs = ByteData.sublistView(h).getUint32(5);
    if (cs < 1024 || cs > 16 * 1024 * 1024) {
      throw CorruptBackupException('Bad chunk size.');
    }
    final prefix = h.sublist(9, 25);
    // Lengths are checked before use: a hostile value must read as a
    // damaged file, not as some other error.
    final dekLen = ByteData.sublistView(await r.need(2)).getUint16(0);
    if (dekLen != wrappedDekLength) throw CorruptBackupException('Bad header.');
    final wrappedDek = await r.need(dekLen);
    final metaLen = ByteData.sublistView(await r.need(4)).getUint32(0);
    if (metaLen < 24 + _macLen || metaLen > 1 << 20) {
      throw CorruptBackupException('Bad header.');
    }
    final metaBytes = await r.need(metaLen);

    // The caller is already unlocked (its key passed the key check), so a
    // DEK that will not open means a damaged or altered file, never a wrong
    // passphrase: saying so keeps anyone from resetting good keys.
    final Uint8List dek;
    try {
      dek = await unwrapKey(masterKey, wrappedDek, _cat(_aadDek, h));
    } on WrongSecretException {
      throw CorruptBackupException('Header failed its integrity check.');
    }
    final key = SecretKey(dek);
    final List<int> clear;
    try {
      clear = await _aead.decrypt(
          SecretBox.fromConcatenation(metaBytes,
              nonceLength: 24, macLength: _macLen),
          secretKey: key,
          aad: _cat(_aadMeta, h));
    } on SecretBoxAuthenticationError {
      throw CorruptBackupException('Header failed its integrity check.');
    }
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(clear));
    } on FormatException {
      throw CorruptBackupException('Backup details are missing.');
    }
    if (json is! Map<String, dynamic>) {
      throw CorruptBackupException('Backup details are missing.');
    }
    // Always parsed: a file without valid sealed meta is refused even when
    // the caller does not want it.
    final meta = BackupMeta.fromJson(json);
    onMeta?.call(meta);

    final chunkAad = _cat(_aadChunk, h);
    final blockLen = cs + _macLen;
    var index = 0;
    Uint8List? block = await r.take(blockLen);
    if (block == null) throw CorruptBackupException('Backup is truncated.');
    while (true) {
      final next = block!.length == blockLen ? await r.take(blockLen) : null;
      final isFinal = next == null;
      yield await _open(key, prefix, chunkAad, index++, block, isFinal);
      if (isFinal) break;
      block = next;
    }
  }

  Future<List<int>> _open(SecretKey key, Uint8List prefix, List<int> aad, int i,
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
        aad: [...aad, isFinal ? 1 : 0],
      );
    } on SecretBoxAuthenticationError {
      throw CorruptBackupException(
          'Backup is damaged or incomplete (chunk $i).');
    }
  }

  // ---- file helpers ----------------------------------------------------

  /// Encrypts [src] into [dest] for account [userId] as backup [backupId].
  /// Returns the metadata that was sealed.
  Future<BackupMeta> encryptFile({
    required File src,
    required File dest,
    required Uint8List masterKey,
    required String userId,
    required String backupId,
    required int schemaVersion,
    String kind = 'manual',
    String? deviceId,
    String? deviceName,
    DateTime? now,
    bool Function()? cancelled,
  }) async {
    final meta = BackupMeta(
      schemaVersion: schemaVersion,
      kind: kind,
      createdAt: now ?? DateTime.now(),
      size: await src.length(),
      sha256: await sha256OfFile(src),
      deviceId: deviceId,
      deviceName: deviceName,
    );
    final sink = dest.openWrite();
    try {
      // [cancelled] is checked between chunks: a stop lands within one.
      await for (final c in encrypt(
          plain: src.openRead(),
          masterKey: masterKey,
          meta: meta,
          userId: userId,
          backupId: backupId)) {
        if (cancelled?.call() ?? false) throw CancelledException();
        sink.add(c);
      }
    } finally {
      await sink.close();
    }
    return meta;
  }

  /// Decrypts [src] (backup [expectedBackupId] of [expectedUserId]) into
  /// [dest] and verifies size and SHA-256. On any failure [dest] is
  /// deleted, so no partial plaintext is left behind.
  Future<BackupMeta> decryptFile({
    required File src,
    required File dest,
    required Uint8List masterKey,
    required String expectedUserId,
    required String expectedBackupId,
  }) async {
    BackupMeta? meta;
    final sha = Sha256().newHashSink();
    var size = 0;
    final sink = dest.openWrite();
    try {
      await for (final c in decrypt(
          encrypted: src.openRead(),
          masterKey: masterKey,
          expectedUserId: expectedUserId,
          expectedBackupId: expectedBackupId,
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
