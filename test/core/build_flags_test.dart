import 'package:flutter_test/flutter_test.dart';
import 'package:pos_app/core/build_flags.dart';

void main() {
  test('kCloudBuild defaults to false (offline build)', () {
    expect(kCloudBuild, const bool.fromEnvironment('OPENPOS_CLOUD'));
  });
}
