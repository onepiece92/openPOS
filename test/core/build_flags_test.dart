import 'package:flutter_test/flutter_test.dart';
import 'package:pos_app/core/build_flags.dart';
import 'package:pos_app/core/providers/feature_flags.dart';

void main() {
  tearDown(() {
    debugCloudBuildOverride = null;
    debugCloudPlatform = null;
  });

  test('kCloudBuild defaults to false (offline build)', () {
    expect(kCloudBuild, const bool.fromEnvironment('OPENPOS_CLOUD'));
  });

  test('Cloud backup exists only in a cloud build on iOS', () {
    for (final (cloud, platform, want) in [
      (true, 'ios', true),
      (true, 'android', false), // the Google Play cloud flavor
      (true, 'macos', false),
      (false, 'ios', false), // offline build
      (false, 'android', false),
    ]) {
      debugCloudBuildOverride = cloud;
      debugCloudPlatform = platform;
      expect(cloudBackupAvailable, want, reason: '$cloud $platform');
      expect(Feature.cloudBackup.available, want);
      expect(Feature.shown.contains(Feature.cloudBackup), want);
      // Stored on still means off where it does not exist.
      expect(FeatureFlags.only(const {Feature.cloudBackup}).cloudBackup, want);
    }
  });
}
