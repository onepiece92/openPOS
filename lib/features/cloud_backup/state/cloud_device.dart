import 'dart:ui' show PlatformDispatcher;

import 'package:hive_flutter/hive_flutter.dart';
import 'package:uuid/uuid.dart';

import 'package:pos_app/features/cloud_backup/state/cloud_status.dart';

/// The longest device name the server accepts.
const kCloudDeviceNameMax = 60;

/// "iPhone" or "iPad" from the screen size: on iOS 16 and later
/// UIDevice.name is just the model too, and this needs no native call.
String defaultCloudDeviceName() {
  try {
    final views = PlatformDispatcher.instance.views;
    if (views.isEmpty) return 'iPhone';
    final v = views.first;
    final side = v.physicalSize.shortestSide / v.devicePixelRatio;
    return side >= 600 ? 'iPad' : 'iPhone';
  } catch (_) {
    return 'iPhone';
  }
}

/// This install's id and name for Cloud backup, in the settings box. The
/// id is made on first use (a random UUID), sent with each upload so the
/// server keeps backups per device, and kept across a restore.
class CloudDevice {
  CloudDevice(this.box, {String Function()? defaultName})
      : _defaultName = defaultName ?? defaultCloudDeviceName;
  final Box<dynamic> box;
  final String Function() _defaultName;

  String get id {
    final v = box.get(kCloudDeviceIdKey);
    if (v is String && Uuid.isValidUUID(fromString: v)) return v;
    final id = const Uuid().v4();
    box.put(kCloudDeviceIdKey, id);
    return id;
  }

  String get name {
    final v = box.get(kCloudDeviceNameKey);
    return v is String && v.trim().isNotEmpty ? v : _defaultName();
  }

  /// Trimmed, at most [kCloudDeviceNameMax] characters; empty goes back
  /// to the default.
  Future<void> setName(String n) async {
    final t = n.trim();
    if (t.isEmpty) return box.delete(kCloudDeviceNameKey);
    await box.put(
        kCloudDeviceNameKey,
        t.length > kCloudDeviceNameMax
            ? t.substring(0, kCloudDeviceNameMax)
            : t);
  }
}
