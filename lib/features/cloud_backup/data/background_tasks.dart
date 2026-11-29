import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The iOS background task that lets automatic Cloud backup run "about
/// daily" while the app is not open (BGTaskScheduler, a BGProcessingTask
/// that needs a network connection). Native side: `ios/Runner/AppDelegate.swift`,
/// `com.openpos/cloud_background`. No package.
///
/// Only the automatic-backup host calls this, and only while Cloud backup
/// is on (or to cancel once it is turned off). It never makes a request by
/// itself: iOS wakes the app and asks Dart to run the backup, and the
/// backup's own checks decide whether anything is sent.
abstract class CloudBackgroundScheduler {
  /// Starts answering iOS's wake-ups with [onRun] (true: the task did its
  /// job or had nothing to do; false: it failed).
  Future<void> attach(Future<bool> Function() onRun);

  /// Stops answering (a wake-up then completes with nothing done).
  Future<void> detach();

  /// Asks iOS to wake the app no earlier than [at]. Replaces any earlier
  /// request. iOS decides when (or whether) it actually runs.
  Future<void> schedule(DateTime at);

  /// Withdraws the request, if any.
  Future<void> cancel();
}

const kCloudBackgroundChannel = MethodChannel('com.openpos/cloud_background');

/// The BGTaskScheduler identifier (also in Info.plist,
/// BGTaskSchedulerPermittedIdentifiers).
const kCloudBackgroundTaskId = 'com.brandbuilder.openpos.cloudbackup';

/// The real one, over the method channel. Every call is best effort: a
/// device or simulator that cannot schedule background tasks is fine, the
/// app-open check still runs.
class IosBackgroundScheduler implements CloudBackgroundScheduler {
  const IosBackgroundScheduler([this._channel = kCloudBackgroundChannel]);
  final MethodChannel _channel;

  Future<void> _call(String method, [Object? args]) async {
    try {
      await _channel.invokeMethod<Object?>(method, args);
    } on PlatformException catch (e) {
      debugPrint('Cloud backup background: $method: ${e.message}');
    } on MissingPluginException {/* not on iOS, or in a test */}
  }

  @override
  Future<void> attach(Future<bool> Function() onRun) async {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'run':
          return onRun();
        case 'expire':
          return null; // iOS ended the time; the upload notes its failure
      }
      throw MissingPluginException();
    });
    await _call('ready');
  }

  @override
  Future<void> detach() async {
    _channel.setMethodCallHandler(null);
    await _call('unready');
  }

  @override
  Future<void> schedule(DateTime at) => _call('schedule', {
        'seconds': at.difference(DateTime.now()).inSeconds.clamp(60, 1 << 30),
      });

  @override
  Future<void> cancel() => _call('cancel');
}

/// In memory: tests.
class MemoryBackgroundScheduler implements CloudBackgroundScheduler {
  Future<bool> Function()? onRun;
  DateTime? scheduledAt;
  int schedules = 0;
  int cancels = 0;
  final calls = <String>[];

  bool get attached => onRun != null;

  @override
  Future<void> attach(Future<bool> Function() onRun) async {
    calls.add('attach');
    this.onRun = onRun;
  }

  @override
  Future<void> detach() async {
    calls.add('detach');
    onRun = null;
  }

  @override
  Future<void> schedule(DateTime at) async {
    calls.add('schedule');
    schedules++;
    scheduledAt = at;
  }

  @override
  Future<void> cancel() async {
    calls.add('cancel');
    cancels++;
    scheduledAt = null;
  }

  /// What iOS does when it wakes the app.
  Future<bool> wake() => onRun!();
}
