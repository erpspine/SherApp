// Mirrors `shererp/tests/fuelReport.test.mjs` so the mobile and web reports
// stay numerically identical.
import 'package:flutter_test/flutter_test.dart';
import 'package:shererp_flutter/utils/fuel_report.dart';

Map<String, dynamic> entry([Map<String, dynamic> extra = const {}]) => {
  'vehicle_id': 1,
  'driver_id': 1,
  'end_km': 1500,
  'litres_filled_end': 100,
  'filled_at': '2026-09-01',
  'vehicle': {'plate_no': 'A'},
  'driver': {'name': 'Driver'},
  'km_done': 500,
  'litres_consumed': 150,
  'vehicle_average': 3.33,
  ...extra,
};

List<FuelReportRow> report(
  List<Map<String, dynamic>> entries, {
  Map<String, double> prices = const {'2026-09': 3000},
}) =>
    buildFuelReport(entries, '2026-09-01', '2026-09-30', monthlyPrices: prices);

void main() {
  test('inclusive dates aggregate total per vehicle', () {
    final rows = report([
      entry(),
      entry({
        'filled_at': '2026-09-30',
        'km_done': 1000,
        'litres_consumed': 100,
        'vehicle_average': 10,
      }),
      entry({'driver_id': 2}),
      entry({'filled_at': '2026-10-01'}),
    ]);
    expect(rows, hasLength(1));
    final row = rows.single;
    expect(row.trips, 3);
    expect(row.scoredTrips, 3);
    expect(row.litres, 400);
    expect(row.km, 2000);
    expect(row.expected, 285.71);
    expect(row.excess, 114.29);
    expect(row.deductionAmount, 342870);
    expect(row.average, 5);
    expect(row.status, 'Deduction');
  });

  test('status uses actual average with exact boundaries', () {
    for (final (average, status) in [
      (6.4, 'Deduction'),
      (6.499, 'Deduction'),
      (6.5, 'Warning'),
      (6.9, 'Warning'),
      (6.999, 'Warning'),
      (7.0, 'Good'),
      (8.0, 'Good'),
    ]) {
      final row = report([
        entry({'km_done': average * 1000, 'litres_consumed': 1000}),
      ]).single;
      expect(row.status, status, reason: 'average $average');
    }
  });

  test('monthly prices apply independently; missing prices stay unset', () {
    final rows = buildFuelReport(
      [
        entry(),
        entry({'filled_at': '2026-10-01'}),
      ],
      '',
      '',
      monthlyPrices: {'2026-09': 100, '2026-10': 200},
    );
    expect(rows, hasLength(2));
    expect(rows[1].deductionAmount, rows[0].deductionAmount! * 2);
    expect(report([entry()], prices: {}).single.deductionAmount, isNull);
    expect(report([entry()], prices: {'2026-09': 0}).single.deductionAmount, 0);
  });

  test('pending records do not distort calculated averages', () {
    final row = report([
      entry(),
      entry({'vehicle_average': null, 'km_done': null, 'end_km': null}),
    ]).single;
    expect(row.trips, 1);
    expect(row.scoredTrips, 1);
    expect(row.pendingTrips, 0);
    expect(row.average, 3.33);
    expect(
      report([
        entry({'end_km': null}),
      ]),
      isEmpty,
    );
    expect(
      report([
        entry({'litres_filled_end': null}),
      ]),
      isEmpty,
    );
  });

  test('trip days include every trip; daily distance is KM / days', () {
    final row = report([
      entry({'trip_days': 8}),
      entry({'trip_days': 1, 'km_done': 400}),
      entry({
        'trip_days': 2,
        'vehicle_average': null,
        'km_done': null,
        'end_km': null,
      }),
    ]).single;
    expect(row.totalDays, 9);
    expect(row.averageKmPerTrip, 100);
  });

  test('missing trip dates do not produce a partial day total', () {
    final row = report([
      entry({'trip_days': 8}),
      entry(),
    ]).single;
    expect(row.totalDays, isNull);
    expect(row.averageKmPerTrip, isNull);
    expect(
      report([
        entry({'trip_days': 0}),
      ]).single.averageKmPerTrip,
      isNull,
    );
  });

  test('a month without a saved target is "Target not set"', () {
    final row = buildFuelReport(
      [entry()],
      '',
      '',
      monthlyPrices: {'2026-09': 3000},
      monthlyTargets: {'2026-10': 6.5},
    ).single;
    expect(row.status, 'Target not set');
    expect(row.deductionAmount, isNull);
  });

  test('API maps tolerate PHP empty arrays and legacy deduction rows', () {
    expect(parseMonthMap(<dynamic>[]), isEmpty);
    expect(parseMonthMap({'2026-09': '3000.00'}), {'2026-09': 3000.0});

    final deductions = parseFuelDeductions({
      '1:2026-09': [
        {'id': 1, 'amount_deducted': 100, 'waiver': 50, 'notes': 'a'},
        {'id': 2, 'amount_deducted': '25.5', 'waiver': 0, 'notes': ''},
      ],
      '2:2026-09': {'id': 1, 'total_deduction': 10, 'amount_deducted': 4},
    });
    expect(deductions['1:2026-09'], hasLength(2));
    expect(deductions['2:2026-09']!.single.amountDeducted, 4);
    expect(fuelDeductionBalance(500, deductions['1:2026-09']!), 324.5);
    expect(fuelDeductionBalance(100, deductions['1:2026-09']!), 0);
    expect(fuelDeductionBalance(null, const []), isNull);
  });
}
