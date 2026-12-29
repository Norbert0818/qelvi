import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'location_recorder.dart';
import 'tracking_store.dart';

@pragma('vm:entry-point')
void startCallback() {
  FlutterForegroundTask.setTaskHandler(MyTaskHandler());
}

class MyTaskHandler extends TaskHandler {
  final _store = TrackingStore();
  final _recorder = LocationRecorder();
  bool _busy = false;
  bool _stopping = false;

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    await _tick();
  }

  @override
  void onRepeatEvent(DateTime timestamp) => unawaited(_tick());

  Future<void> _tick() async {
    if (_busy || _stopping) return;
    _busy = true;
    try {
      final row = await _store.active();
      if (_stopping) return;
      if (row == null) {
        await _recorder.stop();
        await FlutterForegroundTask.stopService();
        return;
      }
      await _recorder.start(row['id'] as String);
      if (_stopping) return;
      final km = (row['meters'] as num) / 1000.0;
      final elapsed = TrackingStore.elapsed(row);
      final seen = row['seen_ms'] as int?;
      final weak = seen == null || DateTime.now().millisecondsSinceEpoch - seen > 15000;
      await FlutterForegroundTask.updateService(
        notificationTitle: 'Qelvi GPS Tracking',
        notificationText: '${km.toStringAsFixed(2)} km – $elapsed${weak ? ' · GPS …' : ''}',
      );
      FlutterForegroundTask.sendDataToMain({'type': 'update', 'distanceKm': km, 'elapsed': elapsed});
    } catch (e) {
      debugPrint('Qelvi background tracking: $e');
    } finally {
      _busy = false;
    }
  }

  Future<void> _finish() async {
    if (_stopping) return;
    _stopping = true;
    try {
      final end = DateTime.now();
      final row = await _store.active();
      if (row != null) await _store.finish(row['id'] as String, end);
      await _recorder.stop();
      FlutterForegroundTask.sendDataToMain({'type': 'stopped'});
      await FlutterForegroundTask.stopService();
    } catch (e) {
      debugPrint('Qelvi stop failed: $e');
      _stopping = false;
    }
  }

  @override
  void onNotificationButtonPressed(String id) {
    if (id == 'stop' || id == 'btn_stop') unawaited(_finish());
  }

  @override
  Future<void> onDestroy(DateTime timestamp) async {
    await _recorder.stop();
    // OS termination is not a user STOP. The journal remains resumable.
  }

  @override
  void onNotificationPressed() {
    FlutterForegroundTask.launchApp();
  }
}
