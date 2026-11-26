import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../config/app_config.dart';

final NumberFormat _number = NumberFormat('#,##0.##');

/// `1,234.5`-style number, or an em dash when missing.
String fuelFmt(num? value) => value == null ? '—' : _number.format(value);

/// `DD/MM/YYYY` from an ISO date, matching the web reports.
String fuelFormatDate(String value) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(value);
  return m == null ? value : '${m[3]}/${m[2]}/${m[1]}';
}

/// `MM/YYYY` from `YYYY-MM`.
String fuelFormatMonth(String value) {
  final m = RegExp(r'^(\d{4})-(\d{2})$').firstMatch(value);
  return m == null ? value : '${m[2]}/${m[1]}';
}

/// Status colours (dataviz status palette). Never used alone: every use
/// pairs the colour with [FuelStatusStyle.icon] and a text label.
class FuelStatusStyle {
  const FuelStatusStyle(this.color, this.icon);
  final Color color;
  final IconData icon;

  static const good = FuelStatusStyle(Color(0xFF0CA30C), Icons.check_circle);
  static const warning = FuelStatusStyle(
    Color(0xFFFAB219),
    Icons.warning_amber_rounded,
  );
  static const critical = FuelStatusStyle(
    Color(0xFFD03B3B),
    Icons.trending_down_rounded,
  );
  static const neutral = FuelStatusStyle(
    Color(0xFF94A3B8),
    Icons.hourglass_empty_rounded,
  );

  static FuelStatusStyle forStatus(String status) => switch (status) {
    'Good' => good,
    'Warning' => warning,
    'Deduction' => critical,
    _ => neutral,
  };
}

/// Pill showing a status as icon + label on a tinted background. The label
/// stays in dark ink so it is readable for every status colour.
class FuelStatusChip extends StatelessWidget {
  const FuelStatusChip({super.key, required this.label, required this.style});

  final String label;
  final FuelStatusStyle style;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: style.color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(style.icon, size: 14, color: style.color),
          const SizedBox(width: 4),
          Text(
            label,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: Color(0xFF1E293B),
            ),
          ),
        ],
      ),
    );
  }
}

/// Dark gradient banner that opens the fuel screens, as on the web pages.
class FuelHeroHeader extends StatelessWidget {
  const FuelHeroHeader({
    super.key,
    required this.badge,
    required this.badgeIcon,
    required this.title,
    required this.subtitle,
    this.actionLabel,
    this.onAction,
  });

  final String badge;
  final IconData badgeIcon;
  final String title;
  final String subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(24),
      child: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF020617), Color(0xFF0F172A), Color(kTealColor)],
          ),
        ),
        child: Stack(
          children: [
            Positioned(
              right: -40,
              top: -50,
              child: Container(
                width: 170,
                height: 170,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: const Color(kGoldColor).withValues(alpha: 0.18),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.1),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.15),
                      ),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          badgeIcon,
                          size: 13,
                          color: const Color(kGoldColor),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          badge.toUpperCase(),
                          style: const TextStyle(
                            color: Color(kGoldColor),
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 1.6,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    title,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 26,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.5,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    subtitle,
                    style: const TextStyle(color: Colors.white, fontSize: 14),
                  ),
                  if (actionLabel != null && onAction != null) ...[
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: onAction,
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: const Color(0xFF0F172A),
                      ),
                      iconAlignment: IconAlignment.end,
                      icon: const Icon(Icons.north_east, size: 16),
                      label: Text(
                        actionLabel!,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Stat tile whose number counts up when it first appears or changes.
/// [value] null shows [fallback] (e.g. "—" or "Price not set").
class FuelStatTile extends StatelessWidget {
  const FuelStatTile({
    super.key,
    required this.label,
    required this.value,
    required this.icon,
    required this.accent,
    this.suffix = '',
    this.fallback = '—',
    this.integer = false,
    this.width,
  });

  final String label;
  final num? value;
  final IconData icon;
  final Color accent;
  final String suffix;
  final String fallback;
  final bool integer;
  final double? width;

  @override
  Widget build(BuildContext context) {
    final target = value?.toDouble();
    return Container(
      width: width,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label.toUpperCase(),
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF64748B),
                    letterSpacing: 0.5,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(icon, size: 16, color: accent),
              ),
            ],
          ),
          const SizedBox(height: 6),
          target == null
              ? Text(
                  fallback,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF0F172A),
                  ),
                )
              : TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0, end: target),
                  duration: const Duration(milliseconds: 900),
                  curve: Curves.easeOutCubic,
                  builder: (context, v, _) => Text(
                    '${integer ? v.round().toString() : fuelFmt(v)}$suffix',
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF0F172A),
                      letterSpacing: -0.3,
                    ),
                  ),
                ),
        ],
      ),
    );
  }
}

/// Fades and slides a list item in, staggered by [index].
class FuelFadeIn extends StatelessWidget {
  const FuelFadeIn({super.key, required this.index, required this.child});

  final int index;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final delay = (index.clamp(0, 8)) * 60;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: 380 + delay),
      curve: Curves.easeOutCubic,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, (1 - t) * 16),
          child: child,
        ),
      ),
      child: child,
    );
  }
}

/// Pushes [child] as its own page, for jumping between the fuel screens.
void openFuelPage(BuildContext context, String title, Widget child) {
  Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => Scaffold(
        appBar: AppBar(title: Text(title)),
        body: child,
      ),
    ),
  );
}
