// lib/core/tracking/tracking_service.dart
import 'dart:io';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'tracking_store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../location/address_service.dart';

import '../storage/prefs_service.dart';
import '../../features/sheets/models/day_sheet.dart';
import '../../features/sheets/models/trip_row.dart';
import 'package:easy_localization/easy_localization.dart';

class TrackingSnapshot {
  final bool isTracking;
  final double distanceKm;
  final String elapsed;
  final DateTime? startTime;
  final DateTime? endTime;
  final String? startAddress;
  final String? endAddress;
  final bool gpsWaiting;
  final bool interrupted;
  final int gpsGaps;

  const TrackingSnapshot({
    required this.isTracking,
    required this.distanceKm,
    required this.elapsed,
    this.startTime,
    this.endTime,
    this.startAddress,
    this.endAddress,
    this.gpsWaiting = false,
    this.interrupted = false,
    this.gpsGaps = 0,
  });

  TrackingSnapshot copyWith({
    bool? isTracking,
    double? distanceKm,
    String? elapsed,
    DateTime? startTime,
    DateTime? endTime,
    String? startAddress,
    String? endAddress,
    bool? gpsWaiting,
    bool? interrupted,
    int? gpsGaps,
  }) {
    return TrackingSnapshot(
      isTracking: isTracking ?? this.isTracking,
      distanceKm: distanceKm ?? this.distanceKm,
      elapsed: elapsed ?? this.elapsed,
      startTime: startTime ?? this.startTime,
      endTime: endTime ?? this.endTime,
      startAddress: startAddress ?? this.startAddress,
      endAddress: endAddress ?? this.endAddress,
      gpsWaiting: gpsWaiting ?? this.gpsWaiting,
      interrupted: interrupted ?? this.interrupted,
      gpsGaps: gpsGaps ?? this.gpsGaps,
    );
  }

  factory TrackingSnapshot.empty() {
    return const TrackingSnapshot(
      isTracking: false,
      distanceKm: 0.0,
      elapsed: '00:00:00',
    );
  }
}

class TrackingStartResult {
  final TrackingSnapshot snapshot;
  const TrackingStartResult(this.snapshot);
}

class TrackingStopResult {
  final TrackingSnapshot snapshot;
  const TrackingStopResult(this.snapshot);
}

class TrackingService {
  final AddressService _addressService;
  final PrefsService _prefsService = PrefsService();
  final TrackingStore _store = TrackingStore();
  static const _native = MethodChannel('qelvi/native_tracking');
  static const _androidNative = MethodChannel('qelvi/native_android_tracking');
  String _nativeLanguage = 'en';
  bool _busy = false;
  bool _importing = false;
  bool _resuming = false;
  bool _resolvingAddresses = false;
  final Map<String, DateTime> _addressBackoff = {};

  TrackingService(this._addressService);

  Future<bool> ensurePermissions() async {
    bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      return false;
    }

    if (Platform.isAndroid && await Permission.notification.isDenied) {
      await Permission.notification.request();
    }

    LocationPermission permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
      if (permission == LocationPermission.denied) {
        return false;
      }
    }

    // --- APPLE JAVÍTÁS: Nem dobjuk ki automatikusan a Beállításokba, ha tiltva van! ---
    if (permission == LocationPermission.deniedForever) {
      return false;
    }

    if (Platform.isAndroid && permission == LocationPermission.whileInUse) {
      final alwaysStatus = await Permission.locationAlways.request();
      // --- APPLE JAVÍTÁS: Itt sem nyitjuk meg erőszakosan a Settings-et! ---
      if (!alwaysStatus.isGranted) {
        return false;
      }
    }

    return true;
  }

  Future<bool> hasRequiredPermissions() async {
    bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) return false;

    LocationPermission permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied || permission == LocationPermission.deniedForever) {
      return false;
    }

    if (Platform.isAndroid && permission == LocationPermission.whileInUse) {
      final alwaysStatus = await Permission.locationAlways.status;
      if (!alwaysStatus.isGranted) return false;
    }

    return true;
  }


  Future<bool> isRunning() async => await _store.active() != null;

  Future<Map<String, Object?>> _metadata() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    return {
      'vehicleType': prefs.getString('default_vehicle_type') ?? '',
      'fuelType': prefs.getString('default_fuel_type') ?? '',
      'carNumber': prefs.getString('default_car_number') ?? '',
      'driverName': prefs.getString('default_driver_name') ?? '',
      'eventName': prefs.getString('active_event_name') ?? '',
      'startingOdometer': prefs.getInt('default_starting_odometer') ?? 0,
    };
  }

  /// Keep the native widget's start settings in sync with the current app.
  /// Widget presentation contains no route coordinates or driver details.
  Future<void> syncNativeSettings({String? language}) async {
    if (!Platform.isIOS && !Platform.isAndroid) return;
    if (language != null) _nativeLanguage = language;
    final channel = Platform.isAndroid ? _androidNative : _native;
    await channel.invokeMethod<void>('configure', {
      'path': await _store.databasePath(),
      'metadata': jsonEncode(await _metadata()),
      'language': _nativeLanguage,
    });
  }

  Future<bool> hasCarPermission() async {
    if (!Platform.isIOS) return false;
    return await _native.invokeMethod<bool>('carPermission') ?? false;
  }

  Future<void> requestCarPermission() async {
    if (Platform.isIOS) await _native.invokeMethod<void>('requestCarPermission');
  }

  /// Migrate an unfinished trip from the previous release, without resetting km.
  Future<void> _migrateLegacy() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final raw = prefs.getString('start_time');
    final start = raw == null ? null : DateTime.tryParse(raw);
    if (start == null) return;
    if (await _store.active() == null) {
      final km = prefs.getDouble('distance_km') ??
          (prefs.getDouble('total_distance') ?? 0) / 1000;
      if (Platform.isAndroid && await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.stopService();
      }
      await _store.begin(start, await _metadata(), meters: km * 1000,
          legacyAddress: prefs.getString('start_address'));
    }
    await prefs.remove('start_time');
    await prefs.remove('start_address');
    await prefs.remove('distance_km');
    await prefs.remove('total_distance');
  }

  Future<void> _startEngine(String id) async {
    if (Platform.isIOS) {
      await _native.invokeMethod<void>('resume', {'id': id});
    } else if (Platform.isAndroid) {
      // Only the native service records GPS in v1.5. Stop the legacy engine
      // before resuming the same journal so points cannot be written twice.
      await _stopLegacyAndroidService();
      await _androidNative.invokeMethod<void>('resume', {'id': id});
      // startForegroundService is asynchronous. Wait for actual GPS registration.
      for (var attempt = 0; attempt < 50; attempt++) {
        if (await _androidNative.invokeMethod<String>('runningId') == id) return;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      throw StateError('Android GPS service did not start. Check location and battery settings.');
    } else {
      throw UnsupportedError('GPS tracking is supported on Android and iOS.');
    }
  }

  Future<bool> _engineRunning() async =>
      Platform.isIOS ? (await _native.invokeMethod<bool>('running') ?? false) :
      Platform.isAndroid ? (await _androidNative.invokeMethod<bool>('running') ?? false) : false;

  Future<void> _stopLegacyAndroidService() async {
    if (Platform.isAndroid && await FlutterForegroundTask.isRunningService) {
      final stopped = await FlutterForegroundTask.stopService();
      if (stopped is! ServiceRequestSuccess || await FlutterForegroundTask.isRunningService) {
        throw StateError('Previous GPS service is still stopping. Please try again.');
      }
    }
  }

  Future<TrackingStartResult> startTrip({bool isBackground = false}) async {
    if (_busy || _resuming) throw StateError('Tracking action already in progress.');
    _busy = true;
    String? id;
    try {
      if (!isBackground && !await ensurePermissions()) {
        throw Exception(tr('err_location_permission'));
      }
      await _migrateLegacy();
      await importCompletedTrips();
      if (await isRunning()) throw Exception(tr('err_already_started'));
      await _stopLegacyAndroidService();
      // Read settings first; START doesn't request a position or a street address.
      final metadata = await _metadata();
      if (Platform.isIOS || Platform.isAndroid) await syncNativeSettings();
      final start = DateTime.now();
      id = await _store.begin(start, metadata);
      await _startEngine(id);
      final row = await _store.find(id);
      if (row == null) throw StateError('Tracking journal unavailable.');
      return TrackingStartResult(_snapshot(row, engineRunning: true));
    } catch (_) {
      if (id != null) {
        // Preserve any already recorded data. Otherwise roll back a failed START.
        await _store.abortUnstarted(id);
      }
      rethrow;
    } finally {
      _busy = false;
    }
  }

  Future<TrackingStopResult> stopAndSaveTrip() async {
    if (_busy || _resuming) throw StateError('Tracking action already in progress.');
    _busy = true;
    final end = DateTime.now();
    try {
      final active = await _store.active();
      Map<String, Object?>? finished;
      if (active != null) {
        if (Platform.isIOS || Platform.isAndroid) {
          // Native widget and phone STOP share the same transaction. Read the
          // result back from the same database instead of saving two trips.
          final channel = Platform.isAndroid ? _androidNative : _native;
          await channel.invokeMethod<void>('stop', {'id': active['id'] as String});
          finished = await _store.find(active['id'] as String);
        } else {
          finished = await _store.finish(active['id'] as String, end);
        }
      } else {
        final queued = await _store.completed();
        if (queued.isNotEmpty) finished = queued.last;
      }
      if (finished == null) throw Exception(tr('err_not_running'));

      // The end time + distance are committed before shutting down the service.
      if (Platform.isAndroid && await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.stopService();
      }
      await importCompletedTrips();
      return TrackingStopResult(_snapshot(finished, engineRunning: false));
    } finally {
      _busy = false;
    }
  }

  /// Import stopped sessions in the app isolate, so notification STOP doesn't
  /// overwrite a concurrently edited page. A stable trackingId prevents doubles.
  Future<bool> importCompletedTrips() async {
    if (_importing) return false;
    _importing = true;
    try {
      final pending = await _store.completed();
      if (pending.isEmpty) return false;
      final sheets = await _prefsService.loadDaySheets();
      for (final row in pending) {
        final id = row['id'] as String;
        if (sheets.any((s) => s.rows.any((r) => r.trackingId == id))) continue;
        final meta = Map<String, dynamic>.from(jsonDecode(row['metadata'] as String) as Map);
        final start = DateTime.fromMillisecondsSinceEpoch(row['start_ms'] as int);
        final end = DateTime.fromMillisecondsSinceEpoch(row['end_ms'] as int);
        final day = _formatDate(end);
        final car = meta['carNumber'] as String? ?? '';
        final event = meta['eventName'] as String? ?? '';
        final ix = sheets.indexWhere((s) =>
        s.date == day && s.carNumber == car && s.eventName == event && !s.isArchived);
        late DaySheet sheet;
        if (ix >= 0) {
          sheet = sheets[ix];
        } else {
          int odo = (meta['startingOdometer'] as num?)?.toInt() ?? 0;
          final prior = sheets.where((s) => s.carNumber == car).toList();
          prior.sort((a,b) => _sheetDate(b.date).compareTo(_sheetDate(a.date)));
          if (prior.isNotEmpty && prior.first.startingOdometer > 0) {
            odo = prior.first.startingOdometer + prior.first.totalKm.ceil();
          }
          sheet = DaySheet(
            id: DateTime.now().microsecondsSinceEpoch,
            vehicleType: meta['vehicleType'] as String? ?? '',
            fuelType: meta['fuelType'] as String? ?? '',
            date: day, carNumber: car,
            driverName: meta['driverName'] as String? ?? '',
            eventName: event, startingOdometer: odo, rows: [],
          );
          sheets.insert(0, sheet);
        }
        final first = TrackingStore.endpoint(row, 'first');
        final last = TrackingStore.endpoint(row, 'last');
        final legacy = row['legacy_address'] as String?;
        sheet.rows.add(TripRow(
          departurePlace: legacy ?? first ?? tr('unknown_location'),
          departureTime: _formatTime(start),
          arrivalPlace: last ?? tr('unknown_location'),
          arrivalTime: _formatTime(end),
          // Retain Qelvi's existing whole-kilometre rounding for the sheet.
          km: ((row['meters'] as num) / 1000).ceilToDouble(),
          trackingId: id,
          gpsStart: first, gpsEnd: last,
          gpsStartAccuracy: (row['gaps'] as int) > 0 ? null : (row['first_acc'] as num?)?.toDouble(),
          gpsEndAccuracy: (row['gaps'] as int) > 0 ? null : (row['last_acc'] as num?)?.toDouble(),
          gpsGaps: row['gaps'] as int,
          startAddressPending: legacy == null && first != null,
          endAddressPending: last != null,
        ));
      }
      await _prefsService.saveDaySheets(sheets);
      for (final row in pending) {
        await _store.removeImported(row['id'] as String);
      }
      return true;
    } finally {
      _importing = false;
    }
  }

  /// Resolve one pending endpoint at a time, outside the GPS/START/STOP path.
  /// If the user opens an editor during the request, leave it queued.
  Future<bool> resolvePendingAddress({required bool Function() canApply}) async {
    if (_resolvingAddresses || _busy || _importing || !canApply()) return false;
    _resolvingAddresses = true;
    try {
      final sheets = await _prefsService.loadDaySheets();
      for (final sheet in sheets) {
        for (final row in sheet.rows) {
          if (row.trackingId == null) continue;
          for (final start in [true, false]) {
            final pending = start ? row.startAddressPending : row.endAddressPending;
            final coordinates = start ? row.gpsStart : row.gpsEnd;
            final shown = start ? row.departurePlace : row.arrivalPlace;
            if (!pending || coordinates == null || shown != coordinates) continue;
            final key = '${row.trackingId}:${start ? 'start' : 'end'}';
            final blockedUntil = _addressBackoff[key];
            if (blockedUntil != null && DateTime.now().isBefore(blockedUntil)) continue;
            final parts = coordinates.split(',');
            if (parts.length != 2) continue;
            final lat = double.tryParse(parts[0].trim());
            final lon = double.tryParse(parts[1].trim());
            if (lat == null || lon == null) continue;
            final label = await _addressService.resolveCoordinates(
              lat, lon, accuracy: start ? row.gpsStartAccuracy : row.gpsEndAccuracy,
            );
            if (label == null) {
              _addressBackoff[key] = DateTime.now().add(const Duration(minutes: 3));
              return false;
            }
            if (!canApply() || _busy || _importing) return false;
            _addressBackoff.remove(key);

            // Re-read after the network round trip; never overwrite a manual edit.
            final fresh = await _prefsService.loadDaySheets();
            if (!canApply() || _busy || _importing) return false;
            for (final freshSheet in fresh) {
              for (final r in freshSheet.rows) {
                if (r.trackingId != row.trackingId) continue;
                if (start && r.startAddressPending && r.departurePlace == coordinates &&
                    r.gpsStart == coordinates) {
                  r.departurePlace = label;
                  r.startAddressPending = false;
                } else if (!start && r.endAddressPending && r.arrivalPlace == coordinates &&
                    r.gpsEnd == coordinates) {
                  r.arrivalPlace = label;
                  r.endAddressPending = false;
                } else {
                  return false;
                }
                await _prefsService.saveDaySheets(fresh);
                return true;
              }
            }
            return false;
          }
        }
      }
      return false;
    } catch (e) {
      debugPrint('Qelvi address retry: $e');
      return false;
    } finally {
      _resolvingAddresses = false;
    }
  }

  Future<TrackingSnapshot> restoreState({bool resume = false}) async {
    if (resume) {
      await _migrateLegacy();
      await _stopLegacyAndroidService();
      if (Platform.isIOS || Platform.isAndroid) await syncNativeSettings();
    }
    final row = await _store.active();
    if (row == null) return TrackingSnapshot.empty();
    if (resume && !_busy && !_resuming && !await _engineRunning()) {
      _resuming = true;
      try {
        if (await hasRequiredPermissions()) await _startEngine(row['id'] as String);
      } catch (e) {
        debugPrint('Qelvi tracking resume failed: $e');
      } finally {
        _resuming = false;
      }
    }
    return _snapshot(row, engineRunning: await _engineRunning());
  }

  TrackingSnapshot _snapshot(Map<String, Object?> row, {required bool engineRunning}) {
    final end = row['end_ms'] as int?;
    final seen = row['seen_ms'] as int?;
    return TrackingSnapshot(
      isTracking: end == null,
      distanceKm: (row['meters'] as num) / 1000,
      elapsed: TrackingStore.elapsed(row),
      startTime: DateTime.fromMillisecondsSinceEpoch(row['start_ms'] as int),
      endTime: end == null ? null : DateTime.fromMillisecondsSinceEpoch(end),
      startAddress: (row['legacy_address'] as String?) ?? TrackingStore.endpoint(row, 'first'),
      endAddress: end == null ? null : TrackingStore.endpoint(row, 'last'),
      gpsWaiting: end == null && (seen == null || DateTime.now().millisecondsSinceEpoch - seen > 15000),
      interrupted: end == null && !engineRunning,
      gpsGaps: row['gaps'] as int,
    );
  }

  DateTime _sheetDate(String text) {
    final p = text.split('.');
    if (p.length != 3) return DateTime(1970);
    return DateTime(int.tryParse(p[2]) ?? 1970, int.tryParse(p[1]) ?? 1, int.tryParse(p[0]) ?? 1);
  }

  String _formatDate(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year}';

  String _formatTime(DateTime d) =>
      '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
}
