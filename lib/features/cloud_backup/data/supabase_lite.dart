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
/// - Auth (GoTrue): Sign in with Apple (`/auth/v1/token?grant_type=id_token`),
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

  /// Puts [s] back as the session (Delete account: a sign-in that turned
  /// out to be another account).
  Future<void> restoreSession(CloudSession s) => _save(s);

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
      await _dropSession();
      return _session = null;
    }
  }

  /// The session is gone (revoked, unreadable, signed out): the cached
  /// key goes with it, so it can never be used by another sign-in.
  Future<void> _dropSession() async {
    _session = null;
    await _store.delete(CloudSecrets.session);
    await _store.delete(CloudSecrets.masterKey);
  }

  Future<void> _save(CloudSession s) async {
    _session = s;
    await _store.write(CloudSecrets.session, jsonEncode(s.toJson()));
  }

  // ── auth ──────────────────────────────────────────────────────────────

  /// Signs in with an Apple ID token (native Sign in with Apple) and saves
  /// the session. [rawNonce] is the nonce before hashing: Apple embedded
  /// its SHA-256 in [idToken], and GoTrue checks the two match. The first
  /// sign-in creates the account; the same Apple ID (its stable `sub`)
  /// always comes back to the same user.
  Future<CloudSession> signInWithApple(
      {required String idToken, required String rawNonce}) async {
    final r = await _http.post(_u('/auth/v1/token', {'grant_type': 'id_token'}),
        headers: _anon,
        body: jsonEncode(
            {'provider': 'apple', 'id_token': idToken, 'nonce': rawNonce}));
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
            // The refresh token was revoked or used up: signed out, and
            // the cached key goes too.
            await _dropSession();
          }
          _check(r);
          var next = CloudSession.fromGoTrue(_json(r), _now());
          // A refresh answer without identities keeps the known Apple ID.
          if (next.appleSub == null && s.appleSub != null) {
            next = CloudSession(
                accessToken: next.accessToken,
                refreshToken: next.refreshToken,
                expiresAt: next.expiresAt,
                userId: next.userId,
                email: next.email,
                appleSub: s.appleSub);
          }
          await _save(next);
          return next;
        } finally {
          _refreshing = null;
        }
      }();

  /// Revokes the session on the server (best effort) and forgets it here,
  /// with the cached key. An expired access token is refreshed first, so
  /// the logout is not refused and the refresh token really is revoked.
  Future<void> signOut() async {
    final s = _session;
    if (s != null) {
      try {
        final token =
            s.expiresAt.isAfter(_now().add(const Duration(seconds: 60)))
                ? s.accessToken
                : (await _refresh()).accessToken;
        await _http.post(_u('/auth/v1/logout'), headers: {
          ..._anon,
          'Authorization': 'Bearer $token',
        });
      } catch (_) {/* offline: the local sign-out still happens */}
    }
    await _dropSession();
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

  /// Saves the account's key envelope. Insert only, once: the server
  /// refuses a second one, and [EnvelopeExistsException] says another
  /// device set it up first.
  Future<void> saveEnvelope(KeyEnvelope e) async {
    final r = await _authed('POST', '/rest/v1/key_envelopes',
        headers: {'Prefer': 'return=minimal'},
        body: {'user_id': _uid(), ...e.toJson()});
    if (r.statusCode == 409) throw const EnvelopeExistsException();
    _check(r);
  }

  /// The account's backups, newest first, with its space use
  /// (list-backups).
  Future<BackupList> listBackups() async {
    final j = await invoke('list-backups');
    final uid = userId;
    int? n(Object? v) => v is num ? v.toInt() : null;
    return BackupList(
      [
        for (final row in (j['backups'] as List? ?? const []))
          RemoteBackup.fromJson(Map<String, dynamic>.from(row as Map),
              userId: uid),
      ]..sort((a, b) => b.createdAt.compareTo(a.createdAt)),
      usedBytes: n(j['usage_bytes'] ?? j['used_bytes']),
      quotaBytes: n(j['quota_bytes']),
    );
  }

  /// Ends an upload session that will not finish (failed or cancelled),
  /// so it does not hold space or count as in progress. Best effort.
  Future<void> abortUpload(String uploadId) async {
    try {
      await invoke('abort-upload', {'upload_id': uploadId});
    } catch (_) {/* the server expires stale sessions itself */}
  }

  Future<void> deleteBackup(String backupId) =>
      invoke('delete-backup', {'backup_id': backupId});

  /// A 60-second signed download URL for one backup (list-backups with
  /// `download_id`).
  Future<Uri> downloadUrl(String backupId) async {
    final j = await invoke('list-backups', {'download_id': backupId});
    final url = j['url'] as String;
    final u = Uri.parse(url.startsWith('http')
        ? url
        : '${config.supabaseUrl}/storage/v1${url.startsWith('/') ? '' : '/'}$url');
    // Only ever from the project itself.
    final base = Uri.parse(config.supabaseUrl);
    if (u.scheme != base.scheme || u.host != base.host || u.port != base.port) {
      throw const CloudApiException(
          502, 'bad_download_url', 'The download link was not valid.');
    }
    return u;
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
    Map<String, dynamic>? details;
    try {
      final j = jsonDecode(r.body);
      if (j is Map) details = Map<String, dynamic>.from(j);
    } catch (_) {}
    throw CloudApiException(
        r.statusCode,
        _errorCode(r) ?? 'http_${r.statusCode}',
        message ?? 'The cloud service answered ${r.statusCode}.',
        details);
  }
}

/// A refused or failed cloud request. [message] is plain and safe to show.
class CloudApiException implements Exception {
  const CloudApiException(this.status, this.code, this.message, [this.details]);
  final int status;
  final String code;
  final String message;

  /// The whole error body (e.g. over_quota's used_bytes and quota_bytes).
  final Map<String, dynamic>? details;

  @override
  String toString() => message;
}

/// The account already has a key envelope (set up on another device).
class EnvelopeExistsException extends CloudApiException {
  const EnvelopeExistsException()
      : super(409, 'envelope_exists',
            'Cloud backup was already set up on another device.');
}
