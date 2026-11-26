import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shererp_flutter/providers/auth_provider.dart';
import 'package:shererp_flutter/screens/fuel_consumption_screen.dart';
import 'package:shererp_flutter/screens/fuel_management_screen.dart';

/// A `/fuel-management` payload shaped like the backend's response.
Map<String, dynamic> payload() {
  final now = DateTime.now();
  final month = '${now.year}-${now.month.toString().padLeft(2, '0')}';
  Map<String, dynamic> entry(
    int id,
    int vehicleId,
    String plate, {
    required num km,
    required num litres,
    bool complete = true,
  }) => {
    'id': id,
    'safari_allocation_id': id,
    'vehicle_id': vehicleId,
    'driver_id': 7,
    'filled_at': '$month-01',
    'litres_filled': 180,
    'litres_filled_end': complete ? 40 : null,
    'extra_litres': 0,
    'start_km': 1000 * id,
    'end_km': complete ? 1000 * id + km : null,
    'km_done': complete ? km : null,
    'litres_consumed': complete ? litres : null,
    'vehicle_average': complete ? km / litres : null,
    'driver_average': complete ? km / litres : null,
    'trip_days': 3,
    'vehicle': {'id': vehicleId, 'plate_no': plate},
    'driver': {'id': 7, 'name': 'Juma Driver'},
    'safari_allocation': {
      'start_date': '$month-01',
      'end_date': '$month-03',
      'lead': {'booking_ref': 'BK-$id', 'group_name': 'Group $id'},
    },
  };

  return {
    'monthly_prices': {month: 3000},
    'target_averages': {month: 6.5},
    'monthly_deductions': {
      '2:$month': [
        {'id': 1, 'amount_deducted': 1000, 'waiver': 0, 'notes': 'Payroll'},
      ],
    },
    'can_manage_prices': true,
    'allocations': [
      {
        'id': 9,
        'allocation_type': 'safari',
        'lead_id': 9,
        'vehicle_id': 3,
        'lead': {'booking_ref': 'BK-9', 'group_name': 'Open safari'},
        'vehicle': {'plate_no': 'T 999 ZZZ'},
        'driver': {'name': 'Juma Driver'},
      },
    ],
    'entries': [
      entry(1, 1, 'T 111 AAA', km: 800, litres: 100), // 8 km/L, Good
      entry(2, 2, 'T 222 BBB', km: 500, litres: 100), // 5 km/L, Deduction
      entry(3, 3, 'T 333 CCC', km: 680, litres: 100), // 6.8 km/L, Warning
      entry(4, 3, 'T 333 CCC', km: 0, litres: 0, complete: false),
    ],
  };
}

Future<void> pumpScreen(
  WidgetTester tester,
  Widget screen, {
  Size size = const Size(800, 1340),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ChangeNotifierProvider(
      create: (_) => AuthProvider(),
      child: MaterialApp(home: Scaffold(body: screen)),
    ),
  );
  await tester.pumpAndSettle();
}

/// Scrolls the page's vertical list (not the chart's horizontal one).
Future<void> scrollTo(WidgetTester tester, Finder finder, double delta) =>
    tester.scrollUntilVisible(
      finder,
      delta,
      scrollable: find
          .byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          )
          .first,
    );

void main() {
  // A tap that misses its target (off-screen or covered) fails the test
  // instead of silently tapping something else.
  WidgetController.hitTestWarningShouldBeFatal = true;

  for (final size in const [Size(800, 1340), Size(390, 844)]) {
    testWidgets('consumption report renders at ${size.width}px', (
      tester,
    ) async {
      await pumpScreen(
        tester,
        FuelConsumptionScreen(loader: () async => payload()),
        size: size,
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Fuel Consumption'), findsOneWidget);
      expect(find.text('Fuel efficiency by vehicle (km/L)'), findsOneWidget);
      await scrollTo(tester, find.text('Good · 1'), 300);
      expect(find.text('Good · 1'), findsOneWidget);
      expect(find.text('Deduction · 1'), findsOneWidget);

      // Status chips narrow the vehicle cards.
      await tester.ensureVisible(find.text('Deduction · 1'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Deduction · 1'));
      await tester.pumpAndSettle();
      final deductionCard = find.textContaining('T 222 BBB ·');
      await scrollTo(tester, deductionCard, 300);
      expect(deductionCard, findsWidgets);
      expect(find.textContaining('T 111 AAA ·'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('fuel management renders at ${size.width}px', (tester) async {
      await pumpScreen(
        tester,
        FuelManagementScreen(loader: () async => payload()),
        size: size,
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Fuel Management'), findsOneWidget);
      final goodTrip = find.text('8 km/L');
      await scrollTo(tester, goodTrip, 300);
      expect(goodTrip, findsOneWidget);

      await tester.ensureVisible(find.text('Incomplete'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Incomplete'));
      await tester.pumpAndSettle();
      final inProgress = find.text('In progress');
      await scrollTo(tester, inProgress, 300);
      expect(inProgress, findsOneWidget);
      expect(find.text('8 km/L'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
