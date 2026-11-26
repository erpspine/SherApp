import 'dart:io';

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';

import '../config/app_config.dart';
import '../services/api_service.dart';
import '../utils/fuel_report.dart';
import '../utils/fuel_trip.dart';
import '../widgets/fuel_widgets.dart';
import '../widgets/permission_gate.dart';
import 'fuel_management_screen.dart';

/// Mobile version of the web "Fuel Consumption Report"
/// (`shererp/src/pages/FuelReport.jsx`): per-vehicle monthly fuel totals
/// built from trip fuel logs, with monthly price/target settings and
/// deduction settlements.
class FuelConsumptionScreen extends StatefulWidget {
  const FuelConsumptionScreen({
    super.key,
    this.showManagementLink = true,
    this.loader,
  });

  /// Fetches the `/fuel-management` payload; replaceable in tests.
  final Future<dynamic> Function()? loader;

  /// Hidden when opened from Fuel Management, so the screens don't stack.
  final bool showManagementLink;

  @override
  State<FuelConsumptionScreen> createState() => _FuelConsumptionScreenState();
}

class _FuelConsumptionScreenState extends State<FuelConsumptionScreen> {
  final _searchCtrl = TextEditingController();
  final _priceCtrl = TextEditingController();
  final _targetCtrl = TextEditingController();

  bool _loading = true;
  bool _forbidden = false;
  String? _error;

  List<Map<String, dynamic>> _entries = const [];
  Map<String, double> _monthlyPrices = const {};
  Map<String, double> _monthlyTargets = const {};
  Map<String, List<FuelDeductionRecord>> _deductions = const {};
  bool _canManage = false;

  String _vehicleId = '';
  String _driverId = '';
  late String _from;
  late String _to;
  late String _priceMonth;
  bool _savingSettings = false;
  bool _exporting = false;
  String? _expandedKey;

  /// Statuses the vehicle cards are narrowed to; empty shows every status.
  final Set<String> _statusFilter = {};

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _from = _dateKey(DateTime(now.year, now.month, 1));
    _to = _dateKey(now);
    _priceMonth = _from.substring(0, 7);
    _searchCtrl.addListener(() => setState(() {}));
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _priceCtrl.dispose();
    _targetCtrl.dispose();
    super.dispose();
  }

  static String _dateKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  static final _number = NumberFormat('#,##0.##');

  static String _fmt(num? value) => fuelFmt(value);

  static String _formatDate(String value) => fuelFormatDate(value);

  static String _formatMonth(String value) => fuelFormatMonth(value);

  Future<void> _load() async {
    setState(() {
      _loading = _entries.isEmpty;
      _error = null;
    });
    try {
      final data =
          await (widget.loader?.call() ?? ApiService.get('/fuel-management'));
      if (!mounted) return;
      final payload = data is Map ? data : const {};
      final entries =
          (payload['entries'] is List ? payload['entries'] : []) as List;
      setState(() {
        _entries = entries
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .where(isFuelTripComplete)
            .toList();
        _monthlyPrices = parseMonthMap(payload['monthly_prices']);
        _monthlyTargets = parseMonthMap(payload['target_averages']);
        _deductions = parseFuelDeductions(payload['monthly_deductions']);
        _canManage = payload['can_manage_prices'] == true;
        _forbidden = false;
        _loading = false;
      });
      _syncSettingsFields();
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _forbidden = e.statusCode == 403;
        _error = e.message;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Unable to load fuel records. Check your connection.';
        _loading = false;
      });
    }
  }

  void _syncSettingsFields() {
    final price = _monthlyPrices[_priceMonth];
    final target = _monthlyTargets[_priceMonth];
    _priceCtrl.text = price == null ? '' : _number.format(price);
    _targetCtrl.text = target == null ? '' : _number.format(target);
  }

  // ─── Derived data ────────────────────────────────────────────────────────

  static String _vehicleLabel(dynamic vehicle) =>
      (vehicle is Map ? vehicle['plate_no'] : null)?.toString() ?? '—';

  List<Map<String, dynamic>> get _filteredEntries {
    final q = _searchCtrl.text.trim().toLowerCase();
    return _entries.where((e) {
      if (_vehicleId.isNotEmpty && '${e['vehicle_id']}' != _vehicleId) {
        return false;
      }
      if (_driverId.isNotEmpty && '${e['driver_id'] ?? ''}' != _driverId) {
        return false;
      }
      if (q.isEmpty) return true;
      final safari = e['safari_allocation'];
      final lead = safari is Map ? safari['lead'] : null;
      final lease = e['lease_allocation'];
      final contract = lease is Map ? lease['lease_contract'] : null;
      final driver = e['driver'];
      final text = [
        lead is Map ? lead['booking_ref'] : null,
        lead is Map ? lead['group_name'] : null,
        lease is Map ? lease['group_name'] : null,
        contract is Map ? contract['client_name'] : null,
        _vehicleLabel(e['vehicle']),
        driver is Map ? driver['name'] : null,
      ].whereType<Object>().join(' ').toLowerCase();
      return text.contains(q);
    }).toList();
  }

  List<MapEntry<String, String>> _options(String idKey, String labelOf) {
    final seen = <String, String>{};
    for (final e in _entries) {
      final id = '${e[idKey] ?? ''}';
      if (id.isEmpty || id == 'null') continue;
      final ref = e[labelOf];
      final label = labelOf == 'vehicle'
          ? _vehicleLabel(ref)
          : (ref is Map ? ref['name'] : null)?.toString();
      if (label == null) continue;
      seen[id] = label;
    }
    return seen.entries.toList()..sort((a, b) => a.value.compareTo(b.value));
  }

  // ─── Actions ─────────────────────────────────────────────────────────────

  Future<void> _pickDate({required bool isFrom}) async {
    final current = DateTime.tryParse(isFrom ? _from : _to) ?? DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: current,
      firstDate: DateTime(2020),
      lastDate: DateTime(DateTime.now().year + 1, 12, 31),
    );
    if (picked == null) return;
    setState(() => isFrom ? _from = _dateKey(picked) : _to = _dateKey(picked));
  }

  Future<void> _pickPriceMonth() async {
    final current = DateTime.tryParse('$_priceMonth-01') ?? DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: current,
      firstDate: DateTime(2020),
      lastDate: DateTime(DateTime.now().year + 1, 12, 31),
      helpText: 'Select any day in the month',
    );
    if (picked == null) return;
    setState(() => _priceMonth = _dateKey(picked).substring(0, 7));
    _syncSettingsFields();
  }

  void _viewSettingsMonth() {
    final parts = _priceMonth.split('-').map(int.parse).toList();
    setState(() {
      _from = '$_priceMonth-01';
      _to = _dateKey(DateTime(parts[0], parts[1] + 1, 0));
    });
  }

  void _clearFilters() {
    _searchCtrl.clear();
    setState(() {
      _vehicleId = '';
      _driverId = '';
      _from = '';
      _to = '';
    });
  }

  Future<void> _saveSettings() async {
    final price = double.tryParse(_priceCtrl.text.replaceAll(',', '').trim());
    final targetText = _targetCtrl.text.replaceAll(',', '').trim();
    final target = targetText.isEmpty ? null : double.tryParse(targetText);
    if (price == null ||
        price < 0 ||
        (targetText.isNotEmpty && target == null)) {
      _snack('Enter a valid price and target average.');
      return;
    }
    setState(() => _savingSettings = true);
    try {
      final res = await ApiService.put('/fuel-management/monthly-price', {
        'month': _priceMonth,
        'price': price,
        'target_average': target,
      });
      if (!mounted) return;
      setState(() {
        _monthlyPrices = parseMonthMap(res['prices']);
        _monthlyTargets = parseMonthMap(res['target_averages']);
      });
      _snack('Monthly deduction price and target average saved.');
    } on ApiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack('Unable to save settings. Check your connection.');
    } finally {
      if (mounted) setState(() => _savingSettings = false);
    }
  }

  Future<void> _exportPdf() async {
    setState(() => _exporting = true);
    try {
      final params = <String, String>{
        'report': '1',
        'vehicleId': _vehicleId,
        'driverId': _driverId,
        'dateFrom': _from,
        'dateTo': _to,
        if (_searchCtrl.text.trim().isNotEmpty)
          'search': _searchCtrl.text.trim(),
      };
      final query = Uri(queryParameters: params).query;
      final bytes = await ApiService.downloadBytes(
        '/fuel-management/export/pdf?$query',
      );
      final dir = await getTemporaryDirectory();
      final file = File(
        '${dir.path}${Platform.pathSeparator}fuel-consumption-report.pdf',
      );
      await file.writeAsBytes(bytes, flush: true);
      final result = await OpenFilex.open(file.path, type: 'application/pdf');
      if (result.type != ResultType.done) _snack('PDF saved to ${file.path}');
    } catch (e) {
      _snack('Unable to generate the fuel report PDF: $e');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  void _openDeductions(FuelReportRow row) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _DeductionSheet(
        row: row,
        records: _deductions[row.key] ?? const [],
        canManage: _canManage,
        onChanged: (deductions) => setState(() => _deductions = deductions),
      ),
    );
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  // ─── UI ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_forbidden) {
      return const AccessDeniedView(
        message:
            'The fuel consumption report needs both the odometer logs and '
            'safari allocations view permissions. Please contact your '
            'administrator.',
      );
    }

    final filtered = _filteredEntries;
    final rows = buildFuelReport(
      filtered,
      _from,
      _to,
      monthlyPrices: _monthlyPrices,
      monthlyTargets: _monthlyTargets,
    );

    final visibleRows = _statusFilter.isEmpty
        ? rows
        : rows.where((r) => _statusFilter.contains(r.status)).toList();

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          FuelHeroHeader(
            badge: 'Analytics',
            badgeIcon: Icons.insights,
            title: 'Fuel Consumption',
            subtitle:
                'Understand vehicle performance, monthly fuel usage, and '
                'deduction exposure at a glance.',
            actionLabel: widget.showManagementLink ? 'Fuel management' : null,
            onAction: () => openFuelPage(
              context,
              'Fuel Management',
              const FuelManagementScreen(showReportLink: false),
            ),
          ),
          const SizedBox(height: 14),
          if (_error != null) _errorBanner(_error!),
          _summary(rows),
          const SizedBox(height: 14),
          if (rows.any((r) => r.average != null)) ...[
            _efficiencyChart(visibleRows),
            const SizedBox(height: 14),
          ],
          _filtersCard(),
          const SizedBox(height: 12),
          _settingsCard(),
          const SizedBox(height: 16),
          Text(
            '${_formatDate(_from).isEmpty ? 'All dates' : _formatDate(_from)}'
            ' to ${_formatDate(_to).isEmpty ? 'All dates' : _formatDate(_to)}'
            ' · totals per vehicle per month',
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
          ),
          const SizedBox(height: 2),
          const Text(
            'Expected litres = total KM ÷ 7 km/L. Deductions use each '
            'month’s saved target and price.',
            style: TextStyle(color: Color(0xFF64748B), fontSize: 12),
          ),
          const SizedBox(height: 10),
          if (rows.isNotEmpty) ...[
            _statusChips(rows),
            const SizedBox(height: 10),
          ],
          if (visibleRows.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 32),
              child: Center(
                child: Text('No fuel records match these filters.'),
              ),
            )
          else
            for (var i = 0; i < visibleRows.length; i++)
              FuelFadeIn(
                key: ValueKey(visibleRows[i].key),
                index: i,
                child: _rowCard(visibleRows[i], filtered),
              ),
        ],
      ),
    );
  }

  Widget _errorBanner(String message) => Container(
    margin: const EdgeInsets.only(bottom: 12),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: const Color(0xFFFEF2F2),
      border: Border.all(color: const Color(0xFFFECACA)),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Row(
      children: [
        const Icon(Icons.error_outline, color: Color(0xFFB91C1C), size: 20),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            message,
            style: const TextStyle(color: Color(0xFFB91C1C)),
          ),
        ),
        TextButton(onPressed: _load, child: const Text('Retry')),
      ],
    ),
  );

  Widget _card({required Widget child}) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: const Color(0xFFE2E8F0)),
    ),
    child: child,
  );

  Widget _filtersCard() {
    final vehicles = _options('vehicle_id', 'vehicle');
    final drivers = _options('driver_id', 'driver');
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.tune, color: Color(kTealColor), size: 20),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Report filters',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              FilledButton.icon(
                onPressed: _exporting ? null : _exportPdf,
                icon: _exporting
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.picture_as_pdf_outlined, size: 18),
                label: const Text('PDF report'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _searchCtrl,
            decoration: const InputDecoration(
              hintText: 'Search vehicle, driver, booking',
              prefixIcon: Icon(Icons.search),
              isDense: true,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _dropdown(
                  value: _vehicleId,
                  allLabel: 'All vehicles',
                  options: vehicles,
                  onChanged: (v) => setState(() => _vehicleId = v),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _dropdown(
                  value: _driverId,
                  allLabel: 'All drivers',
                  options: drivers,
                  onChanged: (v) => setState(() => _driverId = v),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(child: _dateButton('From', _from, isFrom: true)),
              const SizedBox(width: 10),
              Expanded(child: _dateButton('To', _to, isFrom: false)),
              const SizedBox(width: 6),
              TextButton(onPressed: _clearFilters, child: const Text('Clear')),
            ],
          ),
        ],
      ),
    );
  }

  Widget _dropdown({
    required String value,
    required String allLabel,
    required List<MapEntry<String, String>> options,
    required ValueChanged<String> onChanged,
  }) {
    final safeValue = options.any((o) => o.key == value) ? value : '';
    return DropdownButtonFormField<String>(
      initialValue: safeValue,
      isExpanded: true,
      decoration: const InputDecoration(isDense: true),
      items: [
        DropdownMenuItem(value: '', child: Text(allLabel)),
        for (final o in options)
          DropdownMenuItem(
            value: o.key,
            child: Text(o.value, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: (v) => onChanged(v ?? ''),
    );
  }

  Widget _dateButton(String label, String value, {required bool isFrom}) {
    return OutlinedButton.icon(
      onPressed: () => _pickDate(isFrom: isFrom),
      icon: const Icon(Icons.calendar_today_outlined, size: 16),
      label: Text(
        '$label: ${value.isEmpty ? 'Any' : _formatDate(value)}',
        overflow: TextOverflow.ellipsis,
      ),
    );
  }

  Widget _settingsCard() {
    return _card(
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: EdgeInsets.zero,
          childrenPadding: EdgeInsets.zero,
          leading: const Icon(Icons.event_note, color: Color(kGoldColor)),
          title: const Text(
            'Monthly deduction settings',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
          subtitle: Text(
            '${_formatMonth(_priceMonth)} · price '
            '${_fmt(_monthlyPrices[_priceMonth])} · target '
            '${_fmt(_monthlyTargets[_priceMonth])} km/L',
            style: const TextStyle(fontSize: 12),
          ),
          children: [
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _pickPriceMonth,
                    icon: const Icon(Icons.calendar_month_outlined, size: 16),
                    label: Text('Month: ${_formatMonth(_priceMonth)}'),
                  ),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: _viewSettingsMonth,
                  child: const Text('View this month'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _priceCtrl,
                    enabled: _canManage,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Deduction price / litre',
                      hintText: 'Not set',
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _targetCtrl,
                    enabled: _canManage,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Target average (km/L)',
                      hintText: 'Not set',
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
            if (_canManage) ...[
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed: _savingSettings ? null : _saveSettings,
                  child: Text(_savingSettings ? 'Saving…' : 'Save settings'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _summary(List<FuelReportRow> rows) {
    final litres = rows.fold<double>(0, (s, r) => s + (r.litres ?? 0));
    final km = rows.fold<double>(0, (s, r) => s + (r.km ?? 0));
    final allDays = rows.every((r) => r.totalDays != null);
    final days = rows.fold<double>(0, (s, r) => s + (r.totalDays ?? 0));
    final String? deductionNote = rows.any((r) => r.status == 'Target not set')
        ? 'Target not set'
        : rows.any((r) => r.deductionAmount == null)
        ? 'Price not set'
        : null;
    final deductions = rows.fold<double>(
      0,
      (s, r) => s + (r.deductionAmount ?? 0),
    );

    return LayoutBuilder(
      builder: (context, c) {
        final columns = c.maxWidth >= 600 ? 3 : 2;
        final width = (c.maxWidth - (columns - 1) * 10) / columns;
        return Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            FuelStatTile(
              width: width,
              label: 'Total trips',
              value: rows.fold<int>(0, (s, r) => s + r.trips),
              integer: true,
              icon: Icons.route_outlined,
              accent: const Color(kTealColor),
            ),
            FuelStatTile(
              width: width,
              label: 'Total days',
              value: allDays ? days : null,
              icon: Icons.calendar_month_outlined,
              accent: const Color(kTealColor),
            ),
            FuelStatTile(
              width: width,
              label: 'Consumed litres',
              value: litres,
              suffix: ' L',
              icon: Icons.local_gas_station_outlined,
              accent: const Color(kGoldColor),
            ),
            FuelStatTile(
              width: width,
              label: 'Total KM',
              value: km,
              icon: Icons.speed_outlined,
              accent: const Color(kGoldColor),
            ),
            FuelStatTile(
              width: width,
              label: 'Daily average',
              value: allDays && days > 0 ? km / days : null,
              suffix: ' km/day',
              icon: Icons.timeline,
              accent: const Color(kTealColor),
            ),
            FuelStatTile(
              width: width,
              label: 'Total deductions',
              value: deductionNote == null ? deductions : null,
              fallback: deductionNote ?? '—',
              icon: Icons.payments_outlined,
              accent: FuelStatusStyle.critical.color,
            ),
          ],
        );
      },
    );
  }

  static const _statusOrder = [
    'Good',
    'Warning',
    'Deduction',
    'Pending',
    'Target not set',
  ];

  /// Status counts that double as filters for the vehicle cards.
  Widget _statusChips(List<FuelReportRow> rows) {
    final counts = <String, int>{};
    for (final r in rows) {
      counts[r.status] = (counts[r.status] ?? 0) + 1;
    }
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        for (final status in _statusOrder)
          if (counts.containsKey(status))
            FilterChip(
              avatar: Icon(
                FuelStatusStyle.forStatus(status).icon,
                size: 16,
                color: FuelStatusStyle.forStatus(status).color,
              ),
              label: Text('$status · ${counts[status]}'),
              selected: _statusFilter.contains(status),
              showCheckmark: false,
              onSelected: (on) => setState(
                () => on
                    ? _statusFilter.add(status)
                    : _statusFilter.remove(status),
              ),
            ),
        if (_statusFilter.isNotEmpty)
          ActionChip(
            avatar: const Icon(Icons.close, size: 16),
            label: const Text('All statuses'),
            onPressed: () => setState(_statusFilter.clear),
          ),
      ],
    );
  }

  /// Actual km/L per vehicle-month, coloured by status, against the
  /// 7 km/L benchmark. Tapping a column shows its details.
  Widget _efficiencyChart(List<FuelReportRow> rows) {
    final scored = rows.where((r) => r.average != null).toList();
    const barWidth = 18.0;
    const slot = 46.0;
    final maxAverage = scored.fold<double>(
      kFuelBenchmark,
      (m, r) => r.average! > m ? r.average! : m,
    );
    final maxY = (maxAverage * 1.2).ceilToDouble();
    const ink = Color(0xFF64748B);

    final chart = BarChart(
      BarChartData(
        maxY: maxY,
        minY: 0,
        alignment: BarChartAlignment.spaceAround,
        borderData: FlBorderData(show: false),
        gridData: FlGridData(
          drawVerticalLine: false,
          horizontalInterval: 2,
          getDrawingHorizontalLine: (_) =>
              const FlLine(color: Color(0xFFE2E8F0), strokeWidth: 1),
        ),
        extraLinesData: ExtraLinesData(
          horizontalLines: [
            HorizontalLine(
              y: kFuelBenchmark,
              color: const Color(0xFF334155),
              strokeWidth: 1.5,
              dashArray: const [6, 4],
              label: HorizontalLineLabel(
                show: true,
                alignment: Alignment.topRight,
                style: const TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF334155),
                ),
                labelResolver: (_) => '7 km/L benchmark',
              ),
            ),
          ],
        ),
        titlesData: FlTitlesData(
          topTitles: const AxisTitles(),
          rightTitles: const AxisTitles(),
          leftTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 28,
              interval: 2,
              getTitlesWidget: (v, meta) => Text(
                v.toInt().toString(),
                style: const TextStyle(fontSize: 10, color: ink),
              ),
            ),
          ),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 34,
              getTitlesWidget: (v, meta) {
                final i = v.toInt();
                if (i < 0 || i >= scored.length) return const SizedBox();
                final r = scored[i];
                return Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Column(
                    children: [
                      Text(
                        r.vehicle,
                        style: const TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF334155),
                        ),
                      ),
                      Text(
                        fuelFormatMonth(r.month),
                        style: const TextStyle(fontSize: 9, color: ink),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
        barTouchData: BarTouchData(
          touchTooltipData: BarTouchTooltipData(
            getTooltipColor: (_) => const Color(0xFF0F172A),
            tooltipRoundedRadius: 8,
            fitInsideHorizontally: true,
            fitInsideVertically: true,
            getTooltipItem: (group, groupIndex, rod, rodIndex) {
              final r = scored[group.x];
              final target = _monthlyTargets[r.month];
              return BarTooltipItem(
                '${r.vehicle} · ${fuelFormatMonth(r.month)}\n',
                const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                  fontSize: 12,
                ),
                children: [
                  TextSpan(
                    text:
                        '${fuelFmt(r.average)} km/L · ${r.status}\n'
                        'Target ${target == null ? 'not set' : '${fuelFmt(target)} km/L'}'
                        ' · ${fuelFmt(r.km)} km',
                    style: const TextStyle(
                      color: Color(0xFFCBD5E1),
                      fontWeight: FontWeight.w500,
                      fontSize: 11,
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        barGroups: [
          for (var i = 0; i < scored.length; i++)
            BarChartGroupData(
              x: i,
              barRods: [
                BarChartRodData(
                  toY: scored[i].average!,
                  width: barWidth,
                  color: FuelStatusStyle.forStatus(scored[i].status).color,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(4),
                  ),
                ),
              ],
            ),
        ],
      ),
      duration: const Duration(milliseconds: 600),
      curve: Curves.easeOutCubic,
    );

    Widget legend(String status) {
      final s = FuelStatusStyle.forStatus(status);
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(s.icon, size: 14, color: s.color),
          const SizedBox(width: 4),
          Text(status, style: const TextStyle(fontSize: 12)),
        ],
      );
    }

    final statuses = {for (final r in scored) r.status};

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.bar_chart_rounded, color: Color(kTealColor)),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Fuel efficiency by vehicle (km/L)',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          const Text(
            'Tap a column for details. Higher is better.',
            style: TextStyle(fontSize: 12, color: ink),
          ),
          const SizedBox(height: 12),
          if (scored.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Center(child: Text('No scored trips for these filters.')),
            )
          else
            LayoutBuilder(
              builder: (context, c) {
                final needed = scored.length * slot + 28;
                return SizedBox(
                  height: 220,
                  child: needed <= c.maxWidth
                      ? chart
                      : SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: SizedBox(width: needed, child: chart),
                        ),
                );
              },
            ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 14,
            runSpacing: 4,
            children: [
              for (final status in _statusOrder)
                if (statuses.contains(status)) legend(status),
            ],
          ),
        ],
      ),
    );
  }

  /// Horizontal km/L bar with a marker at the month's target.
  Widget _efficiencyBar(FuelReportRow row) {
    final average = row.average;
    if (average == null) return const SizedBox.shrink();
    final target = _monthlyTargets[row.month];
    final scale = [10.0, average, target ?? 0].reduce((a, b) => a > b ? a : b);
    final style = FuelStatusStyle.forStatus(row.status);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LayoutBuilder(
          builder: (context, c) => SizedBox(
            height: 14,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(
                  child: Container(
                    decoration: BoxDecoration(
                      color: const Color(0xFFF1F5F9),
                      borderRadius: BorderRadius.circular(7),
                    ),
                  ),
                ),
                TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0, end: average / scale),
                  duration: const Duration(milliseconds: 800),
                  curve: Curves.easeOutCubic,
                  builder: (context, t, _) => Container(
                    width: c.maxWidth * t,
                    decoration: BoxDecoration(
                      color: style.color,
                      borderRadius: BorderRadius.circular(7),
                    ),
                  ),
                ),
                if (target != null)
                  Positioned(
                    left: (c.maxWidth * target / scale) - 1.5,
                    top: -3,
                    bottom: -3,
                    child: Container(
                      width: 3,
                      decoration: BoxDecoration(
                        color: const Color(0xFF0F172A),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '${fuelFmt(average)} km/L actual'
          '${target == null ? ' · target not set' : ' · target ${fuelFmt(target)} km/L'}',
          style: const TextStyle(fontSize: 11, color: Color(0xFF64748B)),
        ),
      ],
    );
  }

  Widget _rowCard(FuelReportRow row, List<Map<String, dynamic>> filtered) {
    final records = _deductions[row.key] ?? const <FuelDeductionRecord>[];
    final status = FuelStatusStyle.forStatus(row.status);
    final expanded = _expandedKey == row.key;
    final deductionText = row.deductionAmount == null
        ? (row.status == 'Target not set' ? 'Target not set' : 'Price not set')
        : fuelFmt(row.deductionAmount);

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      // Status stripe overlaid on the clipped card's left edge; a rounded
      // box cannot have one differently-coloured border side.
      child: Stack(
        children: [
          _rowCardBody(row, filtered, records, expanded, deductionText),
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: 5,
            child: ColoredBox(color: status.color),
          ),
        ],
      ),
    );
  }

  Widget _rowCardBody(
    FuelReportRow row,
    List<Map<String, dynamic>> filtered,
    List<FuelDeductionRecord> records,
    bool expanded,
    String deductionText,
  ) {
    final status = FuelStatusStyle.forStatus(row.status);
    final deducted = records.fold<double>(0, (s, r) => s + r.amountDeducted);
    final waiver = records.fold<double>(0, (s, r) => s + r.waiver);
    final notes = records.map((r) => r.notes).where((n) => n.isNotEmpty);
    final metrics = <(String, String)>[
      ('Trips', '${row.trips}'),
      ('Total days', fuelFmt(row.totalDays)),
      ('Litres consumed', fuelFmt(row.litres)),
      ('Total KM', fuelFmt(row.km)),
      ('Daily avg KM', fuelFmt(row.averageKmPerTrip)),
      ('Actual km/L', fuelFmt(row.average)),
      ('Expected L', fuelFmt(row.expected)),
      ('Excess L', fuelFmt(row.excess)),
      ('Price / L', fuelFmt(row.price)),
      ('Total deduction', deductionText),
      ('Deducted', fuelFmt(deducted)),
      ('Waiver', fuelFmt(waiver)),
      ('Balance', fuelFmt(fuelDeductionBalance(row.deductionAmount, records))),
    ];

    return Padding(
      padding: const EdgeInsets.only(left: 5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () =>
                setState(() => _expandedKey = expanded ? null : row.key),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        expanded ? Icons.expand_more : Icons.chevron_right,
                        color: const Color(kTealColor),
                      ),
                      Expanded(
                        child: Text(
                          '${row.vehicle} · ${_formatMonth(row.month)}',
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 15,
                            color: Color(kTealColor),
                          ),
                        ),
                      ),
                      FuelStatusChip(label: row.status, style: status),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.only(left: 24, top: 2),
                    child: Text(
                      row.driver,
                      style: const TextStyle(
                        color: Color(0xFF64748B),
                        fontSize: 12,
                      ),
                    ),
                  ),
                  if (row.average != null) ...[
                    const SizedBox(height: 10),
                    _efficiencyBar(row),
                  ],
                  const SizedBox(height: 10),
                  LayoutBuilder(
                    builder: (context, c) {
                      final columns = c.maxWidth >= 600 ? 4 : 3;
                      final width = (c.maxWidth - (columns - 1) * 8) / columns;
                      return Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final (label, value) in metrics)
                            SizedBox(
                              width: width,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    label,
                                    style: const TextStyle(
                                      fontSize: 11,
                                      color: Color(0xFF64748B),
                                    ),
                                  ),
                                  Text(
                                    value,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                  if (notes.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      'Notes: ${notes.join(' | ')}',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ],
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: () => _openDeductions(row),
                      icon: const Icon(Icons.edit_note, size: 18),
                      label: Text(
                        _canManage ? 'Deductions' : 'View deductions',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (expanded) _tripsList(row, filtered),
        ],
      ),
    );
  }

  Widget _tripsList(FuelReportRow row, List<Map<String, dynamic>> filtered) {
    final trips =
        filtered.where((e) {
          final date = fuelEntryDate(e);
          return '${e['vehicle_id']}:${date.length >= 7 ? date.substring(0, 7) : date}' ==
                  row.key &&
              date.isNotEmpty &&
              (_from.isEmpty || date.compareTo(_from) >= 0) &&
              (_to.isEmpty || date.compareTo(_to) <= 0);
        }).toList()..sort((a, b) {
          final byDate = '${a['filled_at']}'.compareTo('${b['filled_at']}');
          return byDate != 0
              ? byDate
              : (toNum(a['id']) ?? 0).compareTo(toNum(b['id']) ?? 0);
        });

    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFFF8FAFC),
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(16)),
      ),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '${trips.length} trip(s)',
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          for (final e in trips) _tripTile(e),
        ],
      ),
    );
  }

  Widget _tripTile(Map<String, dynamic> e) {
    final safari = e['safari_allocation'];
    final lease = e['lease_allocation'];
    final allocation = safari is Map ? safari : (lease is Map ? lease : null);
    final String tripName;
    if (e['lease_allocation_id'] != null) {
      final contract = lease is Map ? lease['lease_contract'] : null;
      final name =
          (lease is Map ? lease['group_name'] : null) ??
          (contract is Map
              ? (contract['group_name'] ?? contract['client_name'])
              : null) ??
          'Lease';
      tripName = 'Long term #${e['lease_allocation_id']} · $name';
    } else {
      final lead = safari is Map ? safari['lead'] : null;
      tripName = [
        'Safari #${e['safari_allocation_id'] ?? '—'}',
        lead is Map ? lead['group_name'] : null,
        lead is Map ? lead['booking_ref'] : null,
      ].whereType<Object>().where((s) => '$s'.isNotEmpty).join(' · ');
    }
    final driver = e['driver'];
    String date(dynamic v) => v == null ? '—' : _formatDate('$v');

    final details = <(String, String)>[
      (
        'Trip',
        '${date(allocation?['start_date'])} – ${date(allocation?['end_date'])}',
      ),
      ('Days', _fmt(toNum(e['trip_days']))),
      ('Refill', date(e['filled_at'])),
      ('Start KM', _fmt(toNum(e['start_km']))),
      ('End KM', _fmt(toNum(e['end_km']))),
      ('KM done', _fmt(toNum(e['km_done']))),
      ('Beginning L', _fmt(toNum(e['litres_filled']))),
      ('End L', _fmt(toNum(e['litres_after_safari']))),
      ('Extra L', _fmt(toNum(e['extra_litres']))),
      ('Consumed L', _fmt(toNum(e['litres_consumed']))),
      ('Average km/L', _fmt(toNum(e['vehicle_average']))),
      ('Status', (e['status'] ?? '—').toString()),
    ];

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(tripName, style: const TextStyle(fontWeight: FontWeight.w700)),
          Text(
            (driver is Map ? driver['name'] : null)?.toString() ?? 'Unassigned',
            style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 14,
            runSpacing: 4,
            children: [
              for (final (label, value) in details)
                Text.rich(
                  TextSpan(
                    text: '$label: ',
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFF64748B),
                    ),
                    children: [
                      TextSpan(
                        text: value,
                        style: const TextStyle(
                          color: Color(0xFF0F172A),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Bottom sheet listing a vehicle-month's settlements, with add/edit/delete
/// for users who can manage prices. Owns its controllers, so they are
/// disposed only after the sheet is removed.
class _DeductionSheet extends StatefulWidget {
  const _DeductionSheet({
    required this.row,
    required this.records,
    required this.canManage,
    required this.onChanged,
  });

  final FuelReportRow row;
  final List<FuelDeductionRecord> records;
  final bool canManage;
  final ValueChanged<Map<String, List<FuelDeductionRecord>>> onChanged;

  @override
  State<_DeductionSheet> createState() => _DeductionSheetState();
}

class _DeductionSheetState extends State<_DeductionSheet> {
  final _amountCtrl = TextEditingController(text: '0');
  final _waiverCtrl = TextEditingController(text: '0');
  final _notesCtrl = TextEditingController();
  late List<FuelDeductionRecord> _records = widget.records;
  int? _editingId;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _amountCtrl.addListener(() => setState(() {}));
    _waiverCtrl.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _amountCtrl.dispose();
    _waiverCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  String _fmt(num? v) => _FuelConsumptionScreenState._fmt(v);

  void _edit(FuelDeductionRecord? record) {
    setState(() {
      _editingId = record?.id;
      _amountCtrl.text = _fmt(record?.amountDeducted ?? 0).replaceAll(',', '');
      _waiverCtrl.text = _fmt(record?.waiver ?? 0).replaceAll(',', '');
      _notesCtrl.text = record?.notes ?? '';
      _error = null;
    });
  }

  /// Balance after all saved entries plus the draft (replacing the record
  /// being edited), as on the web dialog.
  double? get _draftBalance {
    final total = widget.row.deductionAmount;
    if (total == null) return null;
    final others = _records.where((r) => r.id != _editingId).toList();
    final settled = others.fold<double>(
      0,
      (s, r) => s + r.amountDeducted + r.waiver,
    );
    final draft =
        (double.tryParse(_amountCtrl.text) ?? 0) +
        (double.tryParse(_waiverCtrl.text) ?? 0);
    final balance = total - settled - draft;
    return balance < 0 ? 0 : balance;
  }

  Future<void> _save() async {
    final amount = double.tryParse(_amountCtrl.text.trim());
    final waiver = double.tryParse(_waiverCtrl.text.trim());
    if (amount == null || amount < 0 || waiver == null || waiver < 0) {
      setState(() => _error = 'Enter non-negative amounts.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final res = await ApiService.put('/fuel-management/monthly-deduction', {
        'month': widget.row.month,
        'vehicle_id':
            int.tryParse(widget.row.vehicleId) ?? widget.row.vehicleId,
        if (_editingId != null) 'deduction_id': _editingId,
        'total_deduction': widget.row.deductionAmount ?? 0,
        'amount_deducted': amount,
        'waiver': waiver,
        'notes': _notesCtrl.text.trim(),
      });
      _apply(res['deductions']);
      _edit(null);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Deduction settlement saved.')),
        );
      }
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } catch (_) {
      setState(() => _error = 'Unable to save. Check your connection.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _delete(FuelDeductionRecord record) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete deduction?'),
        content: const Text(
          'This deduction entry will be permanently removed.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Yes, delete',
              style: TextStyle(color: Colors.redAccent),
            ),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final res = await ApiService.delete(
        '/fuel-management/monthly-deduction/${widget.row.vehicleId}/'
        '${widget.row.month}/${record.id}',
      );
      _apply(res is Map ? res['deductions'] : null);
      if (_editingId == record.id) _edit(null);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } catch (_) {
      setState(() => _error = 'Unable to delete. Check your connection.');
    }
  }

  void _apply(dynamic rawDeductions) {
    final all = parseFuelDeductions(rawDeductions);
    widget.onChanged(all);
    if (!mounted) return;
    setState(() => _records = all[widget.row.key] ?? const []);
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'MONTHLY DEDUCTIONS',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                letterSpacing: 1,
                color: Color(kTealColor),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '${row.vehicle} · '
              '${_FuelConsumptionScreenState._formatMonth(row.month)}',
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 4),
            Text(
              'Total deduction: ${row.deductionAmount == null ? (row.status == 'Target not set' ? 'Target not set' : 'Price not set') : _fmt(row.deductionAmount)}',
              style: const TextStyle(color: Color(0xFF64748B)),
            ),
            const SizedBox(height: 14),
            const Text(
              'Recorded deductions',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            if (_records.isEmpty)
              const Text(
                'No deductions recorded for this month.',
                style: TextStyle(color: Color(0xFF64748B)),
              )
            else
              for (final r in _records)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    'Deducted ${_fmt(r.amountDeducted)} · '
                    'Waiver ${_fmt(r.waiver)}',
                  ),
                  subtitle: Text(r.notes.isEmpty ? 'No notes' : r.notes),
                  trailing: widget.canManage
                      ? Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: 'Edit deduction',
                              icon: const Icon(Icons.edit_outlined),
                              onPressed: () => _edit(r),
                            ),
                            IconButton(
                              tooltip: 'Delete deduction',
                              icon: const Icon(
                                Icons.delete_outline,
                                color: Colors.redAccent,
                              ),
                              onPressed: () => _delete(r),
                            ),
                          ],
                        )
                      : null,
                ),
            if (widget.canManage) ...[
              const Divider(height: 28),
              Text(
                _editingId == null
                    ? 'Add deduction'
                    : 'Editing deduction #$_editingId',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _amountCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Amount deducted',
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: _waiverCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Waiver',
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _notesCtrl,
                maxLength: 2000,
                maxLines: 3,
                decoration: const InputDecoration(labelText: 'Notes'),
              ),
              Text(
                'Balance after all entries: ${_fmt(_draftBalance)}',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(_error!, style: const TextStyle(color: Colors.redAccent)),
              ],
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (_editingId != null)
                    TextButton(
                      onPressed: _saving ? null : () => _edit(null),
                      child: const Text('Cancel edit'),
                    ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _saving || row.deductionAmount == null
                        ? null
                        : _save,
                    child: Text(
                      _saving
                          ? 'Saving…'
                          : _editingId == null
                          ? 'Add deduction'
                          : 'Save changes',
                    ),
                  ),
                ],
              ),
            ] else if (_error != null)
              Text(_error!, style: const TextStyle(color: Colors.redAccent)),
          ],
        ),
      ),
    );
  }
}
