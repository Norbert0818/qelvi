import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'tracking_store.dart';

/// Runs in the Android foreground service, or in the iOS app's location session.
class LocationRecorder {
  final TrackingStore _store = TrackingStore();
  StreamSubscription<Position>? _subscription;
  Future<void> _writes = Future.value();
  String? _id;

  bool get isSubscribed => _subscription != null;

  LocationSettings get settings {
    if (Platform.isIOS) {
      return AppleSettings(
        accuracy: LocationAccuracy.bestForNavigation,
        activityType: ActivityType.automotiveNavigation,
        distanceFilter: 0,
        allowBackgroundLocationUpdates: true,
        showBackgroundLocationIndicator: true,
        pauseLocationUpdatesAutomatically: false,
      );
    }
    return AndroidSettings(
      accuracy: LocationAccuracy.bestForNavigation,
      distanceFilter: 0,
      forceLocationManager: false,
      intervalDuration: const Duration(seconds: 2),
    );
  }

  Future<void> start(String id) async {
    if (_id == id && _subscription != null) return;
    await stop();
    _id = id;
    _subscription = Geolocator.getPositionStream(locationSettings: settings).listen(
          (position) {
        _writes = _writes.then((_) => _store.record(id, position)).catchError(
              (Object error, StackTrace stack) {
            debugPrint('Qelvi GPS write failed: $error');
          },
        );
      },
      onError: (Object error) => debugPrint('Qelvi GPS stream: $error'),
      onDone: () { _subscription = null; },
      cancelOnError: false,
    );
  }

  Future<void> stop() async {
    await _subscription?.cancel();
    _subscription = null;
    await _writes;
    _id = null;
  }
}
