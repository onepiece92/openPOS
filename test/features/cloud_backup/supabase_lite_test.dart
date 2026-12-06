import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:pos_app/features/cloud_backup/config.dart';
import 'package:pos_app/features/cloud_backup/data/apple_sign_in.dart';
import 'package:pos_app/features/cloud_backup/data/models.dart';
import 'package:pos_app/features/cloud_backup/data/secure_store.dart';
import 'package:pos_app/features/cloud_backup/data/supabase_lite.dart';
import 'package:pos_app/features/cloud_backup/data/tus.dart';

import 'fake_supabase.dart';

void main() {
  late FakeSupabase server;
  late MemorySecureStore store;
  late DateTime now;
  SupabaseLite client() => SupabaseLite(
      config: kFakeConfig, client: server.client, store: store, now: () => now);
  Future<CloudSession> signIn(SupabaseLite c, {String sub = kFakeAppleSub}) {
    final raw = newRawNonce();
    return c.signInWithApple(
        idToken: fakeAppleIdToken(raw, sub: sub), rawNonce: raw);
  }

  setUp(() {
    server = FakeSupabase();
    store = MemorySecureStore();
    now = DateTime.utc(2026, 11, 27, 9);
  });

  group('auth', () {
    test(
        'Sign in with Apple: one id_token request with the raw nonce; the '
        'session is saved in the store only', () async {
      final c = client();
      final raw = newRawNonce();
      final token = fakeAppleIdToken(raw);
      final s = await c.signInWithApple(idToken: token, rawNonce: raw);
      final r = server.requests.single as http.Request;
      expect(r.method, 'POST');
      expect(r.url.toString(), '$kFakeUrl/auth/v1/token?grant_type=id_token');
      expect(r.headers['apikey'], 'anon-key');
      expect(r.headers['Authorization'], isNull);
      expect(jsonDecode(r.body),
          {'provider': 'apple', 'id_token': token, 'nonce': raw});
      expect(s.userId, kFakeUserId);
      expect(s.email, '$kFakeAppleSub@privaterelay.appleid.com');
      expect(s.expiresAt, now.add(const Duration(hours: 1)));
      final saved = jsonDecode(store.items[CloudSecrets.session]!) as Map;
      expect(saved['refresh_token'], s.refreshToken);
      expect(saved['user_id'], kFakeUserId);
      // Only the Supabase session: no Apple token, code or nonce.
      expect(store.items.keys, [CloudSecrets.session]);
      expect(store.items.values.join(), isNot(contains(token)));
      expect(store.items.values.join(), isNot(contains(raw)));

      final again = SupabaseLite(
          config: kFakeConfig, client: server.client, store: store);
      expect((await again.loadSession())!.accessToken, s.accessToken);
    });

    test(
        'the same Apple ID on a second device is the same account (the key '
        'is bound to it); another Apple ID is another account', () async {
      final first = await signIn(client());
      final secondDevice = SupabaseLite(
          config: kFakeConfig,
          client: server.client,
          store: MemorySecureStore());
      final second = await signIn(secondDevice);
      expect(second.userId, first.userId);
      final other = await signIn(client(), sub: '000999.ffff.0001');
      expect(other.userId, isNot(first.userId));
    });

    test(
        "the Apple ID (sub) is kept with the session from GoTrue's "
        'identities, and survives a refresh', () async {
      final c = client();
      final s = await signIn(c);
      expect(s.appleSub, kFakeAppleSub);
      final saved = jsonDecode(store.items[CloudSecrets.session]!) as Map;
      expect(saved['apple_sub'], kFakeAppleSub);
      now = now.add(const Duration(minutes: 59, seconds: 30));
      await c.myAccess();
      expect(server.refreshes, 1);
      expect(c.session!.appleSub, kFakeAppleSub);
      expect(
          CloudSession.fromGoTrue({
            'access_token': 'a',
            'refresh_token': 'r',
            'user': {
              'id': 'u',
              'identities': [
                {'provider': 'email', 'id': 'x'},
                {'provider': 'apple', 'id': 'from-id'},
              ],
            },
          }, now)
              .appleSub,
          'from-id');
    });

    test('a refused ID token is a plain error and saves nothing', () async {
      final c = client();
      await expectLater(
          c.signInWithApple(
              idToken: fakeAppleIdToken('one nonce'), rawNonce: 'another'),
          throwsA(isA<CloudApiException>()
              .having((e) => e.status, 'status', 400)
              .having((e) => e.message, 'message', 'Bad ID token')));
      expect(store.items, isEmpty);
      expect(c.session, isNull);
    });

    test('nonce: 43 url-safe characters, new each time; SHA-256 in hex',
        () async {
      final a = newRawNonce(), b = newRawNonce();
      expect(a, matches(RegExp(r'^[A-Za-z0-9_-]{43}$')));
      expect(a, isNot(b));
      expect(await sha256Hex('abc'),
          'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
    });

    test('a token about to expire is refreshed before the call', () async {
      final c = client();
      await signIn(c);
      now = now.add(const Duration(minutes: 59, seconds: 30));
      expect(await c.myAccess(), CloudAccess.upload);
      expect(server.refreshes, 1);
      expect(server.paths, [
        'POST /auth/v1/token',
        'POST /auth/v1/token',
        'POST /rest/v1/rpc/my_access',
      ]);
      expect(server.requests[1].url.queryParameters['grant_type'],
          'refresh_token');
    });

    test('a 401 refreshes once and retries', () async {
      final c = client();
      await signIn(c);
      server.expireNextToken = true;
      expect(await c.myAccess(), CloudAccess.upload);
      expect(server.refreshes, 1);
      expect(server.paths.where((p) => p.endsWith('my_access')).length, 2);
    });

    test('a revoked refresh token signs out', () async {
      final c = client();
      await signIn(c);
      server.serverSession(); // signed in elsewhere: this refresh token is dead
      now = now.add(const Duration(hours: 2));
      await expectLater(c.myAccess(), throwsA(isA<CloudApiException>()));
      expect(store.items.containsKey(CloudSecrets.session), isFalse);
      expect(c.session, isNull);
    });

    test('sign out revokes on the server and forgets locally', () async {
      final c = client();
      await signIn(c);
      await c.signOut();
      expect(server.paths.last, 'POST /auth/v1/logout');
      expect(store.items, isEmpty);
      expect(c.session, isNull);
    });

    test('nothing signed in: no request at all', () async {
      final c = client();
      expect(await c.loadSession(), isNull);
      await expectLater(c.myAccess(), throwsA(isA<CloudApiException>()));
      expect(server.count, 0);
    });
  });

  group('data', () {
    late SupabaseLite c;
    setUp(() async {
      c = client();
      await signIn(c);
    });

    test('Edge Functions carry the JWT and the anon key', () async {
      final t = await c.invoke('begin-upload', {
        'size_bytes': 10,
        'kind': 'manual',
        'backup_id': '6f1c2a9e-1111-4c2d-9b7a-0123456789ab',
        'sha256': 'ab' * 32,
        'device_id': '0b6c2f4e-1d2a-4c3b-9e8f-7a6b5c4d3e2f',
        'device_name': 'x',
      });
      expect(t['object_path'], startsWith('$kFakeUserId/'));
      final r = server.requests.last;
      expect(r.url.toString(), '$kFakeUrl/functions/v1/begin-upload');
      expect(r.headers['Authorization'], 'Bearer ${c.session!.accessToken}');
      expect(r.headers['apikey'], 'anon-key');
    });

    test('a function error becomes its code and plain message', () async {
      server.access = 'none';
      await expectLater(
          c.invoke('begin-upload', {
            'size_bytes': 1,
            'kind': 'manual',
            'backup_id': '6f1c2a9e-1111-4c2d-9b7a-0123456789ab',
            'sha256': 'ab' * 32,
            'device_id': '0b6c2f4e-1d2a-4c3b-9e8f-7a6b5c4d3e2f',
          }),
          throwsA(isA<CloudApiException>()
              .having((e) => e.code, 'code', 'not_entitled')
              .having((e) => e.status, 'status', 402)));
    });

    test('reauth_required is not retried with a refresh', () async {
      server.staleSignIn(); // the sign-in is no longer fresh
      await expectLater(
          c.invoke('delete-account'),
          throwsA(isA<CloudApiException>()
              .having((e) => e.code, 'code', 'reauth_required')));
      expect(server.refreshes, 0);
      expect(server.deleted, isFalse);
    });

    test('my_access maps upload / read / none', () async {
      for (final (v, want) in [
        ('upload', CloudAccess.upload),
        ('read', CloudAccess.read),
        ('none', CloudAccess.none),
        ('weird', CloudAccess.none),
      ]) {
        server.access = v;
        expect(await c.myAccess(), want);
      }
    });

    test('signed URL download streams the object to a file', () async {
      final dir = Directory.systemTemp.createTempSync('cloud_dl');
      addTearDown(() => dir.deleteSync(recursive: true));
      server.objects['$kFakeUserId/b.opcb'] = Uint8List.fromList([1, 2, 3]);
      server.backups.add({
        'id': 'b',
        'object_path': '$kFakeUserId/b.opcb',
        'size_bytes': 3,
        'kind': 'manual',
        'created_at': '2026-11-27T10:00:00Z',
      });
      final url = await c.downloadUrl('b');
      expect(url.toString(),
          '$kFakeUrl/storage/v1/object/download/backups/$kFakeUserId/b.opcb?token=signed');
      final f = File('${dir.path}/b.opcb');
      await c.download(url, f, expectedBytes: 3);
      expect(f.readAsBytesSync(), [1, 2, 3]);

      // Not the listed size: refused, nothing left on disk.
      for (final listed in [2, 4]) {
        final wrong = File('${dir.path}/wrong$listed.opcb');
        await expectLater(
            c.download(url, wrong, expectedBytes: listed),
            throwsA(isA<CloudApiException>()
                .having((e) => e.code, 'code', kDownloadSizeMismatch)));
        expect(wrong.existsSync(), isFalse);
      }

      final missing = File('${dir.path}/m.opcb');
      await expectLater(
          c.download(
              Uri.parse(
                  '$kFakeUrl/storage/v1/object/download/backups/nope?token=signed'),
              missing,
              expectedBytes: 3),
          throwsA(isA<CloudApiException>()));
      expect(missing.existsSync(), isFalse);
    });
  });

  group('a download is bounded by the listed size', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('cloud_bound'));
    tearDown(() => dir.deleteSync(recursive: true));

    /// A server that sends [chunks] chunks of 1000 bytes, and counts how
    /// many the client took. [announce]: the Content-Length it claims.
    (SupabaseLite, List<int>) endless(int chunks, {int? announce}) {
      final pulled = <int>[];
      Stream<List<int>> body() async* {
        for (var i = 0; i < chunks; i++) {
          pulled.add(i);
          yield List.filled(1000, 7);
        }
      }

      final api = SupabaseLite(
          config: kFakeConfig,
          client: MockClient.streaming((_, __) async =>
              http.StreamedResponse(body(), 200, contentLength: announce)),
          store: store,
          now: () => now);
      return (api, pulled);
    }

    final url =
        Uri.parse('$kFakeUrl/storage/v1/object/download/backups/x?token=t');

    test(
        'no length announced: it stops at the first chunk past the listed '
        'size, and the partial file is deleted', () async {
      final (api, pulled) = endless(100000);
      final f = File('${dir.path}/a.zip');
      await expectLater(
          api.download(url, f, expectedBytes: 2500),
          throwsA(isA<CloudApiException>()
              .having((e) => e.code, 'code', kDownloadSizeMismatch)));
      expect(pulled.length, lessThanOrEqualTo(4),
          reason: '2 chunks fit, the 3rd is over: nothing more is read');
      expect(f.existsSync(), isFalse);
    });

    test('a longer length announced: refused before a byte is read', () async {
      final (api, pulled) = endless(100000, announce: 100000000);
      final f = File('${dir.path}/b.zip');
      await expectLater(
          api.download(url, f, expectedBytes: 2500),
          throwsA(isA<CloudApiException>()
              .having((e) => e.code, 'code', kDownloadSizeMismatch)));
      expect(pulled.length, lessThanOrEqualTo(1));
      expect(f.existsSync(), isFalse);
    });

    test('shorter than listed: refused at the end, file deleted', () async {
      final (api, _) = endless(2);
      final f = File('${dir.path}/c.zip');
      await expectLater(
          api.download(url, f, expectedBytes: 2500),
          throwsA(isA<CloudApiException>()
              .having((e) => e.code, 'code', kDownloadSizeMismatch)));
      expect(f.existsSync(), isFalse);
    });

    test('exactly the listed size: written whole', () async {
      final (api, _) = endless(3);
      final f = File('${dir.path}/d.zip');
      final seen = <(int, int?)>[];
      await api.download(url, f,
          expectedBytes: 3000, onProgress: (r, t) => seen.add((r, t)));
      expect(f.lengthSync(), 3000);
      expect(seen.last, (3000, 3000));
    });
  });

  // Ported from the companion's test/tus_test.dart.
  group('TUS', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('tus'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('chunk size is 6 MB and ranges cover the file', () {
      expect(CloudConfig.uploadChunkBytes, 6 * 1024 * 1024);
      expect(chunkRanges(10, 4), [(0, 4), (4, 8), (8, 10)]);
      expect(chunkRanges(0, 4), isEmpty);
      expect(kFakeConfig.tusEndpoint,
          'https://ref.storage.supabase.co/storage/v1/upload/resumable');
    });

    test('uploads in fixed chunks with offsets and metadata', () async {
      final f = File('${dir.path}/x.opcb')
        ..writeAsBytesSync(
            Uint8List.fromList(List.generate(2500, (i) => i % 251)));
      final offsets = <String>[];
      final sizes = <int>[];
      final client = MockClient((req) async {
        if (req.method == 'POST') {
          expect(req.headers['Upload-Length'], '2500');
          expect(req.headers['Authorization'], 'Bearer tok');
          expect(req.headers['x-upsert'], 'false');
          final meta = req.headers['Upload-Metadata']!;
          expect(meta,
              contains('bucketName ${base64.encode(utf8.encode('backups'))}'));
          expect(meta,
              contains('objectName ${base64.encode(utf8.encode('u/1.opcb'))}'));
          return http.Response('', 201,
              headers: {'location': 'https://x.storage.supabase.co/up/1'});
        }
        expect(req.method, 'PATCH');
        expect(req.url.toString(), 'https://x.storage.supabase.co/up/1');
        offsets.add(req.headers['Upload-Offset']!);
        sizes.add(req.bodyBytes.length);
        final next =
            int.parse(req.headers['Upload-Offset']!) + req.bodyBytes.length;
        return http.Response('', 204, headers: {'upload-offset': '$next'});
      });
      final up = TusUploader(
          client: client,
          accessToken: () async => 'tok',
          anonKey: 'anon',
          endpoint: 'https://x.storage.supabase.co/r',
          chunkBytes: 1000);
      final progress = <int>[];
      await up.upload(f, 'u/1.opcb', onProgress: (s, t) => progress.add(s));
      expect(offsets, ['0', '1000', '2000']);
      expect(sizes, [1000, 1000, 500]);
      expect(progress.last, 2500);
    });

    test('resumes from the server offset after a failed chunk', () async {
      final f = File('${dir.path}/y.opcb')..writeAsBytesSync(Uint8List(2000));
      var patchCount = 0;
      final offsets = <String>[];
      final client = MockClient((req) async {
        if (req.method == 'POST') {
          return http.Response('', 201, headers: {'location': 'https://h/u'});
        }
        if (req.method == 'HEAD') {
          return http.Response('', 200, headers: {'upload-offset': '1000'});
        }
        patchCount++;
        offsets.add(req.headers['Upload-Offset']!);
        if (patchCount == 2) return http.Response('', 500);
        final next =
            int.parse(req.headers['Upload-Offset']!) + req.bodyBytes.length;
        return http.Response('', 204, headers: {'upload-offset': '$next'});
      });
      final up = TusUploader(
          client: client,
          accessToken: () async => 't',
          anonKey: 'a',
          endpoint: 'https://h/r',
          chunkBytes: 1000);
      await up.upload(f, 'p');
      expect(offsets, ['0', '1000', '1000']);
    });

    test('gives up after repeated failures', () async {
      final f = File('${dir.path}/z.opcb')..writeAsBytesSync(Uint8List(10));
      final client = MockClient((req) async => req.method == 'POST'
          ? http.Response('', 201, headers: {'location': 'https://h/u'})
          : http.Response('', 500));
      final up = TusUploader(
          client: client,
          accessToken: () async => 't',
          anonKey: 'a',
          endpoint: 'https://h/r',
          maxRetries: 1);
      expect(() => up.upload(f, 'p'), throwsA(isA<UploadException>()));
    });

    test('against the fake project: the object lands at its path', () async {
      final c = client();
      await signIn(c);
      final bytes = Uint8List.fromList(List.generate(2500, (i) => i % 7));
      final f = File('${dir.path}/w.opcb')..writeAsBytesSync(bytes);
      await TusUploader(
        client: server.client,
        accessToken: c.accessToken,
        anonKey: kFakeConfig.anonKey,
        endpoint: kFakeConfig.tusEndpoint,
        chunkBytes: 1000,
      ).upload(f, '$kFakeUserId/w.opcb');
      expect(server.objects['$kFakeUserId/w.opcb'], bytes);
    });
  });
}
