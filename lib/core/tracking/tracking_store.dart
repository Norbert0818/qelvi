import 'dart:convert';
import 'dart:math' as math;

import 'package:geolocator/geolocator.dart';
import 'package:sqflite/sqflite.dart';

/// The journal is authoritative while a trip is in progress. No network calls.
class TrackingStore {
  static Future<Database>? _opening;

  Future<Database> get _db async {
    try {
      return await (_opening ??= _open());
    } catch (_) {
      _opening = null;
      rethrow;
    }
  }

  static Future<Database> _open() async {
    final path = '${await getDatabasesPath()}/qelvi_tracking.db';
    return openDatabase(path, version: 1, onCreate: (db, _) async {
      await db.execute('''
        CREATE TABLE trips (
          id TEXT PRIMARY KEY, start_ms INTEGER NOT NULL, end_ms INTEGER,
          meters REAL NOT NULL DEFAULT 0, metadata TEXT NOT NULL,
          first_lat REAL, first_lon REAL, first_acc REAL,
          last_lat REAL, last_lon REAL, last_acc REAL, last_ms INTEGER,
          seen_ms INTEGER, gaps INTEGER NOT NULL DEFAULT 0,
          legacy_address TEXT
        )
      ''');
      await db.execute('''
        CREATE TABLE points (
          trip_id TEXT NOT NULL, time_ms INTEGER NOT NULL,
          lat REAL NOT NULL, lon REAL NOT NULL, accuracy REAL NOT NULL,
          PRIMARY KEY (trip_id, time_ms)
        )
      ''');
    });
  }

  /// Open the existing v1.3 journal before handing its path to native iOS.
  Future<String> databasePath() async => (await _db).path;

  Future<Map<String, Object?>?> active() async {
    final rows = await (await _db).query('trips', where: 'end_ms IS NULL', limit: 1);
    return rows.isEmpty ? null : rows.first;
  }

  Future<Map<String, Object?>?> find(String id) async {
    final rows = await (await _db).query('trips', where: 'id = ?', whereArgs: [id]);
    return rows.isEmpty ? null : rows.first;
  }

  Future<String> begin(DateTime start, Map<String, Object?> metadata, {
    double meters = 0, String? legacyAddress,
  }) async {
    return (await _db).transaction((txn) async {
      final rows = await txn.query('trips', where: 'end_ms IS NULL', limit: 1);
      if (rows.isNotEmpty) throw StateError('A trip is already active.');
      final id = start.microsecondsSinceEpoch.toString();
      await txn.insert('trips', {
        'id': id, 'start_ms': start.millisecondsSinceEpoch,
        'meters': meters, 'metadata': jsonEncode(metadata),
        'legacy_address': legacyAddress,
      });
      return id;
    });
  }

  Future<void> record(String id, Position position) async {
    final acc = position.accuracy;
    final lat = position.latitude;
    final lon = position.longitude;
    final time = position.timestamp.millisecondsSinceEpoch;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!acc.isFinite || acc <= 0 || acc > 50 ||
        !lat.isFinite || !lon.isFinite || lat.abs() > 90 || lon.abs() > 180 ||
        now - time > 30000 || time - now > 5000) return;

    await (await _db).transaction((txn) async {
      final rows = await txn.query('trips', where: 'id = ? AND end_ms IS NULL',
          whereArgs: [id], limit: 1);
      if (rows.isEmpty) return;
      final r = rows.first;
      if (time < (r['start_ms'] as int) || time <= (r['seen_ms'] as int? ?? 0)) return;

      final prevLat = (r['last_lat'] as num?)?.toDouble();
      final prevLon = (r['last_lon'] as num?)?.toDouble();
      final prevAcc = (r['last_acc'] as num?)?.toDouble();
      final prevMs = r['last_ms'] as int?;
      final seenMs = r['seen_ms'] as int?;
      double meters = (r['meters'] as num).toDouble();
      int gaps = r['gaps'] as int;
      final update = <String, Object?>{'seen_ms': time};
      if (prevLat != null && prevLon != null && prevMs != null) {
        final seconds = (time - prevMs) / 1000.0;
        final step = Geolocator.distanceBetween(prevLat, prevLon, lat, lon);
        final gap = seenMs != null && time - seenMs > 60000;
        if (gap) {
          // Don't invent a straight-line journey through an unobserved gap.
          gaps++;
        } else {
          final threshold = math.max(4.0, math.min(20.0, (acc + (prevAcc ?? acc)) * 0.45));
          final stationary = position.speed >= 0 && position.speed < 0.7;
          if (step < threshold || (stationary && step < acc + (prevAcc ?? acc))) {
            await txn.update('trips', update, where: 'id = ?', whereArgs: [id]);
            return;
          }
          if (seconds <= 0 || step / seconds > 55) return;
          meters += step;
        }
      }

      if (r['first_lat'] == null) {
        update.addAll({'first_lat': lat, 'first_lon': lon, 'first_acc': acc});
        if (time - (r['start_ms'] as int) > 60000) gaps++;
      }
      update.addAll({
        'meters': meters, 'last_lat': lat, 'last_lon': lon, 'last_acc': acc,
        'last_ms': time, 'gaps': gaps,
      });
      await txn.update('trips', update, where: 'id = ?', whereArgs: [id]);
      await txn.insert('points', {
        'trip_id': id, 'time_ms': time, 'lat': lat, 'lon': lon, 'accuracy': acc,
      });
    });
  }

  Future<Map<String, Object?>?> finish(String id, DateTime end) async {
    return (await _db).transaction((txn) async {
      final rows = await txn.query('trips', where: 'id = ?', whereArgs: [id]);
      if (rows.isEmpty) return null;
      final row = rows.first;
      if (row['end_ms'] != null) return row;
      final ms = math.max(end.millisecondsSinceEpoch, row['start_ms'] as int);
      final lastSeen = row['seen_ms'] as int?;
      final gaps = (row['gaps'] as int) + ((lastSeen == null || ms - lastSeen > 60000) ? 1 : 0);
      await txn.update('trips', {'end_ms': ms, 'gaps': gaps}, where: 'id = ?', whereArgs: [id]);
      return {...row, 'end_ms': ms, 'gaps': gaps};
    });
  }

  Future<List<Map<String, Object?>>> completed() async =>
      (await _db).query('trips', where: 'end_ms IS NOT NULL', orderBy: 'start_ms ASC');

  Future<void> removeImported(String id) async {
    await (await _db).transaction((txn) async {
      await txn.delete('points', where: 'trip_id = ?', whereArgs: [id]);
      await txn.delete('trips', where: 'id = ? AND end_ms IS NOT NULL', whereArgs: [id]);
    });
  }

  Future<void> abortUnstarted(String id) async {
    await (await _db).transaction((txn) async {
      await txn.delete('trips', where: 'id = ? AND end_ms IS NULL AND first_lat IS NULL',
          whereArgs: [id]);
    });
  }

  static String? endpoint(Map<String, Object?> row, String prefix) {
    final lat = row['${prefix}_lat'] as num?;
    final lon = row['${prefix}_lon'] as num?;
    if (lat == null || lon == null) return null;
    return '${lat.toStringAsFixed(6)}, ${lon.toStringAsFixed(6)}';
  }

  static String elapsed(Map<String, Object?> row, [DateTime? now]) {
    final start = row['start_ms'] as int;
    final end = row['end_ms'] as int? ?? (now ?? DateTime.now()).millisecondsSinceEpoch;
    final d = Duration(milliseconds: math.max(0, end - start));
    final h = d.inHours.toString().padLeft(2, '0');
    final m = (d.inMinutes % 60).toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$h:$m:$s';
  }
}
