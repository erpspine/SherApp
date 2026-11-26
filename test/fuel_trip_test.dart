// Mirrors `shererp/tests/fuelTrip.test.mjs`.
import 'package:flutter_test/flutter_test.dart';
import 'package:shererp_flutter/utils/fuel_report.dart';
import 'package:shererp_flutter/utils/fuel_trip.dart';

Map<String, dynamic> trip([Map<String, dynamic> extra = const {}]) => {
  'id': 1,
  'vehicle_id': 1,
  'filled_at': '2026-09-01',
  'end_km': 1500,
  'litres_filled_end': 80,
  ...extra,
};

void main() {
  test('defaults use the latest completed trip for the vehicle, any date', () {
    final entries = [
      trip(),
      trip({'id': 2, 'vehicle_id': 2, 'end_km': 9000}),
      trip({'id': 3, 'end_km': 2000, 'litres_filled_end': 60}),
      trip({'id': 4, 'end_km': 3000, 'litres_filled_end': null}),
      trip({'id': 5, 'filled_at': '2026-10-01', 'end_km': 4000}),
    ];
    expect(
      previousTripDefaults(entries, {
        'vehicle_id': 1,
        'start_date': '2026-09-10',
      }),
      {'start_km': 4000, 'litres_filled': 80},
    );
    expect(previousTripDefaults(entries, {'vehicle_id': 3}), isEmpty);
  });

  test('zero end fuel is captured, missing end readings are incomplete', () {
    expect(isFuelTripComplete(trip({'litres_filled_end': 0})), isTrue);
    for (final value in [null, '']) {
      expect(isFuelTripComplete(trip({'end_km': value})), isFalse);
      expect(isFuelTripComplete(trip({'litres_filled_end': value})), isFalse);
    }
  });

  test('trip dates never exclude the latest vehicle readings', () {
    final lastin = trip({
      'id': 26,
      'vehicle_id': 3,
      'lease_allocation_id': 438,
      'filled_at': '2026-09-16',
      'end_km': 16106,
      'litres_filled_end': '142.27',
    });
    final laterTrip = trip({
      'vehicle_id': 3,
      'lease_allocation_id': 700,
      'end_km': 18000,
    });
    expect(
      previousTripDefaults(
        [lastin, laterTrip],
        {
          'id': 624,
          'allocation_type': 'long_term',
          'vehicle_id': 3,
          'start_date': '2026-09-04',
        },
      ),
      {'start_km': 18000, 'litres_filled': 80},
    );
  });

  test('a trip cannot supply its own beginning readings', () {
    expect(
      previousTripDefaults(
        [
          trip({'lease_allocation_id': 438}),
        ],
        {'id': 438, 'allocation_type': 'long_term', 'vehicle_id': 1},
      ),
      isEmpty,
    );
  });

  test('keys group multi-vehicle safaris by lead, leases individually', () {
    final safari = {'id': 9, 'allocation_type': 'safari', 'lead_id': 3};
    final lease = {'id': 4, 'allocation_type': 'long_term'};
    expect(fuelAllocationKey(safari), 'safari:9');
    expect(fuelAllocationGroupKey(safari), 'safari:3');
    expect(fuelAllocationGroupKey(lease), 'long_term:4');
    expect(fuelEntryKey({'safari_allocation_id': 9}), 'safari:9');
    expect(fuelEntryKey({'lease_allocation_id': 4}), 'long_term:4');
  });

  test('average bands follow the 6.5 / 7 km/L benchmark', () {
    expect(fuelAverageBand(null), FuelAverageBand.none);
    expect(fuelAverageBand(6.49), FuelAverageBand.critical);
    expect(fuelAverageBand('6.5'), FuelAverageBand.warning);
    expect(fuelAverageBand(6.99), FuelAverageBand.warning);
    expect(fuelAverageBand(7), FuelAverageBand.good);
  });
}
