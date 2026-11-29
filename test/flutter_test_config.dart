import 'dart:async';

import 'package:pos_app/features/cloud_backup/crypto/kdf.dart';

/// Suite-wide test setup: Cloud backup tests make keys with the cheap
/// [KdfParams.testing]; the app itself refuses them (see [KdfParams.check]).
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  debugAllowTestKdfParams = true;
  await testMain();
}
