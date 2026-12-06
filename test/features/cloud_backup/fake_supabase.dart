import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:pos_app/features/cloud_backup/config.dart';
import 'package:pos_app/features/cloud_backup/data/apple_sign_in.dart';
import 'package:pos_app/features/cloud_backup/data/billing.dart';
import 'package:pos_app/features/cloud_backup/data/models.dart';

const kFakeUrl = 'https://ref.supabase.co';
const kFakeConfig = CloudConfig(supabaseUrl: kFakeUrl, anonKey: 'anon-key');
const kFakeUserId = '11111111-2222-3333-4444-555555555555';

/// The Apple ID (its stable `sub`) the fake user signs in with.
const kFakeAppleSub = '000123.abcdef0123456789.0042';

/// A fake Apple identity token: JWT-shaped (unsigned), with the Apple ID
/// as `sub` and the hex SHA-256 of the nonce, as Apple embeds it.
String fakeAppleIdToken(String rawNonce, {String sub = kFakeAppleSub}) {
  String b64(Object o) =>
      base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
  return '${b64({'alg': 'RS256'})}.${b64({
        'iss': 'https://appleid.apple.com',
        'aud': 'com.brandbuilder.openpos',
        'sub': sub,
        'nonce': fakeSha256Hex(rawNonce),
      })}.sig';
}

String fakeSha256Hex(String s) => sha256.convert(utf8.encode(s)).toString();

/// An in-memory stand-in for the Supabase project, speaking the same HTTP
/// as the real one for every call Cloud backup makes. No socket is opened:
/// it is an `http` [MockClient].
///
/// Like the real one it keeps accounts apart: every function acts for the
/// signed-in user (the token's), lists and serves only that user's
/// backups, and answers another account's backup id with 404 (or, for
/// begin-upload, 409 backup_id_taken). A row in [backups] without a
/// `user_id` is [kFakeUserId]'s.
class FakeSupabase {
  FakeSupabase({this.access = 'upload'});

  /// What `my_access()` answers.
  String access;

  /// list-backups: the account's subscription rows (empty: it never had
  /// one) and `read_only_until` (the server sends it only while access is
  /// `read` and a lapse date is known).
  List<Map<String, Object?>> entitlements = [];
  Object? readOnlyUntil;

  /// verify-purchase answers this error (status, code, message).
  (int, String, String)? verifyFails;

  /// list-backups (the listing, not a download) answers 500.
  bool failListBackups = false;
  final backups = <Map<String, dynamic>>[];
  final objects = <String, Uint8List>{};
  final requests = <http.BaseRequest>[];

  /// Apple ID (`sub`) -> user id: GoTrue's identities table. The fake
  /// user's Apple ID is [kFakeUserId]; any other one gets a new user.
  final appleUsers = <String, String>{kFakeAppleSub: kFakeUserId};

  /// Every id_token sign-in body, in order.
  final appleSignIns = <Map<String, dynamic>>[];

  /// Every delete-account body, in order.
  final deleteBodies = <Map<String, dynamic>>[];
  int tokenSerial = 0;
  int refreshes = 0;
  int verifyPurchases = 0;
  final verifyBodies = <Map<String, dynamic>>[];
  bool deleted = false;

  /// No connection: every request fails as a socket error would.
  bool offline = false;

  /// The `kind` of every begin-upload, in order.
  final uploadKinds = <String>[];

  /// Every begin-upload body, in order.
  final beginBodies = <Map<String, dynamic>>[];

  /// When set, begin-upload answers with this id instead of the one the
  /// app sent (a server that swaps backups).
  String? Function(String sent)? ticketId;

  /// When set, begin-upload answers with this object path instead of the
  /// real one (a server pointing the upload somewhere else).
  String Function(String path)? ticketPath;

  /// abort-upload calls, by upload id.
  final aborted = <String>[];

  /// The account's space (2 GiB, as the server).
  int quotaBytes = 2147483648;

  /// Where download links point (null: the project itself).
  String? downloadUrlBase;

  /// The next delete-backup fails as the server's does (500 db_error,
  /// nothing deleted, safe to retry).
  bool failNextDelete = false;

  /// TUS: the next upload-create fails (500).
  bool failTusCreate = false;

  /// Called when a TUS upload is created (before any chunk).
  void Function()? onTusCreate;

  /// The server's clock for pending-session expiry.
  DateTime Function() now = DateTime.now;

  /// The signed-in account's backups (the only ones a request can reach).
  Iterable<Map<String, dynamic>> get _mine =>
      backups.where((b) => (b['user_id'] ?? kFakeUserId) == _lastUserId);

  int get usageBytes =>
      _mine.fold(0, (n, b) => n + (b['size_bytes'] as num).toInt());

  /// download_id requests answered 404 because the backup is another
  /// account's.
  int foreignDownloadsRefused = 0;

  /// When set, the next authed request answers 401 (an expired token the
  /// client must refresh).
  bool expireNextToken = false;

  /// delete-account needs a recent sign-in.
  bool _freshSignIn = false;

  /// The last sign-in is too old for delete-account (over 10 minutes).
  void staleSignIn() => _freshSignIn = false;
  String? _validToken;
  String? _refreshToken;
  final _tus = <String, BytesBuilder>{};
  final _tusTarget = <String, String>{};
  final _pending = <String, String>{}; // backup id -> object path
  final _pendingMeta = <String, Map<String, dynamic>>{};
  final _finished = <String>{};

  int get count => requests.length;
  List<String> get paths =>
      [for (final r in requests) '${r.method} ${r.url.path}'];

  late final MockClient client = MockClient(_handle);

  http.Response _json(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status,
          headers: {'content-type': 'application/json'});

  http.Response _err(int status, String code, String message) =>
      _json({'error': code, 'message': message}, status);

  // The session a refresh continues (GoTrue keeps the sign-in's amr).
  String _lastUserId = kFakeUserId;
  String _lastEmail = 'shop@example.com';
  String? _lastAppleSub;
  int? _lastSignInAt;

  /// A session. With [signInAt] (a Sign in with Apple), the access token is
  /// JWT-shaped with `amr: [{method: oauth, timestamp}]` like GoTrue's;
  /// otherwise a plain `access-N` (a sign-in long ago).
  Map<String, dynamic> _session(
      [String userId = kFakeUserId,
      String email = 'shop@example.com',
      String? appleSub,
      int? signInAt]) {
    tokenSerial++;
    _lastUserId = userId;
    _lastEmail = email;
    _lastAppleSub = appleSub;
    _lastSignInAt = signInAt;
    String b64(Object o) =>
        base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
    _validToken = signInAt == null
        ? 'access-$tokenSerial'
        : '${b64({'alg': 'HS256'})}.${b64({
                'sub': userId,
                'n': tokenSerial,
                'amr': [
                  {'method': 'oauth', 'timestamp': signInAt}
                ],
              })}.sig';
    _refreshToken = 'refresh-$tokenSerial';
    return {
      'access_token': _validToken,
      'refresh_token': _refreshToken,
      'token_type': 'bearer',
      'expires_in': 3600,
      'user': {
        'id': userId,
        'email': email,
        'identities': [
          if (appleSub != null)
            {
              'id': appleSub,
              'provider': 'apple',
              'identity_data': {'sub': appleSub, 'email': email},
            },
        ],
      },
    };
  }

  Future<http.Response> _handle(http.Request r) async {
    requests.add(r);
    if (offline) throw const SocketException('Network is unreachable');
    final path = r.url.path;
    // A signed URL is its own authorisation; everything else needs the key.
    if (!path.startsWith('/storage/v1/object/download/') &&
        r.headers['apikey'] != kFakeConfig.anonKey) {
      return _err(401, 'no_api_key', 'No API key.');
    }
    Map<String, dynamic> body() => r.body.isEmpty
        ? const {}
        : Map<String, dynamic>.from(jsonDecode(r.body) as Map);

    // ── auth (no user token needed) ──
    if (path == '/auth/v1/token' &&
        r.url.queryParameters['grant_type'] == 'id_token') {
      // GoTrue's native sign-in: the token's nonce must be the SHA-256 of
      // the raw nonce sent with it; the Apple ID picks the user.
      final b = body();
      appleSignIns.add(b);
      final claims = jwtPayload('${b['id_token']}');
      final sub = claims?['sub'];
      if (b['provider'] != 'apple' ||
          sub is! String ||
          claims!['nonce'] != fakeSha256Hex('${b['nonce']}')) {
        return _json({
          'error_code': 'bad_jwt',
          'msg': 'Bad ID token',
        }, 400);
      }
      final id = appleUsers.putIfAbsent(
          sub,
          () =>
              '99999999-0000-4000-8000-${'${appleUsers.length}'.padLeft(12, '0')}');
      _freshSignIn = true;
      deleted = false;
      return _json(_session(id, '$sub@privaterelay.appleid.com', sub,
          now().millisecondsSinceEpoch ~/ 1000));
    }
    if (path == '/auth/v1/token') {
      if (body()['refresh_token'] != _refreshToken) {
        return _json({
          'error_code': 'refresh_token_not_found',
          'msg': 'Invalid Refresh Token'
        }, 400);
      }
      refreshes++;
      return _json(
          _session(_lastUserId, _lastEmail, _lastAppleSub, _lastSignInAt));
    }

    // ── TUS (storage host) ──
    if (r.url.host == 'ref.storage.supabase.co') {
      if (!_authOk(r)) return _err(401, 'unauthorized', 'Bad token.');
      if (r.method == 'POST') {
        if (failTusCreate) {
          failTusCreate = false;
          return http.Response('', 500);
        }
        onTusCreate?.call();
        final meta = _tusMeta(r.headers['Upload-Metadata']!);
        final id = 'up${_tus.length}';
        _tus[id] = BytesBuilder();
        _tusTarget[id] = meta['objectName']!;
        return http.Response('', 201,
            headers: {'location': '/storage/v1/upload/resumable/$id'});
      }
      final id = path.split('/').last;
      final b = _tus[id]!;
      if (r.method == 'HEAD') {
        return http.Response('', 200,
            headers: {'upload-offset': '${b.length}'});
      }
      if (int.parse(r.headers['Upload-Offset']!) != b.length) {
        return http.Response('', 409);
      }
      b.add(r.bodyBytes);
      objects[_tusTarget[id]!] = Uint8List.fromList(b.toBytes());
      return http.Response('', 204, headers: {'upload-offset': '${b.length}'});
    }

    // ── signed download ──
    if (path.startsWith('/storage/v1/object/download/')) {
      final obj = path.substring('/storage/v1/object/download/backups/'.length);
      final bytes = objects[obj];
      if (bytes == null || r.url.queryParameters['token'] != 'signed') {
        return http.Response('', 404);
      }
      return http.Response.bytes(bytes, 200);
    }

    if (!_authOk(r)) return _err(401, 'unauthorized', 'JWT expired');
    if (deleted) return _err(401, 'unauthorized', 'User not found');

    if (path == '/auth/v1/logout') return http.Response('', 204);
    if (path == '/rest/v1/rpc/my_access') return _json(access);
    if (path.startsWith('/functions/v1/')) {
      final fn = path.substring('/functions/v1/'.length);
      switch (fn) {
        case 'begin-upload':
          final b = body();
          beginBodies.add(b);
          final kind = b['kind'];
          final deviceId = b['device_id'];
          final rawName = b['device_name'];
          final name = rawName == null ? null : '$rawName'.trim();
          final sentId = b['backup_id'];
          final sv = b['schema_version'];
          final sum = b['sha256'];
          if ((kind != 'auto' && kind != 'manual') ||
              sum is! String ||
              !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(sum) ||
              deviceId is! String ||
              !_uuid.hasMatch(deviceId) ||
              sentId is! String ||
              !_uuid.hasMatch(sentId) ||
              (sv != null && (sv is! int || sv < 1 || sv > 100000)) ||
              (name != null && (name.isEmpty || name.length > 60))) {
            return _err(400, 'bad_request', 'Bad request.');
          }
          if (access == 'read') {
            return _err(402, 'read_only', 'Your subscription has lapsed.');
          }
          if (access != 'upload') {
            return _err(402, 'not_entitled',
                'A Cloud Backup subscription is needed to upload.');
          }
          // Stale pending sessions (over 10 min) are expired first.
          _pendingMeta.removeWhere((id, m) {
            final old = now().difference(m['at'] as DateTime) >
                const Duration(minutes: 10);
            if (old) _pending.remove(id);
            return old;
          });
          if (_pending.isNotEmpty) {
            return _err(409, 'too_many_pending',
                'Another upload is still in progress.');
          }
          final size = (b['size_bytes'] as num).toInt();
          if (size > 262144000) {
            return _err(413, 'too_large', 'This backup is larger than 250 MB.');
          }
          if (usageBytes + size > quotaBytes) {
            return _json({
              'error': 'over_quota',
              'message': 'Your cloud space (2 GB) is full.',
              'used_bytes': usageBytes,
              'quota_bytes': quotaBytes,
            }, 413);
          }
          // The app's own id: used once, ever (any session or backup).
          if (_pending.containsKey(sentId) ||
              _finished.contains(sentId) ||
              aborted.contains(sentId) ||
              backups.any((x) => x['id'] == sentId)) {
            return _err(409, 'backup_id_taken', 'This backup_id is used.');
          }
          uploadKinds.add(kind as String);
          final id = ticketId?.call(sentId) ?? sentId;
          final objectPath = '$_lastUserId/$id.opcb';
          _pending[id] = objectPath;
          _pendingMeta[id] = {
            'at': now(),
            'user_id': _lastUserId,
            'sha256': sum.toLowerCase(),
            'kind': kind,
            'device_id': deviceId,
            'device_name': name,
            'schema_version': sv,
          };
          return _json({
            'backup_id': id,
            'bucket': 'backups',
            'object_path': ticketPath?.call(objectPath) ?? objectPath,
            'declared_size': size,
            'expires_at':
                now().add(const Duration(hours: 24)).toUtc().toIso8601String(),
            'content_type': 'application/octet-stream',
            'device_id': deviceId,
            'device_name': name,
            'schema_version': sv,
            'sha256': sum.toLowerCase(),
          });
        case 'finish-upload':
          final id = body()['backup_id'] as String;
          if (_pendingMeta[id]?['user_id'] != _lastUserId) {
            return _err(404, 'session_not_found', 'Upload not found.');
          }
          final objectPath = _pending.remove(id);
          final meta = _pendingMeta.remove(id);
          if (objectPath == null || !objects.containsKey(objectPath)) {
            return _err(
                409, 'object_missing', 'The file has not finished uploading.');
          }
          _finished.add(id);
          final row = {
            'id': id,
            'user_id': _lastUserId,
            'sha256': meta?['sha256'],
            'object_path': objectPath,
            'size_bytes': objects[objectPath]!.length,
            'kind': meta?['kind'] ?? 'manual',
            'tier': 'daily',
            'device_id': meta?['device_id'],
            'device_name': meta?['device_name'],
            // The server's clock, once the upload is done.
            'created_at': now().toUtc().toIso8601String(),
            if (meta?['schema_version'] != null)
              'schema_version': meta!['schema_version'],
          };
          backups.add(row);
          return _json({'backup': row, 'pruned': []});
        case 'abort-upload':
          final id = body()['upload_id'];
          if (id is! String) return _err(400, 'bad_request', 'Bad upload_id.');
          if (_finished.contains(id)) {
            return _err(409, 'session_not_pending', 'Already finished.');
          }
          final owner = _pendingMeta[id]?['user_id'];
          if (owner != null && owner != _lastUserId) {
            return _err(404, 'not_found', 'Upload not found.');
          }
          if (_pending.remove(id) == null && !aborted.contains(id)) {
            return _err(404, 'not_found', 'Upload not found.');
          }
          _pendingMeta.remove(id);
          aborted.add(id);
          return _json({'aborted': true, 'upload_id': id});
        case 'delete-backup':
          final id = body()['backup_id'];
          if (id is! String) return _err(400, 'bad_request', 'Bad backup_id.');
          if (failNextDelete) {
            failNextDelete = false;
            return _err(500, 'db_error', 'Try again.');
          }
          // Another account's backup looks the same as none at all.
          final i = backups.indexWhere((b) =>
              b['id'] == id && (b['user_id'] ?? kFakeUserId) == _lastUserId);
          if (i < 0) return _err(404, 'not_found', 'Backup not found.');
          final row = backups.removeAt(i);
          objects.remove(row['object_path'] ?? '$kFakeUserId/$id.opcb');
          return _json({'deleted': true, 'backup_id': id});
        case 'list-backups':
          final dl = body()['download_id'];
          if (dl == null && failListBackups) {
            return _err(500, 'db_error', 'Try again.');
          }
          if (dl != null) {
            if (access == 'none') {
              return _err(402, 'not_entitled', 'A subscription is needed.');
            }
            final row = _mine.where((b) => b['id'] == dl).firstOrNull;
            if (row == null) {
              if (backups.any((b) => b['id'] == dl)) foreignDownloadsRefused++;
              return _err(404, 'not_found', 'Backup not found.');
            }
            final obj = row['object_path'] ?? '$kFakeUserId/$dl.opcb';
            return _json({
              'url': '${downloadUrlBase ?? kFakeUrl}'
                  '/storage/v1/object/download/backups/$obj?token=signed',
              'expires_in': 60,
            });
          }
          final rows = [
            for (final b in _mine)
              {
                'id': b['id'],
                'size_bytes': b['size_bytes'],
                'kind': b['kind'] ?? 'manual',
                'tier': b['tier'] ?? 'daily',
                'device_id': b['device_id'],
                'device_name': b['device_name'] ?? b['device_label'],
                'created_at': b['created_at'],
                if (b.containsKey('schema_version'))
                  'schema_version': b['schema_version'],
                'sha256': b['sha256'],
              }
          ]..sort((a, b) =>
              (b['created_at'] as String).compareTo(a['created_at'] as String));
          return _json({
            'access': access,
            'backups': rows,
            'usage_bytes': usageBytes,
            'quota_bytes': quotaBytes,
            'max_backup_bytes': 262144000,
            'entitlements': entitlements,
            'read_only_until': readOnlyUntil,
          });
        case 'verify-purchase':
          verifyPurchases++;
          final b = body();
          verifyBodies.add(b);
          if (verifyFails case (final status, final code, final message)?) {
            return _err(status, code, message);
          }
          if (b['platform'] != 'apple' ||
              (b['receipt'] as String).split('.').length != 3) {
            return _err(400, 'unsupported_receipt',
                'Send the StoreKit 2 signed transaction (JWS).');
          }
          access = 'upload';
          return _json({'state': 'active', 'access': 'upload'});
        case 'delete-account':
          deleteBodies.add(body());
          if (!_freshSignIn) {
            return _err(401, 'reauth_required',
                'For safety, sign in again, then delete.');
          }
          deleted = true;
          backups
              .removeWhere((b) => (b['user_id'] ?? kFakeUserId) == _lastUserId);
          objects.removeWhere((path, _) => path.startsWith('$_lastUserId/'));
          return _json({'deleted': true, 'objects_removed': 1});
      }
    }
    return _err(404, 'not_found', 'No route $path');
  }

  static final _uuid =
      RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');

  /// Pending upload sessions (begun, not finished or aborted).
  int get pendingCount => _pending.length;

  bool _authOk(http.Request r) {
    if (expireNextToken) {
      expireNextToken = false;
      return false;
    }
    return r.headers['Authorization'] == 'Bearer $_validToken';
  }

  /// Signs the fake user in on the server side and returns the session
  /// JSON a client would have saved.
  Map<String, dynamic> serverSession() {
    final s = _session(kFakeUserId, 'shop@example.com', kFakeAppleSub);
    return {
      'access_token': s['access_token'],
      'refresh_token': s['refresh_token'],
      'expires_at': DateTime.now()
          .toUtc()
          .add(const Duration(hours: 1))
          .toIso8601String(),
      'user_id': kFakeUserId,
      'email': 'shop@example.com',
      'apple_sub': kFakeAppleSub,
    };
  }

  static Map<String, String> _tusMeta(String header) => {
        for (final pair in header.split(','))
          pair.split(' ')[0]: utf8.decode(base64.decode(pair.split(' ')[1])),
      };
}

/// Store billing without a store: two plans with store-style prices, and
/// purchases that complete with a JWS-shaped receipt.
class FakeBilling implements BillingService {
  final _out = StreamController<PurchaseEvent>.broadcast();
  final bought = <(String, String)>[];
  int restores = 0;
  int loads = 0;
  int entitlementReads = 0;

  /// What Transaction.currentEntitlements holds (null: nothing).
  PurchaseEvent? entitlement;

  /// A store event, as Transaction.updates would deliver it (a renewal).
  void emit(PurchaseEvent e) => _out.add(e);

  /// The entitlement lookup stays open until this completes (null: it
  /// answers [entitlement] at once).
  Completer<PurchaseEvent?>? entitlementSheet;

  @override
  Future<PurchaseEvent?> latestEntitlement() async {
    entitlementReads++;
    if (entitlementSheet case final open?) return open.future;
    return entitlement;
  }

  @override
  Stream<PurchaseEvent> get purchases => _out.stream;

  @override
  Future<List<Plan>> loadPlans() async {
    loads++;
    return [
      Plan(
          productId: CloudConfig.monthlyProductId,
          title: 'Monthly',
          price: r'$0.99',
          yearly: false),
      Plan(
          productId: CloudConfig.yearlyProductId,
          title: 'Yearly',
          price: r'$9.99',
          yearly: true),
    ];
  }

  /// The store's purchase sheet stays open until this completes (null:
  /// it closes at once).
  Completer<void>? sheet;

  /// Whether a closed sheet reports a purchase (false: the test emits
  /// what the store says, or nothing).
  bool buys = true;

  @override
  Future<void> buy(Plan p, {required String userId}) async {
    bought.add((p.productId, userId));
    await sheet?.future;
    if (buys) _out.add(PurchaseEvent(p.productId, 'header.payload.signature'));
  }

  /// The Apple Account has no Cloud backup subscription: a restore
  /// reports nothing.
  bool restoresNothing = false;

  /// The store's restore (and any sign-in it asks for) stays open until
  /// this completes (null: it answers at once).
  Completer<void>? restoreSheet;

  @override
  Future<void> restorePurchases() async {
    restores++;
    await restoreSheet?.future;
    if (restoresNothing) return;
    _out.add(PurchaseEvent(
        CloudConfig.monthlyProductId, 'header.payload.signature'));
  }

  @override
  void dispose() => _out.close();
}

/// The Sign in with Apple sheet without a sheet: answers with a fake
/// identity token for [sub], or as if the user closed it, or failed.
class FakeAppleSignIn extends AppleSignIn {
  FakeAppleSignIn();

  /// What the next sheets do: null succeeds.
  Exception? next;
  String sub = kFakeAppleSub;
  int shown = 0;
  int _codes = 0;

  void cancel() => next = const AppleSignInCancelled();
  void fail() => next = const AppleSignInFailed('failed');

  /// While set, the sheet stays up until it completes.
  Completer<void>? hold;

  @override
  Future<AppleCredential> signIn() async {
    shown++;
    await hold?.future;
    final e = next;
    if (e != null) throw e;
    final raw = newRawNonce();
    return AppleCredential(
        identityToken: fakeAppleIdToken(raw, sub: sub),
        authorizationCode: 'apple-code-${++_codes}',
        rawNonce: raw);
  }
}
