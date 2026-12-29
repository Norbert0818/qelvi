// lib/core/location/address_service.dart
import 'dart:convert';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;

class AddressCleaner {
  // --- TELJES ROMÁN ÉS MAGYAR MEGYE LISTA A BIZTOS SZŰRÉSHEZ ---
  static const _counties = {
    // Román megyék
    'alba', 'arad', 'argeș', 'arges', 'bacău', 'bacau', 'bihor', 'bistrița-năsăud', 'bistrita-nasaud',
    'botoșani', 'botosani', 'brașov', 'brasov', 'brăila', 'braila', 'buzău', 'buzau', 'caraș-severin',
    'caras-severin', 'călărași', 'calarasi', 'cluj', 'constanța', 'constanta', 'covasna', 'dâmbovița',
    'dambovita', 'dolj', 'galați', 'galati', 'giurgiu', 'gorj', 'harghita', 'hunedoara', 'ialomița',
    'ialomita', 'iași', 'iasi', 'ilfov', 'maramureș', 'maramures', 'mehedinți', 'mehedinti', 'mureș',
    'mures', 'neamț', 'neamt', 'olt', 'prahova', 'satu mare', 'sălaj', 'salaj', 'sibiu', 'suceava',
    'teleorman', 'timiș', 'timis', 'tulcea', 'vaslui', 'vâlcea', 'valcea', 'vrancea', 'bucurești', 'bucuresti',
    // Magyar megyék
    'bács-kiskun', 'baranya', 'békés', 'bekes', 'borsod-abaúj-zemplén', 'borsod-abauj-zemplen',
    'csongrád-csanád', 'csongrad-csanad', 'csongrád', 'csongrad', 'fejér', 'fejer', 'győr-moson-sopron',
    'gyor-moson-sopron', 'hajdú-bihar', 'hajdu-bihar', 'heves', 'jász-nagykun-szolnok', 'jasz-nagykun-szolnok',
    'komárom-esztergom', 'komarom-esztergom', 'nógrád', 'nograd', 'pest', 'somogy', 'szabolcs-szatmár-bereg',
    'szabolcs-szatmar-bereg', 'tolna', 'vas', 'veszprém', 'veszprem', 'zala', 'budapest'
  };

  static bool _isCounty(String text) {
    final cleanText = text.toLowerCase()
        .replaceAll('județul', '')
        .replaceAll('judetul', '')
        .replaceAll('jud.', '')
        .replaceAll('jud', '')
        .replaceAll('county', '')
        .replaceAll('megye', '')
        .trim();
    return _counties.contains(cleanText);
  }

  static String clean(String raw, bool showCity) {
    if (raw.trim().isEmpty) return '';
    // Offline coordinates must survive address cleaning and Excel export intact.
    if (RegExp(r'^-?\d+\.\d+\s*,\s*-?\d+\.\d+$').hasMatch(raw.trim())) return raw.trim();
    if (raw == 'Unknown location' || raw == 'Locație necunoscută') return raw;

    String text = raw.trim();
    text = text.replaceAll(RegExp(r'\bStrada\b', caseSensitive: false), 'Str.');
    text = text.replaceAll(RegExp(r'\bBulevardul\b', caseSensitive: false), 'Bd.');
    text = text.replaceAll(RegExp(r'\bBd\.\b', caseSensitive: false), 'Bd.');

    List<String> parts = text.split(',').map((e) => e.trim()).toList();

    // 1. Kiemelt helyek (Hotel, benzinkút stb.) azonnali visszaadása
    final containsKeywords = [
      'hotel', 'pensiune', 'panzió', 'panzio', 'motel', 'hostel', 'resort',
      'petrom', 'rompetrol', 'lukoil', 'socar',
      'airport', 'aeroport', 'kaufland', 'lidl', 'auchan', 'carrefour', 'penny', 'profi', 'mega image'
    ];
    final exactMatchKeywords = ['omv', 'mol', 'peco', 'gaz'];

    for (String part in parts) {
      final pLower = part.toLowerCase();
      for (String kw in containsKeywords) {
        if (pLower.contains(kw)) return part;
      }
      for (String kw in exactMatchKeywords) {
        if (RegExp('\\b$kw\\b').hasMatch(pLower)) return part;
      }
    }

    // 2. Irányítószámok, országok és egyértelmű megye-szavak kiszűrése
    parts = parts.where((p) {
      if (RegExp(r'^\d{4,6}$').hasMatch(p)) return false;
      final up = p.toUpperCase();
      if (['ROU', 'ROMANIA', 'ROMÂNIA', 'HU', 'HUN', 'MAGYARORSZÁG'].contains(up)) return false;
      if (up.startsWith('JUDEȚUL ') || up.startsWith('JUD. ') || up.startsWith('JUD ')) return false;
      if (up.endsWith(' MEGYE') || up.endsWith(' JUDET')) return false;
      return true;
    }).toList();

    if (parts.isEmpty) return '';

    // --- ÚJ JAVÍTÁS: Ha a cím végén (a város után) egy megye neve áll (pl. "Sălaj", "Cluj"), levágjuk! ---
    while (parts.length >= 3 && _isCounty(parts.last)) {
      parts.removeLast();
    }

    // Duplikációk kiszűrése (pl. ha a város neve kétszer szerepelne egymás után)
    final deduplicated = <String>[];
    for (final p in parts) {
      if (deduplicated.isEmpty || deduplicated.last.toLowerCase() != p.toLowerCase()) {
        deduplicated.add(p);
      }
    }
    parts = deduplicated;

    if (parts.isEmpty) return '';

    // 3. Megjelenítés szabályozása (Excel vs. UI)
    if (!showCity) {
      bool firstIsStreet = RegExp(r'\d').hasMatch(parts[0]) ||
          parts[0].toLowerCase().startsWith('str.') ||
          parts[0].toLowerCase().startsWith('bd.') ||
          parts[0].toLowerCase().startsWith('calea') ||
          parts[0].toLowerCase().startsWith('piața') ||
          parts[0].toLowerCase().startsWith('dn') ||
          parts[0].toLowerCase().startsWith('dj') ||
          parts[0].toLowerCase().startsWith('dc');

      if (firstIsStreet) {
        return parts[0];
      } else {
        if (parts.length >= 2) return '${parts[0]}, ${parts[1]}';
        return parts[0];
      }
    } else {
      if (parts.length > 3) return parts.sublist(0, 3).join(', ');
      return parts.join(', ');
    }
  }
}

class AddressService {
  static const _timeout = Duration(seconds: 5);

  Future<String> resolveAddress(Position pos) async {
    return await resolveCoordinates(pos.latitude, pos.longitude, accuracy: pos.accuracy)
        ?? '${pos.latitude.toStringAsFixed(6)}, ${pos.longitude.toStringAsFixed(6)}';
  }

  /// A failed lookup isn't a trip failure. Null means "leave this pending".
  /// Coordinates, not a nearby place search, determine the address.
  Future<String?> resolveCoordinates(double lat, double lon, {double? accuracy}) async {
    if (!lat.isFinite || !lon.isFinite || lat.abs() > 90 || lon.abs() > 180) return null;
    // Without reliable position accuracy never assert a particular house number.
    final exact = accuracy != null && accuracy.isFinite && accuracy > 0 && accuracy <= 15;
    final native = await _nativeAddress(lat, lon, exact);
    if (native != null) return native;
    return _googleAddress(lat, lon, exact);
  }

  String? _format(String street, String house, String town, bool exact) {
    street = street.trim();
    house = house.trim();
    town = town.trim();
    if (street.isEmpty) return null;
    final alreadyIncludesNumber = house.isNotEmpty &&
        street.toLowerCase().endsWith(' ${house.toLowerCase()}');
    if (!exact && alreadyIncludesNumber) {
      street = street.substring(0, street.length - house.length).trim();
    }
    final streetFull = exact && house.isNotEmpty && !alreadyIncludesNumber
        ? '$street $house' : street;
    final cleaned = AddressCleaner.clean(
      [streetFull, if (town.isNotEmpty && town.toLowerCase() != street.toLowerCase()) town].join(', '),
      true,
    );
    if (cleaned.isEmpty) return null;
    return exact ? cleaned : '~ $cleaned';
  }

  Future<String?> _nativeAddress(double lat, double lon, bool exact) async {
    try {
      final places = await placemarkFromCoordinates(lat, lon).timeout(_timeout);
      for (final p in places) {
        final street = (p.thoroughfare ?? '').trim();
        final house = (p.subThoroughfare ?? '').trim();
        final town = (p.locality ?? '').trim().isNotEmpty
            ? p.locality!.trim() : (p.subAdministrativeArea ?? '').trim();
        // Prefer thoroughfare, not a POI name or the entire formatted address.
        final result = _format(street, house, town, exact);
        if (result != null) return result;
      }
    } catch (_) {
      // No network / native geocoder unavailable: retry later.
    }
    return null;
  }

  Future<String?> _googleAddress(double lat, double lon, bool exact) async {
    final apiKey = dotenv.env['GOOGLE_MAPS_API_KEY'] ?? '';
    if (apiKey.isEmpty) return null;
    try {
      final uri = Uri.https('maps.googleapis.com', '/maps/api/geocode/json', {
        'latlng': '$lat,$lon', 'key': apiKey,
        'language': 'ro',
      });
      final response = await http.get(uri).timeout(_timeout);
      if (response.statusCode != 200) return null;
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      if (data['status'] != 'OK') return null;
      final results = (data['results'] as List?) ?? [];
      for (final value in results) {
        final result = Map<String, dynamic>.from(value as Map);
        final components = ((result['address_components'] as List?) ?? []);
        String component(String type) {
          for (final value in components) {
            final c = Map<String, dynamic>.from(value as Map);
            if ((c['types'] as List? ?? []).contains(type)) {
              return (c['long_name'] as String? ?? '').trim();
            }
          }
          return '';
        }
        final street = component('route');
        final number = component('street_number');
        final locality = component('locality');
        final town = locality.isNotEmpty ? locality : component('postal_town');
        final geometry = result['geometry'] as Map?;
        final location = geometry?['location'] as Map?;
        final resultLat = (location?['lat'] as num?)?.toDouble();
        final resultLon = (location?['lng'] as num?)?.toDouble();
        final close = resultLat != null && resultLon != null &&
            Geolocator.distanceBetween(lat, lon, resultLat, resultLon) <= 35;
        final precise = exact && close && result['partial_match'] != true &&
            geometry?['location_type'] == 'ROOFTOP';
        // Never use a house number from a distant/approximate result.
        final label = _format(street, precise ? number : '', town, precise);
        if (label != null) return label;
      }
    } catch (_) {
      // API not enabled, offline, timeout, etc. Preserve coordinates.
    }
    return null;
  }
}
