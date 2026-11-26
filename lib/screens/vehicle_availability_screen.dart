import 'package:flutter/material.dart';
import '../services/api_service.dart';

class VehicleAvailabilityScreen extends StatefulWidget {
  const VehicleAvailabilityScreen({super.key});

  @override
  State<VehicleAvailabilityScreen> createState() =>
      _VehicleAvailabilityScreenState();
}

class _VehicleAvailabilityScreenState extends State<VehicleAvailabilityScreen> {
  bool _loading = true;
  String _error = '';

  List<Map<String, dynamic>> _vehicles = <Map<String, dynamic>>[];
  Map<String, List<Map<String, dynamic>>> _calendarBookings =
      <String, List<Map<String, dynamic>>>{};

  int _calendarMonth = DateTime.now().month;
  int _calendarYear = DateTime.now().year;
  String _selectedDateKey = '';

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _calendarMonth = now.month;
    _calendarYear = now.year;
    _selectedDateKey = _toDateKey(now);
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = '';
    });

    try {
      final vehiclesRaw = await ApiService.fetchList(
        '/vehicles',
      ).catchError((_) => <dynamic>[]);
      final leadsRaw = await ApiService.fetchList(
        '/leads',
      ).catchError((_) => <dynamic>[]);
      final allocationsRaw = await ApiService.fetchList(
        '/safari-allocations',
      ).catchError((_) => <dynamic>[]);

      final vehicles = vehiclesRaw
          .whereType<Map>()
          .map((raw) => Map<String, dynamic>.from(raw))
          .toList();

      vehicles.sort((a, b) {
        final left = (a['registration_no'] ?? a['plate_no'] ?? '')
            .toString()
            .toLowerCase();
        final right = (b['registration_no'] ?? b['plate_no'] ?? '')
            .toString()
            .toLowerCase();
        return left.compareTo(right);
      });

      final calendarBookings = _buildCalendarBookings(
        allocationsRaw,
        vehicles,
        leadsRaw,
      );

      if (!mounted) return;
      setState(() {
        _vehicles = vehicles;
        _calendarBookings = calendarBookings;

        final hasSelection =
            _selectedDateKey.isNotEmpty &&
            _selectedDateKey.startsWith(
              '${_calendarYear.toString().padLeft(4, '0')}-${_calendarMonth.toString().padLeft(2, '0')}-',
            );
        if (!hasSelection) {
          _selectedDateKey =
              _firstDateInCurrentMonthWithBookings() ?? _selectedDateKey;
        }

        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  Map<String, List<Map<String, dynamic>>> _buildCalendarBookings(
    List<dynamic> allocations,
    List<Map<String, dynamic>> vehicles,
    List<dynamic> leads,
  ) {
    final byDate = <String, List<Map<String, dynamic>>>{};

    final vehicleById = <String, Map<String, dynamic>>{
      for (final vehicle in vehicles) (vehicle['id'] ?? '').toString(): vehicle,
    };

    final leadById = <String, Map>{
      for (final item in leads)
        if (item is Map) (item['id'] ?? '').toString(): item,
    };

    for (final raw in allocations) {
      if (raw is! Map) continue;

      final leadId = (raw['lead_id'] ?? raw['leadId'] ?? '').toString();
      final lead = (raw['lead'] is Map) ? raw['lead'] as Map : leadById[leadId];
      if (lead == null) continue;

      final start = DateTime.tryParse(
        (lead['start_date'] ?? lead['startDate'] ?? '').toString(),
      );
      final end = DateTime.tryParse(
        (lead['end_date'] ?? lead['endDate'] ?? '').toString(),
      );
      if (start == null || end == null) continue;

      final vehicleId = (raw['vehicle_id'] ?? raw['vehicleId'] ?? '')
          .toString();
      final nestedVehicle = raw['vehicle'];
      final vehicle = nestedVehicle is Map
          ? Map<String, dynamic>.from(nestedVehicle)
          : vehicleById[vehicleId];
      if (vehicle == null) continue;

      final nestedDriver = raw['driver'];
      final driverName = nestedDriver is Map
          ? (nestedDriver['name'] ?? 'Unknown').toString()
          : 'Unknown';

      for (
        DateTime day = DateTime(start.year, start.month, start.day);
        !day.isAfter(DateTime(end.year, end.month, end.day));
        day = day.add(const Duration(days: 1))
      ) {
        final key = _toDateKey(day);
        final list = byDate.putIfAbsent(key, () => <Map<String, dynamic>>[]);
        list.add({
          'vehicleId': vehicle['id']?.toString() ?? '',
          'registrationNo':
              vehicle['registration_no'] ??
              vehicle['registrationNo'] ??
              vehicle['plate_no'] ??
              vehicle['plateNo'] ??
              'Unknown',
          'vehicleMake':
              vehicle['make'] ??
              vehicle['vehicle_make'] ??
              vehicle['brand'] ??
              '',
          'vehicleModel': vehicle['model'] ?? vehicle['vehicle_model'] ?? '',
          'status': raw['status'] ?? 'Assigned',
          'bookingRef': lead['booking_ref'] ?? lead['bookingRef'] ?? '-',
          'driverName': driverName,
          'routeParks':
              lead['route'] ??
              lead['route_parks'] ??
              lead['routeParks'] ??
              lead['destination'] ??
              '',
        });
      }
    }

    return byDate;
  }

  void _previousMonth() {
    setState(() {
      if (_calendarMonth == 1) {
        _calendarMonth = 12;
        _calendarYear -= 1;
      } else {
        _calendarMonth -= 1;
      }
      _selectedDateKey =
          _firstDateInCurrentMonthWithBookings() ??
          _toDateKey(DateTime(_calendarYear, _calendarMonth, 1));
    });
  }

  void _nextMonth() {
    setState(() {
      if (_calendarMonth == 12) {
        _calendarMonth = 1;
        _calendarYear += 1;
      } else {
        _calendarMonth += 1;
      }
      _selectedDateKey =
          _firstDateInCurrentMonthWithBookings() ??
          _toDateKey(DateTime(_calendarYear, _calendarMonth, 1));
    });
  }

  List<int?> _calendarDays(int year, int month) {
    final firstDay = DateTime(year, month, 1);
    final lastDay = DateTime(year, month + 1, 0);
    final days = <int?>[];

    for (int i = 0; i < firstDay.weekday % 7; i++) {
      days.add(null);
    }
    for (int i = 1; i <= lastDay.day; i++) {
      days.add(i);
    }
    return days;
  }

  String _toDateKey(DateTime value) {
    return '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
  }

  String? _firstDateInCurrentMonthWithBookings() {
    final prefix =
        '${_calendarYear.toString().padLeft(4, '0')}-${_calendarMonth.toString().padLeft(2, '0')}-';
    final dates =
        _calendarBookings.keys.where((key) => key.startsWith(prefix)).toList()
          ..sort();
    if (dates.isEmpty) return null;
    return dates.first;
  }

  String _monthLabel(int year, int month) => '${_monthLong(month)} $year';

  String _monthLong(int month) {
    const names = [
      'January',
      'February',
      'March',
      'April',
      'May',
      'June',
      'July',
      'August',
      'September',
      'October',
      'November',
      'December',
    ];
    return names[(month - 1).clamp(0, 11)];
  }

  String _formatDisplayDate(String dateKey) {
    final dt = DateTime.tryParse(dateKey);
    if (dt == null) return dateKey;
    return '${_monthLong(dt.month)} ${dt.day}, ${dt.year}';
  }

  Color _statusDotColor(String status) {
    switch (status.toLowerCase()) {
      case 'confirmed':
        return const Color(0xFF34D399);
      case 'completed':
        return const Color(0xFF818CF8);
      case 'cancelled':
      case 'canceled':
        return const Color(0xFFFB7185);
      default:
        return const Color(0xFF60A5FA);
    }
  }

  ({Color bg, Color border, Color text}) _statusBadgeColors(String status) {
    switch (status.toLowerCase()) {
      case 'confirmed':
        return (
          bg: const Color(0xFFECFDF5),
          border: const Color(0xFF6EE7B7),
          text: const Color(0xFF065F46),
        );
      case 'completed':
        return (
          bg: const Color(0xFFEDE9FE),
          border: const Color(0xFFC4B5FD),
          text: const Color(0xFF4C1D95),
        );
      case 'cancelled':
      case 'canceled':
        return (
          bg: const Color(0xFFFFF1F2),
          border: const Color(0xFFFDA4AF),
          text: const Color(0xFF9F1239),
        );
      default:
        return (
          bg: const Color(0xFFEFF6FF),
          border: const Color(0xFF93C5FD),
          text: const Color(0xFF1E40AF),
        );
    }
  }

  Widget _bookedVehicleCard(Map<String, dynamic> booking) {
    final status = (booking['status'] ?? 'Assigned').toString();
    final badge = _statusBadgeColors(status);
    final reg = (booking['registrationNo'] ?? 'Unknown').toString();
    final make = (booking['vehicleMake'] ?? '').toString();
    final model = (booking['vehicleModel'] ?? '').toString();
    final bookingRef = (booking['bookingRef'] ?? '-').toString();
    final driver = (booking['driverName'] ?? 'Unknown').toString();
    final route = (booking['routeParks'] ?? '').toString();
    final vehicleLabel = [make, model].where((s) => s.isNotEmpty).join(' ');

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE5E8EE)),
        color: const Color(0xFFFCFDFF),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.directions_car_outlined, size: 16),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  reg,
                  style: const TextStyle(
                    color: Color(0xFF0F1F3D),
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: badge.bg,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: badge.border),
                ),
                child: Text(
                  status,
                  style: TextStyle(
                    color: badge.text,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (vehicleLabel.isNotEmpty)
            Text(
              vehicleLabel,
              style: const TextStyle(
                color: Color(0xFF667085),
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          const SizedBox(height: 4),
          Text(
            'Booking: $bookingRef',
            style: const TextStyle(
              color: Color(0xFF334155),
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            'Driver: $driver',
            style: const TextStyle(
              color: Color(0xFF667085),
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
          if (route.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              'Route: $route',
              style: const TextStyle(
                color: Color(0xFF667085),
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _freeVehicleChip(Map<String, dynamic> vehicle) {
    final reg =
        (vehicle['registration_no'] ??
                vehicle['registrationNo'] ??
                vehicle['plate_no'] ??
                '-')
            .toString();
    final make = (vehicle['make'] ?? '').toString();
    final model = (vehicle['model'] ?? '').toString();
    final label = [
      reg,
      make,
      model,
    ].where((part) => part.trim().isNotEmpty).join('  ').trim();

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFFECFDF3),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: const Color(0xFF86EFAC)),
      ),
      child: Text(
        label.isEmpty ? 'Vehicle' : label,
        style: const TextStyle(
          color: Color(0xFF166534),
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final days = _calendarDays(_calendarYear, _calendarMonth);
    final selectedBookings =
        _calendarBookings[_selectedDateKey] ?? <Map<String, dynamic>>[];

    final bookedVehicleIds = selectedBookings
        .map((item) => (item['vehicleId'] ?? '').toString())
        .where((id) => id.isNotEmpty)
        .toSet();

    final freeVehicles = _vehicles.where((vehicle) {
      final id = (vehicle['id'] ?? '').toString();
      return id.isNotEmpty && !bookedVehicleIds.contains(id);
    }).toList();

    return Scaffold(
      appBar: AppBar(
        elevation: 0,
        backgroundColor: Colors.white,
        title: const Text(
          'Vehicle Availability',
          style: TextStyle(
            color: Color(0xFF0F1F3D),
            fontSize: 18,
            fontWeight: FontWeight.w800,
          ),
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: GestureDetector(
              onTap: _load,
              child: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFFF0F2F5),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(
                  Icons.refresh,
                  color: Color(0xFF475467),
                  size: 20,
                ),
              ),
            ),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error.isNotEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  'Failed to load availability calendar\n$_error',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Color(0xFF667085)),
                ),
              ),
            )
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
                children: [
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: const Color(0xFFE5E8EE)),
                    ),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 38,
                              height: 38,
                              decoration: BoxDecoration(
                                color: const Color(0xFFFFF5E2),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: const Icon(
                                Icons.calendar_month_outlined,
                                color: Color(0xFFB88910),
                                size: 20,
                              ),
                            ),
                            const SizedBox(width: 10),
                            const Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Availability Calendar',
                                    style: TextStyle(
                                      color: Color(0xFF0F1F3D),
                                      fontSize: 16,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                  Text(
                                    'View booked and free vehicles by date',
                                    style: TextStyle(
                                      color: Color(0xFF667085),
                                      fontSize: 11,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            InkWell(
                              onTap: _previousMonth,
                              borderRadius: BorderRadius.circular(8),
                              child: Container(
                                padding: const EdgeInsets.all(5),
                                decoration: BoxDecoration(
                                  border: Border.all(
                                    color: const Color(0xFFE5E8EE),
                                  ),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: const Icon(
                                  Icons.chevron_left_rounded,
                                  size: 18,
                                  color: Color(0xFF475467),
                                ),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                              ),
                              child: Text(
                                _monthLabel(_calendarYear, _calendarMonth),
                                style: const TextStyle(
                                  color: Color(0xFF344054),
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            InkWell(
                              onTap: _nextMonth,
                              borderRadius: BorderRadius.circular(8),
                              child: Container(
                                padding: const EdgeInsets.all(5),
                                decoration: BoxDecoration(
                                  border: Border.all(
                                    color: const Color(0xFFE5E8EE),
                                  ),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: const Icon(
                                  Icons.chevron_right_rounded,
                                  size: 18,
                                  color: Color(0xFF475467),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        Row(
                          children: const [
                            Expanded(child: _WeekdayLabel('S')),
                            Expanded(child: _WeekdayLabel('M')),
                            Expanded(child: _WeekdayLabel('T')),
                            Expanded(child: _WeekdayLabel('W')),
                            Expanded(child: _WeekdayLabel('T')),
                            Expanded(child: _WeekdayLabel('F')),
                            Expanded(child: _WeekdayLabel('S')),
                          ],
                        ),
                        const SizedBox(height: 6),
                        GridView.builder(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          itemCount: days.length,
                          gridDelegate:
                              const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 7,
                                mainAxisSpacing: 4,
                                crossAxisSpacing: 4,
                                childAspectRatio: 0.85,
                              ),
                          itemBuilder: (context, index) {
                            final day = days[index];
                            if (day == null) return const SizedBox.shrink();

                            final dateKey = _toDateKey(
                              DateTime(_calendarYear, _calendarMonth, day),
                            );
                            final dayBookings =
                                _calendarBookings[dateKey] ??
                                <Map<String, dynamic>>[];
                            final bookedVehiclesCount = dayBookings
                                .map(
                                  (booking) =>
                                      (booking['vehicleId'] ?? '').toString(),
                                )
                                .where((id) => id.isNotEmpty)
                                .toSet()
                                .length;
                            final freeVehiclesCount =
                                (_vehicles.length - bookedVehiclesCount).clamp(
                                  0,
                                  _vehicles.length,
                                );

                            final isSelected = _selectedDateKey == dateKey;
                            final isToday =
                                _toDateKey(DateTime.now()) == dateKey;

                            final isFullyBooked =
                                _vehicles.isNotEmpty &&
                                bookedVehiclesCount >= _vehicles.length;
                            final hasSomeBookings = bookedVehiclesCount > 0;

                            final dayColor = isFullyBooked
                                ? const Color(0xFFE5484D)
                                : hasSomeBookings
                                ? const Color(0xFFB88910)
                                : const Color(0xFF16A34A);

                            return GestureDetector(
                              onTap: () =>
                                  setState(() => _selectedDateKey = dateKey),
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 150),
                                decoration: BoxDecoration(
                                  color: isSelected
                                      ? const Color(0xFF1D4E89)
                                      : dayColor.withValues(alpha: 0.1),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: isSelected
                                        ? const Color(0xFF1D4E89)
                                        : isToday
                                        ? const Color(0xFFDDB15C)
                                        : dayColor.withValues(alpha: 0.55),
                                    width: isToday && !isSelected ? 1.5 : 1,
                                  ),
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 2,
                                  vertical: 4,
                                ),
                                child: Column(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      '$day',
                                      style: TextStyle(
                                        color: isSelected
                                            ? Colors.white
                                            : isToday
                                            ? const Color(0xFFB88910)
                                            : const Color(0xFF334155),
                                        fontSize: 12,
                                        fontWeight: isSelected || isToday
                                            ? FontWeight.w800
                                            : FontWeight.w600,
                                        height: 1,
                                      ),
                                    ),
                                    Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        if (hasSomeBookings)
                                          Container(
                                            width: 6,
                                            height: 6,
                                            decoration: BoxDecoration(
                                              shape: BoxShape.circle,
                                              color: isSelected
                                                  ? Colors.white
                                                  : const Color(0xFFB88910),
                                            ),
                                          ),
                                        if (hasSomeBookings &&
                                            freeVehiclesCount > 0)
                                          const SizedBox(width: 2),
                                        if (freeVehiclesCount > 0)
                                          Container(
                                            width: 6,
                                            height: 6,
                                            decoration: BoxDecoration(
                                              shape: BoxShape.circle,
                                              color: isSelected
                                                  ? Colors.white.withValues(
                                                      alpha: 0.75,
                                                    )
                                                  : const Color(0xFF16A34A),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                        const SizedBox(height: 12),
                        const Wrap(
                          spacing: 12,
                          runSpacing: 6,
                          children: [
                            _CalLegend(color: Color(0xFF16A34A), label: 'Free'),
                            _CalLegend(
                              color: Color(0xFFB88910),
                              label: 'Partially booked',
                            ),
                            _CalLegend(
                              color: Color(0xFFE5484D),
                              label: 'Fully booked',
                            ),
                            _CalLegend(
                              color: Color(0xFF60A5FA),
                              label: 'Trip status dots',
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: const Color(0xFFE5E8EE)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                _selectedDateKey.isEmpty
                                    ? 'Select a date'
                                    : _formatDisplayDate(_selectedDateKey),
                                style: const TextStyle(
                                  color: Color(0xFF0F1F3D),
                                  fontSize: 16,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFFF0F2F5),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                'Booked ${selectedBookings.length} • Free ${freeVehicles.length}',
                                style: const TextStyle(
                                  color: Color(0xFF475467),
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        if (selectedBookings.isEmpty)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 12),
                            child: Text(
                              'No bookings for this date.',
                              style: TextStyle(
                                color: Color(0xFF64748B),
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          )
                        else ...[
                          const Text(
                            'Booked Vehicles',
                            style: TextStyle(
                              color: Color(0xFF334155),
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 8),
                          ...selectedBookings.map(_bookedVehicleCard),
                        ],
                        const SizedBox(height: 10),
                        const Text(
                          'Free Vehicles',
                          style: TextStyle(
                            color: Color(0xFF334155),
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 8),
                        if (freeVehicles.isEmpty)
                          const Text(
                            'No free vehicles on this date.',
                            style: TextStyle(
                              color: Color(0xFF64748B),
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          )
                        else
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: freeVehicles
                                .map(_freeVehicleChip)
                                .toList(),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}

class _CalLegend extends StatelessWidget {
  const _CalLegend({required this.color, required this.label});

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: const TextStyle(
            color: Color(0xFF667085),
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

class _WeekdayLabel extends StatelessWidget {
  const _WeekdayLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Text(
        text,
        style: const TextStyle(
          color: Color(0xFF667085),
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
