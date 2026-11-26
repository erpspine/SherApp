// Trip helpers for Fuel Management, ported from the web client's
// `shererp/src/utils/fuelTrip.js` and `pages/FuelManagement.jsx`.

import 'fuel_report.dart';

/// Benchmark used to colour a trip's average (km/L).
const double kFuelBenchmark = 7;

/// Below this average a trip is flagged red.
const double kFuelCriticalAverage = 6.5;

enum FuelAverageBand { none, critical, warning, good }

/// Red below 6.5 km/L, yellow from 6.5 to below 7, green at 7 or above.
FuelAverageBand fuelAverageBand(dynamic average) {
  final value = toNum(average);
  if (value == null) return FuelAverageBand.none;
  if (value < kFuelCriticalAverage) return FuelAverageBand.critical;
  if (value < kFuelBenchmark) return FuelAverageBand.warning;
  return FuelAverageBand.good;
}

bool _isLongTerm(Map<String, dynamic> allocation) =>
    allocation['allocation_type'] == 'long_term';

/// Unique key of one vehicle allocation, e.g. `safari:12` / `long_term:4`.
String fuelAllocationKey(Map<String, dynamic> allocation) =>
    '${allocation['allocation_type'] ?? 'safari'}:${allocation['id']}';

/// Safaris with several vehicles share one group (the lead); every lease
/// allocation is its own group.
String fuelAllocationGroupKey(Map<String, dynamic> allocation) {
  if (_isLongTerm(allocation)) return fuelAllocationKey(allocation);
  final lead = allocation['lead'];
  final leadId =
      allocation['lead_id'] ??
      (lead is Map ? lead['id'] : null) ??
      allocation['id'];
  return 'safari:$leadId';
}

/// The allocation key a fuel entry belongs to.
String fuelEntryKey(Map<String, dynamic> entry) =>
    entry['lease_allocation_id'] != null
    ? 'long_term:${entry['lease_allocation_id']}'
    : 'safari:${entry['safari_allocation_id']}';

bool _captured(dynamic value) =>
    value != null && !(value is String && value.isEmpty);

/// Beginning readings for a new trip: the end KM and end litres of the
/// vehicle's highest-odometer completed trip, ignoring the trip itself.
/// Odometer order decides the sequence, regardless of trip or refill dates.
Map<String, dynamic> previousTripDefaults(
  List<Map<String, dynamic>> entries,
  Map<String, dynamic>? allocation,
) {
  if (allocation == null) return const {};
  final candidates = entries.where((entry) {
    final sameAllocation =
        _captured(allocation['id']) &&
        (_isLongTerm(allocation)
            ? '${entry['lease_allocation_id']}' == '${allocation['id']}'
            : '${entry['safari_allocation_id']}' == '${allocation['id']}');
    return !sameAllocation &&
        '${entry['vehicle_id']}' == '${allocation['vehicle_id']}' &&
        isFuelTripComplete(entry);
  }).toList();
  if (candidates.isEmpty) return const {};
  candidates.sort((a, b) {
    final byKm = (toNum(b['end_km']) ?? 0).compareTo(toNum(a['end_km']) ?? 0);
    return byKm != 0
        ? byKm
        : (toNum(b['id']) ?? 0).compareTo(toNum(a['id']) ?? 0);
  });
  final previous = candidates.first;
  return {
    'start_km': previous['end_km'],
    'litres_filled': previous['litres_filled_end'],
  };
}

/// Display name of the safari/lease a fuel entry or allocation belongs to.
String fuelTripTitle(Map<String, dynamic> entry) {
  final lease = entry['lease_allocation'];
  final safari = entry['safari_allocation'];
  if (entry['lease_allocation_id'] != null) {
    final contract = lease is Map ? lease['lease_contract'] : null;
    return ((lease is Map ? lease['group_name'] : null) ??
            (contract is Map
                ? (contract['group_name'] ?? contract['client_name'])
                : null) ??
            'Long-term lease')
        .toString();
  }
  final lead = safari is Map ? safari['lead'] : null;
  return ((lead is Map ? lead['group_name'] : null) ?? 'Safari').toString();
}

/// Secondary line: `Long term #4 · Client` or `#12 · BOOKING-REF`.
String fuelTripSubtitle(Map<String, dynamic> entry) {
  if (entry['lease_allocation_id'] != null) {
    final lease = entry['lease_allocation'];
    final contract = lease is Map ? lease['lease_contract'] : null;
    final client = contract is Map ? contract['client_name'] : null;
    return 'Long term #${entry['lease_allocation_id']}'
        '${client != null ? ' · $client' : ''}';
  }
  final safari = entry['safari_allocation'];
  final lead = safari is Map ? safari['lead'] : null;
  return [
    if (entry['safari_allocation_id'] != null)
      '#${entry['safari_allocation_id']}',
    (lead is Map ? lead['booking_ref'] : null) ?? 'No booking reference',
  ].join(' · ');
}

/// Label used in the safari picker, as on the web form.
String fuelAllocationGroupLabel(
  Map<String, dynamic> allocation,
  int vehicleCount,
) {
  if (_isLongTerm(allocation)) {
    final contract = allocation['lease_contract'];
    final name =
        allocation['group_name'] ??
        (contract is Map
            ? (contract['group_name'] ?? contract['client_name'])
            : null) ??
        'Lease';
    return 'Long term #${allocation['id']} · $name';
  }
  final lead = allocation['lead'];
  final group = (lead is Map ? lead['group_name'] : null) ?? 'Safari';
  final ref =
      (lead is Map ? lead['booking_ref'] : null) ?? 'No booking reference';
  return 'Safari · $group · $ref'
      '${vehicleCount > 1 ? ' · $vehicleCount vehicles' : ''}';
}
