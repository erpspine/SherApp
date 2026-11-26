import 'dart:io';

import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import '../config/app_config.dart';
import '../providers/auth_provider.dart';
import '../services/api_service.dart';
import '../utils/fuel_report.dart';
import '../utils/fuel_trip.dart';
import '../widgets/fuel_widgets.dart';
import '../widgets/permission_gate.dart';
import 'fuel_consumption_screen.dart';

/// Mobile version of the web "Fuel Management" page
/// (`shererp/src/pages/FuelManagement.jsx`): record each safari or lease
/// trip's refill and odometer readings and review per-trip averages.
class FuelManagementScreen extends StatefulWidget {
  const FuelManagementScreen({
    super.key,
    this.showReportLink = true,
    this.loader,
  });

  /// Fetches the `/fuel-management` payload; replaceable in tests.
  final Future<dynamic> Function()? loader;

  /// Hidden when this screen was opened from the report, so the two
  /// screens don't keep stacking on top of each other.
  final bool showReportLink;

  @override
  State<FuelManagementScreen> createState() => _FuelManagementScreenState();
}

enum _Completion { all, complete, incomplete }

class _FuelManagementScreenState extends State<FuelManagementScreen> {
  final _searchCtrl = TextEditingController();

  bool _loading = true;
  bool _forbidden = false;
  String? _error;
  List<Map<String, dynamic>> _allocations = const [];
  List<Map<String, dynamic>> _entries = const [];

  String _vehicleId = '';
  String _driverId = '';
  String _from = '';
  String _to = '';
  _Completion _completion = _Completion.all;
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    _searchCtrl.addListener(() => setState(() {}));
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  static List<Map<String, dynamic>> _maps(dynamic raw) => raw is List
      ? raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
      : <Map<String, dynamic>>[];

  Future<void> _load() async {
    setState(() {
      _loading = _entries.isEmpty && _allocations.isEmpty;
      _error = null;
    });
    try {
      final data =
          await (widget.loader?.call() ?? ApiService.get('/fuel-management'));
      if (!mounted) return;
      final payload = data is Map ? data : const {};
      setState(() {
        _allocations = _maps(payload['allocations']);
        _entries = _maps(payload['entries']);
        _forbidden = false;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _forbidden = e.statusCode == 403;
        _error = e.message;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'Unable to load fuel management. Check your connection.';
        _loading = false;
      });
    }
  }

  static String _vehicleLabel(dynamic vehicle) =>
      (vehicle is Map ? vehicle['plate_no'] : null)?.toString() ?? '—';

  List<Map<String, dynamic>> get _rows {
    final q = _searchCtrl.text.trim().toLowerCase();
    return _entries.where((e) {
      final complete = isFuelTripComplete(e);
      if (_completion == _Completion.complete && !complete) return false;
      if (_completion == _Completion.incomplete && complete) return false;
      if (_vehicleId.isNotEmpty && '${e['vehicle_id']}' != _vehicleId) {
        return false;
      }
      if (_driverId.isNotEmpty && '${e['driver_id'] ?? ''}' != _driverId) {
        return false;
      }
      final date = fuelEntryDate(e);
      if (_from.isNotEmpty && date.compareTo(_from) < 0) return false;
      if (_to.isNotEmpty && date.compareTo(_to) > 0) return false;
      if (q.isEmpty) return true;
      final driver = e['driver'];
      final text = [
        fuelTripTitle(e),
        fuelTripSubtitle(e),
        _vehicleLabel(e['vehicle']),
        driver is Map ? driver['name'] : null,
      ].whereType<Object>().join(' ').toLowerCase();
      return text.contains(q);
    }).toList();
  }

  List<MapEntry<String, String>> _options(String idKey, String objectKey) {
    final seen = <String, String>{};
    for (final e in _entries) {
      final id = '${e[idKey] ?? ''}';
      if (id.isEmpty || id == 'null') continue;
      final ref = e[objectKey];
      final label = objectKey == 'vehicle'
          ? _vehicleLabel(ref)
          : (ref is Map ? ref['name'] : null)?.toString();
      if (label != null) seen[id] = label;
    }
    return seen.entries.toList()..sort((a, b) => a.value.compareTo(b.value));
  }

  // ─── Actions ─────────────────────────────────────────────────────────────

  Future<void> _openForm({String? allocationKey}) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => _FuelEntryFormPage(
          allocations: _allocations,
          entries: _entries,
          initialAllocationKey: allocationKey,
        ),
      ),
    );
    if (saved == true) {
      _snack('Fuel entry saved.');
      await _load();
    }
  }

  Future<void> _delete(Map<String, dynamic> entry) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete fuel entry?'),
        content: Text(
          'Delete the fuel entry for ${_vehicleLabel(entry['vehicle'])}? '
          'This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Delete',
              style: TextStyle(color: Colors.redAccent),
            ),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final isLease = entry['lease_allocation_id'] != null;
    final id = isLease
        ? entry['lease_allocation_id']
        : entry['safari_allocation_id'];
    try {
      await ApiService.delete(
        '/fuel-management/${isLease ? 'long-term' : 'safari'}/$id',
      );
      _snack('Fuel entry deleted.');
      await _load();
    } on ApiException catch (e) {
      _snack(
        e.statusCode == 403
            ? 'You do not have permission to delete fuel entries.'
            : e.message,
      );
    } catch (_) {
      _snack('Unable to delete fuel entry. Check your connection.');
    }
  }

  Future<void> _pickDate({required bool isFrom}) async {
    final current = DateTime.tryParse(isFrom ? _from : _to) ?? DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: current,
      firstDate: DateTime(2020),
      lastDate: DateTime(DateTime.now().year + 1, 12, 31),
    );
    if (picked == null) return;
    final key = _dateKey(picked);
    setState(() => isFrom ? _from = key : _to = key);
  }

  static String _dateKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  void _clearFilters() {
    _searchCtrl.clear();
    setState(() {
      _vehicleId = '';
      _driverId = '';
      _from = '';
      _to = '';
      _completion = _Completion.all;
    });
  }

  Future<void> _exportPdf() async {
    setState(() => _exporting = true);
    try {
      final query = Uri(
        queryParameters: {
          'vehicleId': _vehicleId,
          'driverId': _driverId,
          'dateFrom': _from,
          'dateTo': _to,
          if (_searchCtrl.text.trim().isNotEmpty)
            'search': _searchCtrl.text.trim(),
        },
      ).query;
      final bytes = await ApiService.downloadBytes(
        '/fuel-management/export/pdf?$query',
      );
      final dir = await getTemporaryDirectory();
      final file = File(
        '${dir.path}${Platform.pathSeparator}safari-fuel-averages.pdf',
      );
      await file.writeAsBytes(bytes, flush: true);
      final result = await OpenFilex.open(file.path, type: 'application/pdf');
      if (result.type != ResultType.done) _snack('PDF saved to ${file.path}');
    } catch (e) {
      _snack('Unable to generate the fuel PDF: $e');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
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
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_forbidden) {
      return const AccessDeniedView(
        message:
            'Fuel management needs both the odometer logs and safari '
            'allocations view permissions. Please contact your administrator.',
      );
    }

    final auth = context.watch<AuthProvider>();
    final canRecord =
        auth.hasPermission('odometer-logs.create') ||
        auth.hasPermission('odometer-logs.update');
    final rows = _rows;

    return Stack(
      children: [
        RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
            children: [
              FuelHeroHeader(
                badge: 'Fleet operations',
                badgeIcon: Icons.local_gas_station,
                title: 'Fuel Management',
                subtitle:
                    'Capture refills, track consumption, and keep every '
                    'safari’s fuel story in one place.',
                actionLabel: widget.showReportLink
                    ? 'View consumption report'
                    : null,
                onAction: () => openFuelPage(
                  context,
                  'Fuel Consumption',
                  const FuelConsumptionScreen(showManagementLink: false),
                ),
              ),
              const SizedBox(height: 14),
              if (_error != null) _errorBanner(_error!),
              _stats(rows),
              const SizedBox(height: 14),
              _filtersCard(),
              const SizedBox(height: 16),
              const Text(
                'Safari fuel and averages',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
              ),
              const SizedBox(height: 4),
              _benchmarkLegend(),
              const SizedBox(height: 10),
              if (rows.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 32),
                  child: Center(
                    child: Text(
                      'No fuel entries match. Tap “Record fuel” to add one.',
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              else
                for (var i = 0; i < rows.length; i++)
                  FuelFadeIn(index: i, child: _entryCard(rows[i], canRecord)),
              const SizedBox(height: 8),
              const Text(
                'Consumption = extra litres + fuel after safari. Average = '
                'total distance ÷ total fuel consumed. Pending or flagged '
                'entries are excluded from the fleet average. Enter both end '
                'KM and end litres to complete a trip.',
                style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
              ),
            ],
          ),
        ),
        if (canRecord)
          Positioned(
            right: 16,
            bottom: 16,
            child: FloatingActionButton.extended(
              heroTag: 'record-fuel',
              onPressed: () => _openForm(),
              icon: const Icon(Icons.add),
              label: const Text('Record fuel'),
            ),
          ),
      ],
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

  Widget _stats(List<Map<String, dynamic>> rows) {
    final scored = rows.where((e) => e['driver_average'] != null).toList();
    final consumed = scored.fold<double>(
      0,
      (s, e) => s + (toNum(e['litres_consumed']) ?? 0),
    );
    final distance = scored.fold<double>(
      0,
      (s, e) => s + (toNum(e['km_done']) ?? 0),
    );
    final incomplete = rows.where((e) => !isFuelTripComplete(e)).length;

    return LayoutBuilder(
      builder: (context, c) {
        final columns = c.maxWidth >= 600 ? 4 : 2;
        final width = (c.maxWidth - (columns - 1) * 10) / columns;
        return Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            FuelStatTile(
              width: width,
              label: 'Safaris',
              value: rows.length,
              integer: true,
              icon: Icons.route_outlined,
              accent: const Color(kTealColor),
            ),
            FuelStatTile(
              width: width,
              label: 'Incomplete trips',
              value: incomplete,
              integer: true,
              icon: Icons.pending_actions_outlined,
              accent: FuelStatusStyle.warning.color,
            ),
            FuelStatTile(
              width: width,
              label: 'Fuel consumed (L)',
              value: scored.isEmpty ? null : consumed,
              icon: Icons.local_gas_station_outlined,
              accent: const Color(kGoldColor),
            ),
            FuelStatTile(
              width: width,
              label: 'Fleet average',
              value: consumed > 0 ? distance / consumed : null,
              suffix: ' km/L',
              icon: Icons.speed_outlined,
              accent: FuelStatusStyle.forStatus(switch (fuelAverageBand(
                consumed > 0 ? distance / consumed : null,
              )) {
                FuelAverageBand.good => 'Good',
                FuelAverageBand.warning => 'Warning',
                FuelAverageBand.critical => 'Deduction',
                FuelAverageBand.none => '',
              }).color,
            ),
          ],
        );
      },
    );
  }

  Widget _benchmarkLegend() {
    Widget item(FuelStatusStyle s, String label) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(s.icon, size: 14, color: s.color),
        const SizedBox(width: 4),
        Text(label, style: const TextStyle(fontSize: 12)),
      ],
    );
    return Wrap(
      spacing: 14,
      runSpacing: 4,
      children: [
        const Text(
          'Benchmark 7 km/L:',
          style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
        ),
        item(FuelStatusStyle.critical, 'Below 6.5'),
        item(FuelStatusStyle.warning, '6.5 – <7'),
        item(FuelStatusStyle.good, '7 or above'),
      ],
    );
  }

  Widget _filtersCard() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.tune, color: Color(kTealColor), size: 20),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Filter safari fuel',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              OutlinedButton.icon(
                onPressed: _exporting ? null : _exportPdf,
                icon: _exporting
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.picture_as_pdf_outlined, size: 18),
                label: const Text('PDF'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _searchCtrl,
            decoration: const InputDecoration(
              hintText: 'Search booking, vehicle or driver',
              prefixIcon: Icon(Icons.search),
              isDense: true,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _dropdown(
                  _vehicleId,
                  'All vehicles',
                  _options('vehicle_id', 'vehicle'),
                  (v) => setState(() => _vehicleId = v),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _dropdown(
                  _driverId,
                  'All drivers',
                  _options('driver_id', 'driver'),
                  (v) => setState(() => _driverId = v),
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
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ChoiceChip(
                label: const Text('All units'),
                selected: _completion == _Completion.all,
                onSelected: (_) =>
                    setState(() => _completion = _Completion.all),
              ),
              ChoiceChip(
                avatar: Icon(
                  FuelStatusStyle.good.icon,
                  size: 16,
                  color: FuelStatusStyle.good.color,
                ),
                label: const Text('Complete'),
                selected: _completion == _Completion.complete,
                onSelected: (_) =>
                    setState(() => _completion = _Completion.complete),
              ),
              ChoiceChip(
                avatar: Icon(
                  Icons.pending_actions_outlined,
                  size: 16,
                  color: FuelStatusStyle.warning.color,
                ),
                label: const Text('Incomplete'),
                selected: _completion == _Completion.incomplete,
                onSelected: (_) =>
                    setState(() => _completion = _Completion.incomplete),
              ),
              TextButton(
                onPressed: _clearFilters,
                child: const Text('Clear filters'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _dropdown(
    String value,
    String allLabel,
    List<MapEntry<String, String>> options,
    ValueChanged<String> onChanged,
  ) {
    return DropdownButtonFormField<String>(
      initialValue: options.any((o) => o.key == value) ? value : '',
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
        '$label: ${value.isEmpty ? 'Any' : fuelFormatDate(value)}',
        overflow: TextOverflow.ellipsis,
      ),
    );
  }

  Widget _entryCard(Map<String, dynamic> e, bool canRecord) {
    final complete = isFuelTripComplete(e);
    final band = fuelAverageBand(e['vehicle_average']);
    final style = switch (band) {
      FuelAverageBand.good => FuelStatusStyle.good,
      FuelAverageBand.warning => FuelStatusStyle.warning,
      FuelAverageBand.critical => FuelStatusStyle.critical,
      FuelAverageBand.none => FuelStatusStyle.neutral,
    };
    final driver = e['driver'];
    final average = toNum(e['vehicle_average']);

    final metrics = <(String, String)>[
      ('Refill date', fuelFormatDate(fuelEntryDate(e))),
      ('Beginning L', fuelFmt(toNum(e['litres_filled']))),
      ('End L', fuelFmt(toNum(e['litres_filled_end']))),
      ('Extra L', fuelFmt(toNum(e['extra_litres']))),
      ('Consumed L', fuelFmt(toNum(e['litres_consumed']))),
      ('Start KM', fuelFmt(toNum(e['start_km']))),
      ('End KM', fuelFmt(toNum(e['end_km']))),
      ('KM done', fuelFmt(toNum(e['km_done']))),
    ];

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      clipBehavior: Clip.antiAlias,
      // Status stripe overlaid on the left edge. (IntrinsicHeight can't
      // measure the LayoutBuilder inside, so no stretched Row here.)
      child: Stack(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(17, 12, 12, 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            fuelTripTitle(e),
                            style: const TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 15,
                            ),
                          ),
                          Text(
                            fuelTripSubtitle(e),
                            style: const TextStyle(
                              fontSize: 12,
                              color: Color(0xFF64748B),
                            ),
                          ),
                        ],
                      ),
                    ),
                    FuelStatusChip(
                      label: average == null
                          ? (complete ? 'Pending' : 'In progress')
                          : '${fuelFmt(average)} km/L',
                      style: style,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    const Icon(
                      Icons.directions_car_outlined,
                      size: 15,
                      color: Color(kTealColor),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      _vehicleLabel(e['vehicle']),
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(width: 14),
                    const Icon(
                      Icons.person_outline,
                      size: 15,
                      color: Color(kTealColor),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        (driver is Map ? driver['name'] : null)?.toString() ??
                            'Unassigned',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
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
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    if (!complete)
                      const Expanded(
                        child: Text(
                          'Add end KM and end litres when the trip returns.',
                          style: TextStyle(
                            fontSize: 11,
                            color: Color(0xFF92400E),
                          ),
                        ),
                      ),
                    if (canRecord)
                      TextButton.icon(
                        onPressed: () =>
                            _openForm(allocationKey: fuelEntryKey(e)),
                        icon: const Icon(Icons.edit_outlined, size: 16),
                        label: const Text('Edit'),
                      ),
                    TextButton.icon(
                      onPressed: () => _delete(e),
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.redAccent,
                      ),
                      icon: const Icon(Icons.delete_outline, size: 16),
                      label: const Text('Delete'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: 5,
            child: ColoredBox(color: style.color),
          ),
        ],
      ),
    );
  }
}

/// Full-screen form to record or edit a trip's fuel entry. Pops `true`
/// after a successful save.
class _FuelEntryFormPage extends StatefulWidget {
  const _FuelEntryFormPage({
    required this.allocations,
    required this.entries,
    this.initialAllocationKey,
  });

  final List<Map<String, dynamic>> allocations;
  final List<Map<String, dynamic>> entries;
  final String? initialAllocationKey;

  @override
  State<_FuelEntryFormPage> createState() => _FuelEntryFormPageState();
}

class _FuelEntryFormPageState extends State<_FuelEntryFormPage> {
  final _formKey = GlobalKey<FormState>();
  final _litresStartCtrl = TextEditingController();
  final _litresEndCtrl = TextEditingController();
  final _extraCtrl = TextEditingController(text: '0');
  final _startKmCtrl = TextEditingController();
  final _endKmCtrl = TextEditingController();
  late String _filledAt;

  String _group = '';
  String _selected = '';
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _filledAt = _today();
    for (final c in [_startKmCtrl, _endKmCtrl, _litresEndCtrl]) {
      c.addListener(() => setState(() {}));
    }
    final initial = widget.initialAllocationKey;
    if (initial != null) _selectAllocation(initial, notify: false);
  }

  @override
  void dispose() {
    for (final c in [
      _litresStartCtrl,
      _litresEndCtrl,
      _extraCtrl,
      _startKmCtrl,
      _endKmCtrl,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  static String _today() {
    final d = DateTime.now();
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  /// Allocations still open for entry: those without a completed trip, plus
  /// the one being edited.
  List<Map<String, dynamic>> get _available => widget.allocations.where((a) {
    final key = fuelAllocationKey(a);
    return key == _selected ||
        !widget.entries.any(
          (e) => fuelEntryKey(e) == key && isFuelTripComplete(e),
        );
  }).toList();

  Map<String, dynamic>? get _allocation {
    for (final a in widget.allocations) {
      if (fuelAllocationKey(a) == _selected) return a;
    }
    return null;
  }

  Map<String, dynamic>? get _existing {
    for (final e in widget.entries) {
      if (fuelEntryKey(e) == _selected) return e;
    }
    return null;
  }

  String _text(dynamic v) =>
      v == null ? '' : fuelFmt(toNum(v)).replaceAll(',', '');

  void _fill(Map<String, dynamic> source) {
    _filledAt = (source['filled_at'] ?? _today()).toString();
    if (_filledAt.length > 10) _filledAt = _filledAt.substring(0, 10);
    _litresStartCtrl.text = _text(source['litres_filled']);
    _litresEndCtrl.text = _text(source['litres_filled_end']);
    _extraCtrl.text = source['extra_litres'] == null
        ? '0'
        : _text(source['extra_litres']);
    _startKmCtrl.text = _text(source['start_km']);
    _endKmCtrl.text = _text(source['end_km']);
  }

  void _selectAllocation(String key, {bool notify = true}) {
    void apply() {
      _selected = key;
      _error = null;
      final allocation = _allocation;
      _group = allocation == null ? '' : fuelAllocationGroupKey(allocation);
      final existing = _existing;
      _fill(existing ?? previousTripDefaults(widget.entries, allocation));
    }

    notify ? setState(apply) : apply();
  }

  void _selectGroup(String group) {
    final matches = _available
        .where((a) => fuelAllocationGroupKey(a) == group)
        .toList();
    if (matches.length == 1) {
      _selectAllocation(fuelAllocationKey(matches.first));
      return;
    }
    setState(() {
      _group = group;
      _selected = '';
      _fill(const {});
    });
  }

  List<(String, String)> get _groupOptions {
    final groups = <String, (Map<String, dynamic>, int)>{};
    for (final a in _available) {
      final key = fuelAllocationGroupKey(a);
      final current = groups[key];
      groups[key] = (current?.$1 ?? a, (current?.$2 ?? 0) + 1);
    }
    return [
      for (final MapEntry(:key, :value) in groups.entries)
        (key, fuelAllocationGroupLabel(value.$1, value.$2)),
    ];
  }

  List<(String, String)> get _vehicleOptions => [
    for (final a in _available)
      if (fuelAllocationGroupKey(a) == _group)
        (
          fuelAllocationKey(a),
          '${_FuelManagementScreenState._vehicleLabel(a['vehicle'])} · '
              '${(a['driver'] is Map ? a['driver']['name'] : null) ?? 'Unassigned driver'}',
        ),
  ];

  Future<void> _pick(
    String title,
    List<(String, String)> options,
    ValueChanged<String> onPicked,
  ) async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _SearchPickerSheet(title: title, options: options),
    );
    if (picked != null) onPicked(picked);
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime.tryParse(_filledAt) ?? DateTime.now(),
      firstDate: DateTime(2020),
      lastDate: DateTime(DateTime.now().year + 1, 12, 31),
    );
    if (picked == null) return;
    setState(
      () => _filledAt =
          '${picked.year}-${picked.month.toString().padLeft(2, '0')}-'
          '${picked.day.toString().padLeft(2, '0')}',
    );
  }

  int? get _kmDone {
    final start = int.tryParse(_startKmCtrl.text.trim());
    final end = int.tryParse(_endKmCtrl.text.trim());
    if (start == null || end == null || _litresEndCtrl.text.trim().isEmpty) {
      return null;
    }
    return end - start;
  }

  Future<void> _save() async {
    final allocation = _allocation;
    if (allocation == null || !_formKey.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final endKm = _endKmCtrl.text.trim();
    final endLitres = _litresEndCtrl.text.trim();
    final isLease = allocation['allocation_type'] == 'long_term';
    try {
      await ApiService.put(
        '/fuel-management/${isLease ? 'long-term' : 'safari'}/'
        '${allocation['id']}',
        {
          'filled_at': _filledAt,
          'litres_filled': double.parse(_litresStartCtrl.text.trim()),
          'litres_filled_end': endLitres.isEmpty
              ? null
              : double.parse(endLitres),
          'extra_litres': double.parse(_extraCtrl.text.trim()),
          'start_km': int.parse(_startKmCtrl.text.trim()),
          'end_km': endKm.isEmpty ? null : int.parse(endKm),
        },
      );
      if (mounted) Navigator.of(context).pop(true);
    } on ApiException catch (e) {
      setState(
        () => _error = e.statusCode == 403
            ? 'You do not have permission to '
                  '${_existing == null ? 'record' : 'update'} fuel entries.'
            : e.message,
      );
    } catch (_) {
      setState(() => _error = 'Unable to save. Check your connection.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String? _requiredNumber(String? v, {bool integer = false}) {
    final text = v?.trim() ?? '';
    if (text.isEmpty) return 'Required';
    final n = integer ? int.tryParse(text) : double.tryParse(text);
    if (n == null || n < 0) {
      return integer ? 'Whole number ≥ 0' : 'Number ≥ 0';
    }
    return null;
  }

  String? _optionalNumber(String? v, {bool integer = false}) {
    final text = v?.trim() ?? '';
    if (text.isEmpty) return null;
    return _requiredNumber(text, integer: integer);
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final existing = _existing;
    final allocation = _allocation;
    final canSave = auth.hasPermission(
      existing == null ? 'odometer-logs.create' : 'odometer-logs.update',
    );
    final groupLabel = _groupOptions
        .where((o) => o.$1 == _group)
        .map((o) => o.$2)
        .firstOrNull;
    final vehicleOptions = _vehicleOptions;
    final vehicleLabel = vehicleOptions
        .where((o) => o.$1 == _selected)
        .map((o) => o.$2)
        .firstOrNull;
    final kmDone = _kmDone;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          existing == null ? 'Record safari fuel' : 'Edit safari fuel entry',
        ),
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          children: [
            const Text(
              'Enter the refill and odometer readings for a safari or lease '
              'allocation.',
              style: TextStyle(color: Color(0xFF64748B)),
            ),
            const SizedBox(height: 14),
            _pickerField(
              label: 'Safari',
              value: groupLabel,
              hint: 'Search safari, booking, vehicle or driver…',
              icon: Icons.travel_explore,
              enabled: !_saving && widget.initialAllocationKey == null,
              onTap: () => _pick('Select safari', _groupOptions, _selectGroup),
            ),
            if (_group.isNotEmpty && vehicleOptions.length > 1) ...[
              const SizedBox(height: 10),
              _pickerField(
                label: 'Vehicle',
                value: vehicleLabel,
                hint: 'Select the vehicle for this safari…',
                icon: Icons.directions_car_outlined,
                enabled: !_saving && widget.initialAllocationKey == null,
                onTap: () =>
                    _pick('Select vehicle', vehicleOptions, _selectAllocation),
              ),
            ],
            if (allocation != null) ...[
              const SizedBox(height: 14),
              _allocationSummary(allocation),
              const SizedBox(height: 14),
              OutlinedButton.icon(
                onPressed: _saving ? null : _pickDate,
                icon: const Icon(Icons.event_outlined),
                label: Text('Full refill date: ${fuelFormatDate(_filledAt)}'),
              ),
              const SizedBox(height: 12),
              _row(
                _numberField(
                  _litresStartCtrl,
                  'Litres filled at beginning',
                  (v) => _requiredNumber(v),
                ),
                _numberField(
                  _litresEndCtrl,
                  'Litres filled at end (optional)',
                  (v) => _optionalNumber(v),
                ),
              ),
              const SizedBox(height: 12),
              _row(
                _numberField(
                  _extraCtrl,
                  'Extra litres during safari',
                  (v) => _requiredNumber(v),
                ),
                const SizedBox.shrink(),
              ),
              const SizedBox(height: 12),
              _row(
                _numberField(
                  _startKmCtrl,
                  'Start KM',
                  (v) => _requiredNumber(v, integer: true),
                  integer: true,
                ),
                _numberField(_endKmCtrl, 'End KM (optional until return)', (v) {
                  final base = _optionalNumber(v, integer: true);
                  if (base != null || (v ?? '').trim().isEmpty) return base;
                  final start = int.tryParse(_startKmCtrl.text.trim());
                  final end = int.parse(v!.trim());
                  return start != null && end < start
                      ? 'Must be ≥ start KM'
                      : null;
                }, integer: true),
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFF1F5F9),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.straighten, color: Color(kTealColor)),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text.rich(
                        TextSpan(
                          text: 'KM done: ',
                          children: [
                            TextSpan(
                              text: fuelFmt(kmDone),
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const TextSpan(
                              text:
                                  '\nYou can save beginning readings now. The '
                                  'average is calculated once end KM and end '
                                  'litres are entered.',
                              style: TextStyle(
                                fontSize: 12,
                                color: Color(0xFF64748B),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!, style: const TextStyle(color: Colors.redAccent)),
              ],
              if (!canSave) ...[
                const SizedBox(height: 12),
                Text(
                  'You do not have permission to '
                  '${existing == null ? 'record' : 'update'} fuel entries.',
                  style: const TextStyle(color: Color(0xFF92400E)),
                ),
              ],
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _saving || !canSave ? null : _save,
                icon: _saving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.save_outlined),
                label: Text(
                  _saving
                      ? 'Saving…'
                      : existing == null
                      ? 'Save entry'
                      : 'Update entry',
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _row(Widget a, Widget b) => LayoutBuilder(
    builder: (context, c) => c.maxWidth >= 520
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: a),
              const SizedBox(width: 12),
              Expanded(child: b),
            ],
          )
        : Column(
            children: [
              a,
              if (b is! SizedBox) ...[const SizedBox(height: 12), b],
            ],
          ),
  );

  Widget _numberField(
    TextEditingController ctrl,
    String label,
    String? Function(String?) validator, {
    bool integer = false,
  }) => TextFormField(
    controller: ctrl,
    enabled: !_saving,
    keyboardType: TextInputType.numberWithOptions(decimal: !integer),
    decoration: InputDecoration(labelText: label),
    validator: validator,
  );

  Widget _pickerField({
    required String label,
    required String? value,
    required String hint,
    required IconData icon,
    required bool enabled,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: enabled ? onTap : null,
      borderRadius: BorderRadius.circular(12),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          prefixIcon: Icon(icon),
          suffixIcon: enabled ? const Icon(Icons.arrow_drop_down) : null,
          enabled: enabled,
        ),
        child: Text(
          value ?? hint,
          style: TextStyle(
            color: value == null ? const Color(0xFF94A3B8) : null,
          ),
        ),
      ),
    );
  }

  Widget _allocationSummary(Map<String, dynamic> a) {
    final isLease = a['allocation_type'] == 'long_term';
    final lead = a['lead'];
    final contract = a['lease_contract'];
    final driver = a['driver'];
    final reference = isLease
        ? (a['group_name'] ??
              (contract is Map ? contract['client_name'] : null) ??
              '—')
        : ((lead is Map ? lead['booking_ref'] : null) ?? '—');
    Widget item(IconData icon, String label, String value) => Expanded(
      child: Row(
        children: [
          Icon(icon, size: 16, color: const Color(kTealColor)),
          const SizedBox(width: 6),
          Expanded(
            child: Text.rich(
              TextSpan(
                text: '$label\n',
                style: const TextStyle(fontSize: 11, color: Color(0xFF64748B)),
                children: [
                  TextSpan(
                    text: value,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF0F172A),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          item(
            Icons.confirmation_number_outlined,
            isLease ? 'Lease' : 'Booking',
            '$reference',
          ),
          item(
            Icons.directions_car_outlined,
            'Car',
            _FuelManagementScreenState._vehicleLabel(a['vehicle']),
          ),
          item(
            Icons.person_outline,
            'Driver',
            ((driver is Map ? driver['name'] : null) ?? 'Unassigned')
                .toString(),
          ),
        ],
      ),
    );
  }
}

/// Searchable option list in a bottom sheet. Owns its search controller,
/// so it is disposed only after the sheet has fully closed.
class _SearchPickerSheet extends StatefulWidget {
  const _SearchPickerSheet({required this.title, required this.options});

  final String title;
  final List<(String, String)> options;

  @override
  State<_SearchPickerSheet> createState() => _SearchPickerSheetState();
}

class _SearchPickerSheetState extends State<_SearchPickerSheet> {
  final _ctrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final q = _ctrl.text.trim().toLowerCase();
    final filtered = widget.options
        .where((o) => q.isEmpty || o.$2.toLowerCase().contains(q))
        .toList();
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.75,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text(
                widget.title,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                controller: _ctrl,
                autofocus: true,
                decoration: const InputDecoration(
                  hintText: 'Search…',
                  prefixIcon: Icon(Icons.search),
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: filtered.isEmpty
                  ? const Center(child: Text('No matching options'))
                  : ListView.builder(
                      itemCount: filtered.length,
                      itemBuilder: (_, i) => ListTile(
                        title: Text(filtered[i].$2),
                        onTap: () => Navigator.pop(context, filtered[i].$1),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
