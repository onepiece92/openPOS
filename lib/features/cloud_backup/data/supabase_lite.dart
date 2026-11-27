import 'dart:async';
import 'dart:convert';
import 'dart:io' show File;

import 'package:http/http.dart' as http;

import 'package:pos_app/features/cloud_backup/config.dart';
import 'package:pos_app/features/cloud_backup/crypto/envelope.dart';
import 'package:pos_app/features/cloud_backup/data/models.dart';
import 'package:pos_app/features/cloud_backup/data/secure_store.dart';

/// A thin Supabase client over `http`: exactly the calls Cloud backup
/// needs, and nothing that runs by itself (no realtime socket, no
/// background refresh timer, no deep-link listener). It makes a request
/// only when a method is called, and the cloud UI calls them only after
/// the user switched Cloud backup on and asked for something.
///
/// - Auth (GoTrue): email one-time code (`/auth/v1/otp`, `/auth/v1/verify`),
///   token refresh, sign-out.
/// - Edge Functions: `/functions/v1/<name>` with the user's JWT.
/// - PostgREST: the user's own rows (RLS) and `rpc/my_access`.
/// - Storage: a signed download URL. Uploads go through TUS (tus.dart).
///
/// The session is kept in [CloudSecureStore] (the Keychain), never in Hive.
class SupabaseLite {
  SupabaseLite({
    required this.config,
    required http.Client client,
    required CloudSecureStore store,
    DateTime Function()? now,
    this.storeOwned,
  })  : _http = client,
        _store = store,
        _now = now ?? DateTime.now;

  final CloudConfig config;
  final http.Client _http;
  final CloudSecureStore _store;
  final DateTime Function() _now;

  /// False on a fresh install: whatever the Keychain still holds was left
  /// by an earlier install (iOS keeps Keychain items over an uninstall)
  /// and is erased instead of used.
  final bool Function()? storeOwned;

  CloudSession? _session;
  Future<CloudSession>? _refreshing;

  CloudSession? get session => _session;
  String? get userId => _session?.userId;
  String? get email => _session?.email;

  http.Client get httpClient => _http;

  Uri _u(String path, [Map<String, String>? query]) =>
      Uri.parse('${config.supabaseUrl}$path').replace(queryParameters: query);

  Map<String, String> get _anon => {
        'apikey': config.anonKey,
        'Content-Type': 'application/json',
      };

  // ── session ───────────────────────────────────────────────────────────

  /// Reads the saved session, if any (no network).
  Future<CloudSession?> loadSession() async {
    if (storeOwned != null && !storeOwned!()) {
      await _store.deleteAll();
      return _session = null;
    }
    final raw = await _store.read(CloudSecrets.session);
    if (raw == null) return _session = null;
    try {
      return _session =
          CloudSession.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      await _store.delete(CloudSecrets.session);
      return _session = null;
    }
  }

  Future<void> _save(CloudSession s) async {
    _session = s;
    await _store.write(CloudSecrets.session, jsonEncode(s.toJson()));
  }

  // ── auth ──────────────────────────────────────────────────────────────

  /// Emails a 6-digit sign-in code. Creates the account on first use.
  Future<void> sendCode(String email) async {
    final r = await _http.post(_u('/auth/v1/otp'),
        headers: _anon,
        body: jsonEncode({'email': email, 'create_user': true}));
    _check(r);
  }

  /// Signs in with the emailed code and saves the session.
  Future<CloudSession> verifyCode(String email, String code) async {
    final r = await _http.post(_u('/auth/v1/verify'),
        headers: _anon,
        body: jsonEncode({'type': 'email', 'email': email, 'token': code}));
    _check(r);
    final s = CloudSession.fromGoTrue(_json(r), _now());
    await _save(s);
    return s;
  }

  /// A fresh access token, refreshing it first when it is about to expire.
  Future<String> accessToken() async {
    final s = _session ?? await loadSession();
    if (s == null) {
      throw const CloudApiException(401, 'signed_out', 'Sign in first.');
    }
    if (s.expiresAt.isAfter(_now().add(const Duration(seconds: 60)))) {
      return s.accessToken;
    }
    return (await _refresh()).accessToken;
  }

  Future<CloudSession> _refresh() => _refreshing ??= () async {
        try {
          final s = _session;
          if (s == null) {
            throw const CloudApiException(401, 'signed_out', 'Sign in first.');
          }
          final r = await _http.post(
              _u('/auth/v1/token', {'grant_type': 'refresh_token'}),
              headers: _anon,
              body: jsonEncode({'refresh_token': s.refreshToken}));
          if (r.statusCode == 400 || r.statusCode == 401) {
            // The refresh token was revoked or used up: signed out.
            _session = null;
            await _store.delete(CloudSecrets.session);
          }
          _check(r);
          final next = CloudSession.fromGoTrue(_json(r), _now());
          await _save(next);
          return next;
        } finally {
          _refreshing = null;
        }
      }();

  /// Revokes the session on the server (best effort) and forgets it here.
  Future<void> signOut() async {
    final s = _session;
    if (s != null) {
      try {
        await _http.post(_u('/auth/v1/logout'), headers: {
          ..._anon,
          'Authorization': 'Bearer ${s.accessToken}',
        });
      } catch (_) {/* offline: the local sign-out still happens */}
    }
    _session = null;
    await _store.delete(CloudSecrets.session);
  }

  /// Forgets the session without any request (factory reset).
  void forget() => _session = null;

  // ── authenticated requests ────────────────────────────────────────────

  Future<http.Response> _authed(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
    Map<String, String> headers = const {},
  }) async {
    Future<http.Response> send(String token) {
      final req = http.Request(method, _u(path, query))
        ..headers.addAll({
          ..._anon,
          'Authorization': 'Bearer $token',
          ...headers,
        });
      if (body != null) req.body = jsonEncode(body);
      return _http.send(req).then(http.Response.fromStream);
    }

    var r = await send(await accessToken());
    if (r.statusCode == 401 && _errorCode(r) != 'reauth_required') {
      r = await send((await _refresh()).accessToken);
    }
    return r;
  }

  /// Calls an Edge Function; returns its JSON body.
  Future<Map<String, dynamic>> invoke(String name,
      [Map<String, dynamic> body = const {}]) async {
    final r = await _authed('POST', '/functions/v1/$name', body: body);
    _check(r);
    return r.body.isEmpty ? const {} : _json(r);
  }

  /// `rpc/my_access()`: "upload", "read" or "none".
  Future<CloudAccess> myAccess() async {
    final r = await _authed('POST', '/rest/v1/rpc/my_access', body: const {});
    _check(r);
    return CloudAccess.parse(jsonDecode(r.body));
  }

  Future<KeyEnvelope?> fetchEnvelope() async {
    final r = await _authed('GET', '/rest/v1/key_envelopes',
        query: {'select': '*', 'user_id': 'eq.${_uid()}'});
    _check(r);
    final rows = jsonDecode(r.body) as List;
    return rows.isEmpty
        ? null
        : KeyEnvelope.fromJson(Map<String, dynamic>.from(rows.first as Map));
  }

  Future<void> saveEnvelope(KeyEnvelope e) async {
    final r = await _authed('POST', '/rest/v1/key_envelopes',
        query: {'on_conflict': 'user_id'},
        headers: {'Prefer': 'resolution=merge-duplicates,return=minimal'},
        body: {'user_id': _uid(), ...e.toJson()});
    _check(r);
  }

  Future<List<RemoteBackup>> listBackups() async {
    final r = await _authed('GET', '/rest/v1/backups', query: {
      'select': 'id,object_path,size_bytes,kind,device_label,created_at',
      'order': 'created_at.desc',
    });
    _check(r);
    return [
      for (final row in jsonDecode(r.body) as List)
        RemoteBackup.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
  }

  /// A short-lived signed URL for one backup object.
  Future<Uri> signedDownloadUrl(String objectPath) async {
    final r = await _authed(
        'POST', '/storage/v1/object/sign/${CloudConfig.bucket}/$objectPath',
        body: {'expiresIn': CloudConfig.downloadUrlSeconds});
    _check(r);
    final signed = (_json(r)['signedURL'] ?? _json(r)['signedUrl']) as String;
    return Uri.parse(signed.startsWith('http')
        ? signed
        : '${config.supabaseUrl}/storage/v1$signed');
  }

  /// Streams a signed-URL download to [dest]; deletes the partial file on
  /// any error.
  Future<void> download(Uri url, File dest,
      {void Function(int received, int? total)? onProgress}) async {
    final res = await _http.send(http.Request('GET', url));
    if (res.statusCode != 200) {
      await res.stream.drain<void>();
      throw CloudApiException(res.statusCode, 'download_failed',
          'Download failed (${res.statusCode}).');
    }
    final sink = dest.openWrite();
    var got = 0;
    try {
      await for (final c in res.stream) {
        sink.add(c);
        got += c.length;
        onProgress?.call(got, res.contentLength);
      }
      await sink.close();
    } catch (_) {
      try {
        await sink.close();
      } catch (_) {}
      if (await dest.exists()) await dest.delete();
      rethrow;
    }
  }

  String _uid() {
    final id = _session?.userId;
    if (id == null) {
      throw const CloudApiException(401, 'signed_out', 'Sign in first.');
    }
    return id;
  }

  // ── responses ─────────────────────────────────────────────────────────

  static Map<String, dynamic> _json(http.Response r) =>
      Map<String, dynamic>.from(jsonDecode(r.body) as Map);

  static String? _errorCode(http.Response r) {
    try {
      final j = jsonDecode(r.body);
      if (j is Map) {
        return (j['error'] ?? j['error_code'] ?? j['code'])?.toString();
      }
    } catch (_) {}
    return null;
  }

  static void _check(http.Response r) {
    if (r.statusCode >= 200 && r.statusCode < 300) return;
    String? message;
    try {
      final j = jsonDecode(r.body);
      if (j is Map) {
        message =
            (j['message'] ?? j['msg'] ?? j['error_description'])?.toString();
      }
    } catch (_) {}
    throw CloudApiException(
        r.statusCode,
        _errorCode(r) ?? 'http_${r.statusCode}',
        message ?? 'The cloud service answered ${r.statusCode}.');
  }
}

/// A refused or failed cloud request. [message] is plain and safe to show.
class CloudApiException implements Exception {
  const CloudApiException(this.status, this.code, this.message);
  final int status;
  final String code;
  final String message;

  @override
  String toString() => message;
}
