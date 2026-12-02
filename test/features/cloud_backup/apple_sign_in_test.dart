import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/features/cloud_backup/data/apple_sign_in.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_controller.dart'
    show kCloudAppleFailed;

import 'fake_supabase.dart' show fakeAppleIdToken, fakeSha256Hex;

/// The real [PluginAppleSignIn] against the plugin's method channel, with
/// the native side faked: what each answer of the Apple sheet becomes.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel =
      MethodChannel('com.aboutyou.dart_packages.sign_in_with_apple');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];

  void answer(Future<Object?> Function(MethodCall c)? h) =>
      messenger.setMockMethodCallHandler(
          channel,
          h == null
              ? null
              : (c) {
                  calls.add(c);
                  return h(c);
                });

  setUp(calls.clear);
  tearDown(() => answer(null));

  Matcher failed(String code) =>
      isA<AppleSignInFailed>().having((e) => e.code, 'code', code);

  test('success: email scope only, the hashed nonce to Apple, raw nonce kept',
      () async {
    answer((c) async {
      final req = (c.arguments as List).single as Map;
      return {
        'type': 'appleid',
        'authorizationCode': 'code-1',
        'identityToken': 'id-token-for-${req['nonce']}',
      };
    });
    final cred = await const PluginAppleSignIn().signIn();
    final req = (calls.single.arguments as List).single as Map;
    expect(calls.single.method, 'performAuthorizationRequest');
    expect(req['scopes'], ['email'], reason: 'never the name');
    expect(req['nonce'], fakeSha256Hex(cred.rawNonce));
    expect(cred.identityToken, 'id-token-for-${req['nonce']}');
    expect(cred.authorizationCode, 'code-1');
  });

  test('only "canceled" is a silent cancel; "unknown" is a failure', () async {
    answer((_) async =>
        throw PlatformException(code: 'authorization-error/canceled'));
    await expectLater(const PluginAppleSignIn().signIn(),
        throwsA(isA<AppleSignInCancelled>()));
    // Also what a device with no Apple ID or no entitlement reports.
    answer((_) async =>
        throw PlatformException(code: 'authorization-error/unknown'));
    await expectLater(
        const PluginAppleSignIn().signIn(), throwsA(failed('unknown')));
  });

  test(
      'a failed sheet, an unmapped platform error (e.g. no entitlement) or '
      'no plugin: failed, which shows "Couldn\'t sign in with Apple"',
      () async {
    answer((_) async =>
        throw PlatformException(code: 'authorization-error/failed'));
    await expectLater(
        const PluginAppleSignIn().signIn(), throwsA(failed('failed')));

    answer((_) async => throw PlatformException(
        code: 'com.apple.AuthenticationServices.AuthorizationError'));
    await expectLater(
        const PluginAppleSignIn().signIn(),
        throwsA(failed('platform_com.apple.AuthenticationServices.'
            'AuthorizationError')));

    answer(null); // MissingPluginException
    await expectLater(
        const PluginAppleSignIn().signIn(), throwsA(isA<AppleSignInFailed>()));

    answer((_) async =>
        {'type': 'appleid', 'authorizationCode': 'c', 'identityToken': null});
    await expectLater(const PluginAppleSignIn().signIn(),
        throwsA(failed('no_identity_token')));
    expect(kCloudAppleFailed, "Couldn't sign in with Apple. Try again.");
  });

  test('the Apple ID is read from the identity token on the device', () {
    expect(appleSubOfIdToken(fakeAppleIdToken('n', sub: '001.abc.002')),
        '001.abc.002');
    expect(appleSubOfIdToken('not-a-jwt'), isNull);
    expect(appleSubOfIdToken('a.!!!.c'), isNull);
  });
}
