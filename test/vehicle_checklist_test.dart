import 'package:flutter_test/flutter_test.dart';
import 'package:shererp_flutter/models/vehicle_checklist.dart';

void main() {
  ChecklistItem checkedItem() => ChecklistItem(
    id: 10,
    name: 'Tyres',
    checklistId: 2,
    checklistTitle: 'Exterior',
    status: 'OK',
  );

  test(
    'inspection payload contains only the selected lead and vehicle IDs',
    () {
      final payload = VehicleChecklist(
        type: kPreDepartureChecklistType,
        lead: {
          'id': 7,
          'clientCompany': 'Large payload',
          'quotations': List.filled(100, {'notes': 'unused'}),
        },
        vehicle: {'id': 12, 'make': 'Toyota'},
        odometer: '1234',
        items: [checkedItem()],
      ).toJson();

      expect(payload['lead'], {'id': 7});
      expect(payload['vehicle'], {'id': 12});
    },
  );

  test('lease inspection payload uses the lease allocation ID', () {
    final payload = VehicleChecklist(
      type: kPostDepartureChecklistType,
      lead: {
        'id': 'lease:19',
        'leaseAllocationId': 19,
        'vehicles': List.filled(50, {'id': 12}),
      },
      vehicle: {'id': 12},
      odometer: '1500',
      items: [checkedItem()],
    ).toJson();

    expect(payload['leaseAllocationId'], 19);
    expect(payload['lead'], {'id': null});
    expect(payload['vehicle'], {'id': 12});
  });
}
