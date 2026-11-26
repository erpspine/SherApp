// Fuel consumption report maths, ported from the web client's
// `shererp/src/utils/fuelReport.js` and `fuelTrip.js`. Keep the two in sync:
// both clients must show the same totals, statuses and deductions as the
// backend PDF export (`FuelManagementController::exportPdf`).

/// Expected fuel economy (km/L) used for "expected litres".
const double kFuelReportAverage = 7;

/// Target average used only when no per-month target map is supplied.
const double kFuelReportDefaultTarget = 6.5;

bool _captured(dynamic value) =>
    value != null && !(value is String && value.isEmpty);

/// A trip only counts once both its end odometer and closing fill are in.
bool isFuelTripComplete(Map<String, dynamic>? entry) =>
    entry != null &&
    _captured(entry['end_km']) &&
    _captured(entry['litres_filled_end']);

double? toNum(dynamic value) {
  if (value == null) return null;
  if (value is num) return value.toDouble();
  final parsed = double.tryParse(value.toString());
  return parsed != null && parsed.isFinite ? parsed : null;
}

double roundTo2(double n) => ((n + 2.220446049250313e-16) * 100).round() / 100;

/// `filled_at` as `YYYY-MM-DD`, or an empty string.
String fuelEntryDate(Map<String, dynamic> entry) {
  final raw = (entry['filled_at'] ?? '').toString();
  return raw.length >= 10 ? raw.substring(0, 10) : raw;
}

class FuelReportRow {
  FuelReportRow({
    required this.key,
    required this.vehicleId,
    required this.month,
    required this.vehicle,
    required this.driver,
    required this.trips,
    required this.scoredTrips,
    required this.pendingTrips,
    required this.totalDays,
    required this.averageKmPerTrip,
    required this.price,
    required this.litres,
    required this.km,
    required this.average,
    required this.expected,
    required this.excess,
    required this.status,
    required this.deductionAmount,
  });

  /// `"<vehicleId>:<YYYY-MM>"`, matching the backend's deduction keys.
  final String key;
  final String vehicleId;
  final String month;
  final String vehicle;
  final String driver;
  final int trips;
  final int scoredTrips;
  final int pendingTrips;

  /// Null when any trip in the group has no valid trip length.
  final double? totalDays;

  /// Daily average KM (total KM ÷ total days).
  final double? averageKmPerTrip;
  final double? price;
  final double? litres;
  final double? km;
  final double? average;
  final double? expected;
  final double? excess;

  /// `Good`, `Warning`, `Deduction`, `Pending` or `Target not set`.
  final String status;

  /// Null when the month has no target or (for deductions) no price.
  final double? deductionAmount;
}

class _Group {
  _Group(this.key, this.vehicleId, this.month, this.vehicle);
  final String key;
  final String vehicleId;
  final String month;
  final String vehicle;
  final drivers = <String>{};
  int trips = 0;
  int scoredTrips = 0;
  int pendingTrips = 0;
  double litres = 0;
  double km = 0;
  double totalDays = 0;
  bool missingDays = false;
}

/// Groups complete trips by vehicle and month within the inclusive
/// [from]..[to] range (`YYYY-MM-DD`; empty means unbounded).
///
/// When [monthlyTargets] is null the legacy default target of 6.5 km/L
/// applies; when a map is given, months without an entry are "Target not set".
List<FuelReportRow> buildFuelReport(
  List<Map<String, dynamic>> entries,
  String from,
  String to, {
  double average = kFuelReportAverage,
  Map<String, double> monthlyPrices = const {},
  Map<String, double>? monthlyTargets,
}) {
  final groups = <String, _Group>{};
  for (final entry in entries) {
    if (!isFuelTripComplete(entry)) continue;
    final date = fuelEntryDate(entry);
    if (date.isEmpty ||
        (from.isNotEmpty && date.compareTo(from) < 0) ||
        (to.isNotEmpty && date.compareTo(to) > 0)) {
      continue;
    }
    final month = date.length >= 7 ? date.substring(0, 7) : date;
    final vehicleId = '${entry['vehicle_id']}';
    final key = '$vehicleId:$month';
    final vehicle = entry['vehicle'];
    final group = groups.putIfAbsent(
      key,
      () => _Group(
        key,
        vehicleId,
        month,
        (vehicle is Map ? vehicle['plate_no'] : null)?.toString() ??
            'Unknown vehicle',
      ),
    );
    final driver = entry['driver'];
    group.drivers.add(
      (driver is Map ? driver['name'] : null)?.toString() ?? 'Unassigned',
    );
    group.trips++;

    final days = toNum(entry['trip_days']);
    if (days == null || days <= 0) {
      group.missingDays = true;
    } else {
      group.totalDays += days;
    }

    final consumed = toNum(entry['litres_consumed']);
    final kmDone = toNum(entry['km_done']);
    final eligible =
        entry['vehicle_average'] != null &&
        consumed != null &&
        consumed > 0 &&
        kmDone != null;
    if (!eligible) {
      group.pendingTrips++;
      continue;
    }
    group.scoredTrips++;
    group.litres += consumed;
    group.km += kmDone;
  }

  final rows = groups.values.map((g) {
    final scored = g.scoredTrips > 0;
    final expected = scored ? g.km / average : null;
    final excess = scored ? roundTo2(_max0(g.litres - expected!)) : null;
    final actual = g.litres > 0 ? g.km / g.litres : null;
    final double? target = monthlyTargets == null
        ? kFuelReportDefaultTarget
        : monthlyTargets[g.month];
    final status = actual == null
        ? 'Pending'
        : target == null
        ? 'Target not set'
        : actual < target
        ? 'Deduction'
        : actual < kFuelReportAverage
        ? 'Warning'
        : 'Good';
    final price = monthlyPrices[g.month];
    final double? deduction = status == 'Target not set'
        ? null
        : status == 'Deduction'
        ? (price == null ? null : roundTo2(excess! * price))
        : 0;
    return FuelReportRow(
      key: g.key,
      vehicleId: g.vehicleId,
      month: g.month,
      vehicle: g.vehicle,
      driver: g.drivers.join(', '),
      trips: g.trips,
      scoredTrips: g.scoredTrips,
      pendingTrips: g.pendingTrips,
      totalDays: g.missingDays ? null : g.totalDays,
      averageKmPerTrip: !g.missingDays && g.totalDays > 0 && scored
          ? roundTo2(g.km / g.totalDays)
          : null,
      price: price,
      litres: scored ? roundTo2(g.litres) : null,
      km: scored ? g.km : null,
      average: actual == null ? null : roundTo2(actual),
      expected: expected == null ? null : roundTo2(expected),
      excess: excess,
      status: status,
      deductionAmount: deduction,
    );
  }).toList();

  rows.sort((a, b) {
    final byVehicle = a.vehicle.compareTo(b.vehicle);
    return byVehicle != 0 ? byVehicle : a.month.compareTo(b.month);
  });
  return rows;
}

double _max0(double v) => v < 0 ? 0 : v;

/// One saved settlement against a vehicle-month deduction.
class FuelDeductionRecord {
  const FuelDeductionRecord({
    required this.id,
    required this.amountDeducted,
    required this.waiver,
    required this.notes,
  });

  factory FuelDeductionRecord.fromJson(Map<String, dynamic> json) =>
      FuelDeductionRecord(
        id: (toNum(json['id']) ?? 0).toInt(),
        amountDeducted: toNum(json['amount_deducted']) ?? 0,
        waiver: toNum(json['waiver']) ?? 0,
        notes: (json['notes'] ?? '').toString(),
      );

  final int id;
  final double amountDeducted;
  final double waiver;
  final String notes;
}

/// Parses the API's `monthly_deductions` map (`"vehicleId:month"` → records).
/// Legacy rows stored a single record object instead of a list.
Map<String, List<FuelDeductionRecord>> parseFuelDeductions(dynamic raw) {
  final result = <String, List<FuelDeductionRecord>>{};
  if (raw is! Map) return result;
  raw.forEach((key, value) {
    final list = value is List
        ? value
        : (value is Map && value['total_deduction'] != null ? [value] : []);
    result[key.toString()] = list
        .whereType<Map>()
        .map((e) => FuelDeductionRecord.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  });
  return result;
}

/// Parses `monthly_prices` / `target_averages`. PHP encodes an empty map as
/// `[]`, so a list is treated as "nothing saved".
Map<String, double> parseMonthMap(dynamic raw) {
  final result = <String, double>{};
  if (raw is! Map) return result;
  raw.forEach((key, value) {
    final n = toNum(value);
    if (n != null) result[key.toString()] = n;
  });
  return result;
}

/// Remaining amount after all settlements, never below zero.
double? fuelDeductionBalance(
  double? deduction,
  List<FuelDeductionRecord> records,
) {
  if (deduction == null) return null;
  final settled = records.fold<double>(
    0,
    (sum, r) => sum + r.amountDeducted + r.waiver,
  );
  return _max0(deduction - settled);
}
