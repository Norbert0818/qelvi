class TripRow {
  String departurePlace;
  String departureTime;
  String arrivalPlace;
  String arrivalTime;
  double km;

  // Optional GPS metadata. Old and manually created rows remain compatible.
  String? trackingId;
  String? gpsStart;
  String? gpsEnd;
  double? gpsStartAccuracy;
  double? gpsEndAccuracy;
  int gpsGaps;
  bool startAddressPending;
  bool endAddressPending;

  TripRow({
    required this.departurePlace,
    required this.departureTime,
    required this.arrivalPlace,
    required this.arrivalTime,
    required this.km,
    this.trackingId,
    this.gpsStart,
    this.gpsEnd,
    this.gpsStartAccuracy,
    this.gpsEndAccuracy,
    this.gpsGaps = 0,
    this.startAddressPending = false,
    this.endAddressPending = false,
  });

  Map<String, dynamic> toJson() => {
    'departurePlace': departurePlace,
    'departureTime': departureTime,
    'arrivalPlace': arrivalPlace,
    'arrivalTime': arrivalTime,
    'km': km,
    if (trackingId != null) 'trackingId': trackingId,
    if (gpsStart != null) 'gpsStart': gpsStart,
    if (gpsEnd != null) 'gpsEnd': gpsEnd,
    if (gpsStartAccuracy != null) 'gpsStartAccuracy': gpsStartAccuracy,
    if (gpsEndAccuracy != null) 'gpsEndAccuracy': gpsEndAccuracy,
    if (gpsGaps > 0) 'gpsGaps': gpsGaps,
    if (startAddressPending) 'startAddressPending': true,
    if (endAddressPending) 'endAddressPending': true,
  };

  factory TripRow.fromJson(Map<String, dynamic> json) => TripRow(
    departurePlace: json['departurePlace'] ?? '',
    departureTime: json['departureTime'] ?? '',
    arrivalPlace: json['arrivalPlace'] ?? '',
    arrivalTime: json['arrivalTime'] ?? '',
    km: (json['km'] as num?)?.toDouble() ?? 0,
    trackingId: json['trackingId'] as String?,
    gpsStart: json['gpsStart'] as String?,
    gpsEnd: json['gpsEnd'] as String?,
    gpsStartAccuracy: (json['gpsStartAccuracy'] as num?)?.toDouble(),
    gpsEndAccuracy: (json['gpsEndAccuracy'] as num?)?.toDouble(),
    gpsGaps: (json['gpsGaps'] as num?)?.toInt() ?? 0,
    startAddressPending: json['startAddressPending'] == true,
    endAddressPending: json['endAddressPending'] == true,
  );
}
