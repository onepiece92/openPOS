import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:pos_app/features/cloud_backup/config.dart';
import 'package:pos_app/features/cloud_backup/data/billing.dart';
import 'package:pos_app/features/cloud_backup/data/models.dart';

const kFakeUrl = 'https://ref.supabase.co';
const kFakeConfig = CloudConfig(supabaseUrl: kFakeUrl, anonKey: 'anon-key');
const kFakeUserId = '11111111-2222-3333-4444-555555555555';

/// An in-memory stand-in for the Supabase project, speaking the same HTTP
/// as the real one for every call Cloud backup makes. No socket is opened:
/// it is an `http` [MockClient].
class FakeSupabase {
  FakeSupabase({this.access = 'upload'});

  /// What `my_access()` answers.
  String access;
  Map<String, dynamic>? envelope;
  final backups = <Map<String, dynamic>>[];
  final objects = <String, Uint8List>{};
  final requests = <http.BaseRequest>[];
  final sentCodes = <String>[];
  String code = '123456';
  int tokenSerial = 0;
  int refreshes = 0;
  int verifyPurchases = 0;
  final verifyBodies = <Map<String, dynamic>>[];
  bool deleted = false;

  /// No connection: every request fails as a socket error would.
  bool offline = false;

  /// The `kind` of every begin-upload, in order.
  final uploadKinds = <String>[];

  /// When set, the next authed request answers 401 (an expired token the
  /// client must refresh).
  bool expireNextToken = false;

  /// delete-account needs a sign-in after the last code was sent for it.
  bool _freshSignIn = false;
  String? _validToken;
  String? _refreshToken;
  final _tus = <String, BytesBuilder>{};
  final _tusTarget = <String, String>{};
  final _pending = <String, String>{}; // backup id -> object path

  int get count => requests.length;
  List<String> get paths =>
      [for (final r in requests) '${r.method} ${r.url.path}'];

  late final MockClient client = MockClient(_handle);

  http.Response _json(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status,
          headers: {'content-type': 'application/json'});

  http.Response _err(int status, String code, String message) =>
      _json({'error': code, 'message': message}, status);

  Map<String, dynamic> _session() {
    tokenSerial++;
    _validToken = 'access-$tokenSerial';
    _refreshToken = 'refresh-$tokenSerial';
    return {
      'access_token': _validToken,
      'refresh_token': _refreshToken,
      'token_type': 'bearer',
      'expires_in': 3600,
      'user': {'id': kFakeUserId, 'email': 'shop@example.com'},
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
    if (path == '/auth/v1/otp') {
      sentCodes.add(body()['email'] as String);
      _freshSignIn = false;
      return _json({});
    }
    if (path == '/auth/v1/verify') {
      if (body()['token'] != code) {
        return _json({
          'error_code': 'otp_expired',
          'msg': 'Token has expired or is invalid'
        }, 403);
      }
      _freshSignIn = true;
      return _json(_session());
    }
    if (path == '/auth/v1/token') {
      if (body()['refresh_token'] != _refreshToken) {
        return _json({
          'error_code': 'refresh_token_not_found',
          'msg': 'Invalid Refresh Token'
        }, 400);
      }
      refreshes++;
      return _json(_session());
    }

    // ── TUS (storage host) ──
    if (r.url.host == 'ref.storage.supabase.co') {
      if (!_authOk(r)) return _err(401, 'unauthorized', 'Bad token.');
      if (r.method == 'POST') {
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
    if (path == '/rest/v1/key_envelopes') {
      if (r.method == 'GET') return _json([if (envelope != null) envelope]);
      final b = body();
      if (b['user_id'] != kFakeUserId) return _err(403, '42501', 'RLS');
      envelope = b;
      return http.Response('', 201);
    }
    if (path == '/rest/v1/backups') {
      final rows = [...backups]..sort((a, b) =>
          (b['created_at'] as String).compareTo(a['created_at'] as String));
      return _json(rows);
    }
    if (path.startsWith('/storage/v1/object/sign/backups/')) {
      final obj = path.substring('/storage/v1/object/sign/backups/'.length);
      if (access == 'none') return _err(400, 'not_found', 'Object not found');
      return _json({'signedURL': '/object/download/backups/$obj?token=signed'});
    }
    if (path.startsWith('/functions/v1/')) {
      final fn = path.substring('/functions/v1/'.length);
      switch (fn) {
        case 'begin-upload':
          if (access != 'upload') {
            return _err(402, 'not_entitled',
                'A Cloud Backup subscription is needed to upload.');
          }
          uploadKinds.add(body()['kind'] as String);
          final id =
              'b${backups.length + _pending.length + 1}0000000-0000-0000-0000-000000000000'
                  .substring(0, 36);
          final objectPath = '$kFakeUserId/$id.opcb';
          _pending[id] = objectPath;
          return _json({
            'backup_id': id,
            'object_path': objectPath,
            'bucket': 'backups'
          });
        case 'finish-upload':
          final id = body()['backup_id'] as String;
          final objectPath = _pending.remove(id);
          if (objectPath == null || !objects.containsKey(objectPath)) {
            return _err(
                409, 'object_missing', 'The file has not finished uploading.');
          }
          final row = {
            'id': id,
            'object_path': objectPath,
            'size_bytes': objects[objectPath]!.length,
            'kind': 'manual',
            'device_label': 'iPhone or iPad',
            'created_at': DateTime.utc(2026, 11, 27, 10, backups.length)
                .toIso8601String(),
          };
          backups.add(row);
          return _json({'backup': row, 'pruned': []});
        case 'verify-purchase':
          verifyPurchases++;
          final b = body();
          verifyBodies.add(b);
          if (b['platform'] != 'apple' ||
              (b['receipt'] as String).split('.').length != 3) {
            return _err(400, 'unsupported_receipt',
                'Send the StoreKit 2 signed transaction (JWS).');
          }
          access = 'upload';
          return _json({'state': 'active', 'access': 'upload'});
        case 'delete-account':
          if (!_freshSignIn) {
            return _err(401, 'reauth_required',
                'For safety, sign in again with a new code, then delete.');
          }
          deleted = true;
          envelope = null;
          backups.clear();
          objects.clear();
          return _json({'deleted': true, 'objects_removed': 1});
      }
    }
    return _err(404, 'not_found', 'No route $path');
  }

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
    final s = _session();
    return {
      'access_token': s['access_token'],
      'refresh_token': s['refresh_token'],
      'expires_at': DateTime.now()
          .toUtc()
          .add(const Duration(hours: 1))
          .toIso8601String(),
      'user_id': kFakeUserId,
      'email': 'shop@example.com',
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

  @override
  Future<PurchaseEvent?> latestEntitlement() async {
    entitlementReads++;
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

  @override
  Future<void> buy(Plan p, {required String userId}) async {
    bought.add((p.productId, userId));
    _out.add(PurchaseEvent(p.productId, 'header.payload.signature'));
  }

  @override
  Future<void> restorePurchases() async {
    restores++;
    _out.add(PurchaseEvent(
        CloudConfig.monthlyProductId, 'header.payload.signature'));
  }

  @override
  void dispose() => _out.close();
}
