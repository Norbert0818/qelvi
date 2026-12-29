// lib/features/sheets/trip_rows_editor_page.dart
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:flutter_typeahead/flutter_typeahead.dart';
import 'package:geolocator/geolocator.dart';
import 'models/day_sheet.dart';
import 'models/trip_row.dart';
import 'package:easy_localization/easy_localization.dart';
import '../../core/location/address_service.dart';

class _RowWrapper {
  final Key key;
  final TripRow row;
  _RowWrapper({required this.key, required this.row});
}

class TripRowsEditorPage extends StatefulWidget {
  final DaySheet daySheet;

  const TripRowsEditorPage({
    super.key,
    required this.daySheet,
  });

  @override
  State<TripRowsEditorPage> createState() => _TripRowsEditorPageState();
}

class _TripRowsEditorPageState extends State<TripRowsEditorPage> {
  late List<_RowWrapper> wrappedRows;
  Position? _currentPosition;
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _initEngine();

    wrappedRows = widget.daySheet.rows.map((r) {
      return _RowWrapper(
        key: UniqueKey(),
        row: TripRow.fromJson(r.toJson()),
      );
    }).toList();
  }

  Future<void> _initEngine() async {
    try {
      LocationPermission perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }

      if (perm == LocationPermission.whileInUse || perm == LocationPermission.always) {
        Position? pos = await Geolocator.getLastKnownPosition();
        pos ??= await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high, timeLimit: const Duration(seconds: 3));
        if (pos != null) {
          _currentPosition = pos;
        }
      }
    } catch (e) {
      print("⚠️ Init hiba: $e");
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _addRow() {
    setState(() {
      wrappedRows.add(
        _RowWrapper(
          key: UniqueKey(),
          row: TripRow(departurePlace: '', departureTime: '', arrivalPlace: '', arrivalTime: '', km: 0),
        ),
      );
    });
  }

  void _save() {
    final updatedRows = wrappedRows.map((w) => w.row).toList();
    for (final row in updatedRows) {
      if (row.departurePlace != row.gpsStart) row.startAddressPending = false;
      if (row.arrivalPlace != row.gpsEnd) row.endAddressPending = false;
    }

    // --- ÚJ: Automatikus időrendi rendezés (Reggeltől estig: pl. 08:00 -> 12:20 -> 14:47) ---
    updatedRows.sort((a, b) {
      // Ha valamelyik indulási idő véletlenül üres maradt, azt a lista legaljára tesszük
      if (a.departureTime.isEmpty) return 1;
      if (b.departureTime.isEmpty) return -1;

      // Mivel 24 órás formátumot használunk (pl. "08:30", "14:47"),
      // a szöveges összehasonlítás tökéletes időrendi sorrendet ad!
      return a.departureTime.compareTo(b.departureTime);
    });

    final updatedSheet = DaySheet(
      id: widget.daySheet.id,
      vehicleType: widget.daySheet.vehicleType,
      fuelType: widget.daySheet.fuelType,
      date: widget.daySheet.date,
      carNumber: widget.daySheet.carNumber,
      driverName: widget.daySheet.driverName,
      eventName: widget.daySheet.eventName,
      isArchived: widget.daySheet.isArchived,
      startingOdometer: widget.daySheet.startingOdometer,
      rows: updatedRows,
    );

    Navigator.pop(context, updatedSheet);
  }

  Future<List<String>> _getEsriSuggestions(String query) async {
    final q = query.trim();
    if (q.length < 2) return [];

    String urlString = 'https://geocode.arcgis.com/arcgis/rest/services/World/GeocodeServer/suggest?text=${Uri.encodeComponent(q)}&countryCode=RO,HU&f=json&maxSuggestions=6';
    if (_currentPosition != null) {
      urlString += '&location=${_currentPosition!.longitude},${_currentPosition!.latitude}&distance=100000';
    }

    try {
      final response = await http.get(Uri.parse(urlString));
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        final List suggestions = data['suggestions'] ?? [];

        // --- JAVÍTVA: A keresőben MINDIG várossal (true) adjuk vissza a javaslatokat! ---
        final cleanSuggestions = suggestions.map((s) => AddressCleaner.clean(s['text'].toString(), true)).toList();

        return cleanSuggestions.toSet().toList();
      }
    } catch (_) {}
    return [];
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final bottomSafe = MediaQuery.of(context).viewPadding.bottom;

    if (_isLoading) return const Scaffold(body: Center(child: CircularProgressIndicator()));

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        surfaceTintColor: Colors.transparent,
        title: Text('trip_rows_title'.tr(namedArgs: {'date': widget.daySheet.date}), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 18)),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8.0),
            child: FilledButton.tonal(onPressed: _save, style: FilledButton.styleFrom(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))), child: Text('save'.tr())),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(onPressed: _addRow, elevation: 2, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)), icon: const Icon(Icons.add), label: Text('add_row'.tr(), style: const TextStyle(fontWeight: FontWeight.bold))),
      body: SafeArea(
        child: ListView.builder(
          padding: EdgeInsets.fromLTRB(16, 16, 16, bottomInset + bottomSafe + 100),
          itemCount: wrappedRows.isEmpty ? 1 : wrappedRows.length,
          itemBuilder: (context, index) {
            if (wrappedRows.isEmpty) {
              return Padding(padding: const EdgeInsets.symmetric(vertical: 60), child: Center(child: Column(children: [Icon(Icons.edit_road, size: 64, color: Colors.grey.shade300), const SizedBox(height: 16), Text('no_trip_rows_yet'.tr(), style: TextStyle(color: Colors.grey.shade600, fontSize: 16))])));
            }

            final item = wrappedRows[index];
            return _TripRowCard(
              key: item.key,
              index: index,
              row: item.row,
              onDelete: () => setState(() => wrappedRows.removeAt(index)),
              suggestionsCallback: _getEsriSuggestions,
            );
          },
        ),
      ),
    );
  }
}

class _TripRowCard extends StatefulWidget {
  final int index;
  final TripRow row;
  final VoidCallback onDelete;
  final Future<List<String>> Function(String) suggestionsCallback;

  const _TripRowCard({
    super.key,
    required this.index,
    required this.row,
    required this.onDelete,
    required this.suggestionsCallback,
  });

  @override
  State<_TripRowCard> createState() => _TripRowCardState();
}

class _TripRowCardState extends State<_TripRowCard> {
  late final TextEditingController _depPlaceCtrl;
  late final TextEditingController _depTimeCtrl;
  late final TextEditingController _arrPlaceCtrl;
  late final TextEditingController _arrTimeCtrl;
  late final TextEditingController _kmCtrl;

  bool _isLocating = false; // Töltésjelző a GPS gombhoz

  @override
  void initState() {
    super.initState();
    _depPlaceCtrl = TextEditingController(text: widget.row.departurePlace);
    _depTimeCtrl = TextEditingController(text: widget.row.departureTime);
    _arrPlaceCtrl = TextEditingController(text: widget.row.arrivalPlace);
    _arrTimeCtrl = TextEditingController(text: widget.row.arrivalTime);
    _kmCtrl = TextEditingController(text: widget.row.km == 0 ? '' : widget.row.km.toString());
  }

  @override
  void dispose() {
    _depPlaceCtrl.dispose();
    _depTimeCtrl.dispose();
    _arrPlaceCtrl.dispose();
    _arrTimeCtrl.dispose();
    _kmCtrl.dispose();
    super.dispose();
  }

  // --- ÚJ FÜGGVÉNY: Jelenlegi GPS pozíció lekérése és beírása ---
  Future<void> _fillCurrentLocation(TextEditingController ctrl, Function(String) onSave) async {
    setState(() => _isLocating = true);
    try {
      Position? pos;
      try {
        pos = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high, timeLimit: const Duration(seconds: 4));
      } catch (_) {
        pos = await Geolocator.getLastKnownPosition();
      }

      if (pos != null &&
          DateTime.now().difference(pos.timestamp).abs() <= const Duration(seconds: 30) &&
          pos.accuracy > 0 && pos.accuracy <= 50) {
        final addressService = AddressService();
        // A resolveAddress most már a megyéktől megtisztított, gyönyörű címet adja!
        final address = await addressService.resolveAddress(pos);

        if (!mounted) return;
        setState(() {
          ctrl.text = address;
        });
        onSave(address);
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('err_location_permission'.tr()), behavior: SnackBarBehavior.floating),
          );
        }
      }
    } catch (e) {
      debugPrint('Hiba a GPS lekérésben: $e');
    } finally {
      if (mounted) setState(() => _isLocating = false);
    }
  }

  InputDecoration _modernInput(String label, IconData icon, {Widget? suffixIcon}) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return InputDecoration(
      labelText: label,
      prefixIcon: Icon(icon, size: 20, color: Colors.blue.shade700),
      suffixIcon: suffixIcon, // <--- ÚJ: Ide kerül a GPS gomb
      filled: true,
      fillColor: isDark ? const Color(0xFF2C2C2C) : Colors.grey.shade50,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: Theme.of(context).dividerColor, width: 1),
      ),
      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: Colors.blue.shade400, width: 2)),
    );
  }

  Future<void> _pickTime(TextEditingController ctrl, Function(String) onSave) async {
    TimeOfDay init = TimeOfDay.now();
    if (ctrl.text.contains(':')) {
      final p = ctrl.text.split(':');
      init = TimeOfDay(hour: int.parse(p[0]), minute: int.parse(p[1]));
    }
    final picked = await showTimePicker(context: context, initialTime: init, builder: (ctx, child) => MediaQuery(data: MediaQuery.of(ctx).copyWith(alwaysUse24HourFormat: true), child: child!));
    if (picked != null) {
      final formatted = '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
      ctrl.text = formatted;
      onSave(formatted);
    }
  }

  Widget _buildProTypeAhead({required String label, required IconData icon, required TextEditingController controller, required Function(String) onSaved}) {
    // Készítünk egy szép célkereső gombot a mező végére
    final gpsButton = IconButton(
      icon: _isLocating
          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
          : const Icon(Icons.my_location, color: Colors.blue),
      tooltip: 'Jelenlegi helyszín',
      onPressed: _isLocating ? null : () => _fillCurrentLocation(controller, onSaved),
    );

    return TypeAheadField<String>(
      controller: controller,
      debounceDuration: const Duration(milliseconds: 300),
      suggestionsCallback: (pattern) async => await widget.suggestionsCallback(pattern),
      itemBuilder: (context, suggestion) => ListTile(visualDensity: VisualDensity.compact, leading: const Icon(Icons.location_on, color: Colors.blue, size: 18), title: Text(suggestion, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500))),
      onSelected: (suggestion) {
        controller.text = suggestion;
        onSaved(suggestion);
      },
      builder: (context, ctrl, focusNode) => TextField(
          controller: ctrl,
          focusNode: focusNode,
          decoration: _modernInput(label, icon, suffixIcon: gpsButton), // <--- Itt adjuk át a gombot!
          onChanged: onSaved
      ),
      emptyBuilder: (context) => const SizedBox.shrink(),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 20),
      decoration: BoxDecoration(color: Theme.of(context).cardColor, borderRadius: BorderRadius.circular(22), border: Border.all(color: Theme.of(context).dividerColor), boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.02), blurRadius: 10, offset: const Offset(0, 4))]),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Row(children: [Container(padding: const EdgeInsets.all(8), decoration: BoxDecoration(color: Colors.blue.shade50, shape: BoxShape.circle), child: Icon(Icons.route, size: 18, color: Colors.blue.shade700)), const SizedBox(width: 12), Text('trip_number'.tr(namedArgs: {'number': (widget.index + 1).toString()}), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16))]), IconButton(onPressed: widget.onDelete, icon: const Icon(Icons.delete_outline, color: Colors.redAccent), tooltip: 'delete_row_tooltip'.tr())]),
            const Divider(height: 24),
            if (widget.row.gpsGaps > 0)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  context.locale.languageCode == 'hu'
                      ? 'Hiányos GPS-mérés – ellenőrizd a távolságot.'
                      : context.locale.languageCode == 'ro'
                      ? 'Semnal GPS întrerupt – verifică distanța.'
                      : 'GPS gaps detected – check the distance.',
                  style: TextStyle(color: Colors.orange.shade700, fontSize: 12),
                ),
              ),
            _buildProTypeAhead(label: 'departure_place'.tr(), icon: Icons.my_location, controller: _depPlaceCtrl, onSaved: (v) => widget.row.departurePlace = v),
            const SizedBox(height: 12),
            TextField(controller: _depTimeCtrl, decoration: _modernInput('departure_time'.tr(), Icons.access_time), readOnly: true, onTap: () => _pickTime(_depTimeCtrl, (v) => widget.row.departureTime = v)),
            const SizedBox(height: 12),
            _buildProTypeAhead(label: 'arrival_place'.tr(), icon: Icons.location_on, controller: _arrPlaceCtrl, onSaved: (v) => widget.row.arrivalPlace = v),
            const SizedBox(height: 12),
            TextField(controller: _arrTimeCtrl, decoration: _modernInput('arrival_time'.tr(), Icons.access_time_filled), readOnly: true, onTap: () => _pickTime(_arrTimeCtrl, (v) => widget.row.arrivalTime = v)),
            const SizedBox(height: 12),
            TextField(controller: _kmCtrl, decoration: _modernInput('km_label'.tr(), Icons.directions_car), keyboardType: const TextInputType.numberWithOptions(decimal: true), onChanged: (v) => widget.row.km = double.tryParse(v.replaceAll(',', '.')) ?? 0),
          ],
        ),
      ),
    );
  }
}