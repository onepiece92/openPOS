import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:sign_in_with_apple/sign_in_with_apple.dart';

/// What one Sign in with Apple returns that Cloud backup uses. Nothing in
/// it is stored on the device: the identity token and the raw nonce go to
/// Supabase once, the authorization code (delete account only) to the
/// server once.
class AppleCredential {
  const AppleCredential({
    required this.identityToken,
    required this.authorizationCode,
    required this.rawNonce,
  });

  /// Apple's signed ID token (JWT) with the SHA-256 of [rawNonce] in it.
  final String identityToken;

  /// A one-time code, valid for 5 minutes; the server swaps it for Apple
  /// tokens only to revoke them (account deletion).
  final String authorizationCode;

  /// The nonce before hashing: Supabase hashes it and compares.
  final String rawNonce;
}

/// The user closed the Apple sheet. Not an error: nothing is shown.
class AppleSignInCancelled implements Exception {
  const AppleSignInCancelled();
}

/// Sign in with Apple did not finish (Apple's own failure, not a cancel).
class AppleSignInFailed implements Exception {
  const AppleSignInFailed(this.code);

  /// Apple's error code name only (never a token or an email).
  final String code;

  @override
  String toString() => 'AppleSignInFailed($code)';
}

/// Shows the system Sign in with Apple sheet. Injected so tests can fake
/// it; the app uses [PluginAppleSignIn].
abstract class AppleSignIn {
  const AppleSignIn();

  /// Throws [AppleSignInCancelled] or [AppleSignInFailed].
  Future<AppleCredential> signIn();
}

/// The real sheet, through the `sign_in_with_apple` plugin (iOS's own
/// AuthenticationServices; the plugin itself makes no network request).
///
/// Scopes: `email` only, never the name. Supabase needs an email to
/// create the account from an Apple ID token unless the project allows
/// users without one; with "Hide My Email" it is Apple's private relay
/// address.
class PluginAppleSignIn extends AppleSignIn {
  const PluginAppleSignIn();

  @override
  Future<AppleCredential> signIn() async {
    final raw = newRawNonce();
    try {
      final c = await SignInWithApple.getAppleIDCredential(
        scopes: const [AppleIDAuthorizationScopes.email],
        nonce: await sha256Hex(raw),
      );
      final token = c.identityToken;
      if (token == null) throw const AppleSignInFailed('no_identity_token');
      return AppleCredential(
          identityToken: token,
          authorizationCode: c.authorizationCode,
          rawNonce: raw);
    } on AppleSignInFailed {
      rethrow;
    } on SignInWithAppleAuthorizationException catch (e) {
      // Only `canceled` is the user closing the sheet. `unknown` is also
      // what a device with no Apple ID or a missing entitlement reports, so
      // it is a failure here (Delete account treats it as not deleted).
      if (e.code == AuthorizationErrorCode.canceled) {
        throw const AppleSignInCancelled();
      }
      throw AppleSignInFailed(e.code.name);
    } on PlatformException catch (e) {
      // Unmapped plugin errors (UnknownSignInWithAppleException is one), a
      // missing entitlement: Apple's sheet could not run, not "offline".
      throw AppleSignInFailed('platform_${e.code}');
    } on SignInWithAppleException catch (e) {
      throw AppleSignInFailed(e.runtimeType.toString());
    } catch (e) {
      // MissingPluginException, a malformed answer: the sheet failed.
      throw AppleSignInFailed(e.runtimeType.toString());
    }
  }
}

/// The payload of a JWT, decoded but NOT verified; null if it is not one.
/// Used only to compare ids on the device before anything is sent.
Map<String, dynamic>? jwtPayload(String jwt) {
  final parts = jwt.split('.');
  if (parts.length != 3) return null;
  try {
    final p = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))));
    return p is Map<String, dynamic> ? p : null;
  } catch (_) {
    return null;
  }
}

/// The Apple user id (`sub`) in an Apple identity token, or null.
String? appleSubOfIdToken(String identityToken) {
  final sub = jwtPayload(identityToken)?['sub'];
  return sub is String && sub.isNotEmpty ? sub : null;
}

/// 32 random bytes, base64url without padding (43 characters).
String newRawNonce([Random? random]) {
  final r = random ?? Random.secure();
  final bytes = List<int>.generate(32, (_) => r.nextInt(256));
  return base64Url.encode(bytes).replaceAll('=', '');
}

/// Lower-case hex SHA-256 of [s]: what Apple embeds in the ID token and
/// what Supabase (GoTrue) compares with the hash of the raw nonce.
Future<String> sha256Hex(String s) async {
  final h = await Sha256().hash(utf8.encode(s));
  return h.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}
