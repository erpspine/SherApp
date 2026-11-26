import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../config/app_config.dart';

/// One sampled point of a stroke. [width] already includes pen pressure.
class SignaturePoint {
  final Offset offset;
  final double width;
  const SignaturePoint(this.offset, this.width);
}

/// Holds the strokes drawn on a [SignaturePad] and exports them as PNG.
class SignatureController extends ChangeNotifier {
  SignatureController({this.penColor = const Color(0xFF0B1F4B)});

  final Color penColor;
  final List<List<SignaturePoint>> _strokes = [];

  List<List<SignaturePoint>> get strokes => _strokes;
  bool get isEmpty => _strokes.every((s) => s.isEmpty);
  bool get isNotEmpty => !isEmpty;

  void _startStroke(SignaturePoint point) {
    _strokes.add([point]);
    notifyListeners();
  }

  void _addPoint(SignaturePoint point) {
    if (_strokes.isEmpty) return;
    final stroke = _strokes.last;
    // Skip sub-pixel moves; the S Pen reports at a very high rate.
    if (stroke.isNotEmpty && (stroke.last.offset - point.offset).distance < 0.8) {
      return;
    }
    stroke.add(point);
    notifyListeners();
  }

  void undo() {
    if (_strokes.isEmpty) return;
    _strokes.removeLast();
    notifyListeners();
  }

  void clear() {
    _strokes.clear();
    notifyListeners();
  }

  /// Renders the signature cropped to its bounds on a transparent background.
  /// Returns null when nothing has been drawn.
  Future<Uint8List?> toPngBytes({double pixelRatio = 2.0}) async {
    if (isEmpty) return null;

    var bounds = Rect.zero;
    var first = true;
    for (final stroke in _strokes) {
      for (final p in stroke) {
        final r = Rect.fromCircle(center: p.offset, radius: p.width);
        bounds = first ? r : bounds.expandToInclude(r);
        first = false;
      }
    }
    bounds = bounds.inflate(8);

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.scale(pixelRatio);
    canvas.translate(-bounds.left, -bounds.top);
    _paintStrokes(canvas, _strokes, penColor);
    final picture = recorder.endRecording();

    final image = await picture.toImage(
      math.max(1, (bounds.width * pixelRatio).ceil()),
      math.max(1, (bounds.height * pixelRatio).ceil()),
    );
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    picture.dispose();
    return data?.buffer.asUint8List();
  }
}

void _paintStrokes(
  Canvas canvas,
  List<List<SignaturePoint>> strokes,
  Color color,
) {
  final paint = Paint()
    ..color = color
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..style = PaintingStyle.stroke
    ..isAntiAlias = true;

  for (final stroke in strokes) {
    if (stroke.isEmpty) continue;
    if (stroke.length == 1) {
      canvas.drawCircle(
        stroke.first.offset,
        stroke.first.width / 2,
        Paint()..color = color,
      );
      continue;
    }
    // Draw segment by segment so line width follows pen pressure, with a
    // quadratic curve through midpoints to keep the line smooth.
    for (var i = 1; i < stroke.length; i++) {
      final prev = stroke[i - 1];
      final curr = stroke[i];
      final start = i == 1
          ? prev.offset
          : Offset.lerp(stroke[i - 2].offset, prev.offset, 0.5)!;
      final end = Offset.lerp(prev.offset, curr.offset, 0.5)!;
      paint.strokeWidth = (prev.width + curr.width) / 2;
      final path = Path()
        ..moveTo(start.dx, start.dy)
        ..quadraticBezierTo(prev.offset.dx, prev.offset.dy, end.dx, end.dy);
      if (i == stroke.length - 1) {
        path.lineTo(curr.offset.dx, curr.offset.dy);
      }
      canvas.drawPath(path, paint);
    }
  }
}

/// A drawing surface for handwritten signatures, tuned for stylus input.
///
/// Once a stylus (e.g. Samsung S Pen) touches the pad, finger/palm contacts
/// are ignored so a hand resting on the screen does not leave marks. Devices
/// without a pen can still sign with a finger.
class SignaturePad extends StatefulWidget {
  const SignaturePad({
    super.key,
    required this.controller,
    this.baseStrokeWidth = 3.2,
    this.backgroundColor = Colors.white,
    this.hint = 'Sign here with the pen',
  });

  final SignatureController controller;
  final double baseStrokeWidth;
  final Color backgroundColor;
  final String hint;

  @override
  State<SignaturePad> createState() => _SignaturePadState();
}

class _SignaturePadState extends State<SignaturePad> {
  int? _activePointer;
  bool _stylusSeen = false;

  bool _isStylus(PointerDeviceKind kind) =>
      kind == PointerDeviceKind.stylus ||
      kind == PointerDeviceKind.invertedStylus;

  double _widthFor(PointerEvent event) {
    if (!_isStylus(event.kind)) return widget.baseStrokeWidth;
    final min = event.pressureMin;
    final max = event.pressureMax;
    final range = max - min;
    final normalized = range <= 0
        ? 0.5
        : ((event.pressure - min) / range).clamp(0.0, 1.0);
    // 45%..160% of the base width depending on how hard the pen presses.
    return widget.baseStrokeWidth * (0.45 + normalized * 1.15);
  }

  void _onDown(PointerDownEvent event) {
    if (_activePointer != null) return;
    // The S Pen's eraser end clears the last stroke instead of drawing.
    if (event.kind == PointerDeviceKind.invertedStylus) {
      widget.controller.undo();
      return;
    }
    if (_isStylus(event.kind)) {
      _stylusSeen = true;
    } else if (_stylusSeen) {
      return; // Palm rejection.
    }
    _activePointer = event.pointer;
    widget.controller._startStroke(
      SignaturePoint(event.localPosition, _widthFor(event)),
    );
  }

  void _onMove(PointerMoveEvent event) {
    if (event.pointer != _activePointer) return;
    widget.controller._addPoint(
      SignaturePoint(event.localPosition, _widthFor(event)),
    );
  }

  void _onEnd(PointerEvent event) {
    if (event.pointer == _activePointer) _activePointer = null;
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _onDown,
      onPointerMove: _onMove,
      onPointerUp: _onEnd,
      onPointerCancel: _onEnd,
      child: AnimatedBuilder(
        animation: widget.controller,
        builder: (context, _) {
          return CustomPaint(
            painter: _SignaturePainter(
              strokes: widget.controller.strokes,
              color: widget.controller.penColor,
              background: widget.backgroundColor,
              hint: widget.controller.isEmpty ? widget.hint : null,
              guideColor: Theme.of(context).colorScheme.outline,
            ),
            child: const SizedBox.expand(),
          );
        },
      ),
    );
  }
}

class _SignaturePainter extends CustomPainter {
  _SignaturePainter({
    required this.strokes,
    required this.color,
    required this.background,
    required this.hint,
    required this.guideColor,
  });

  final List<List<SignaturePoint>> strokes;
  final Color color;
  final Color background;
  final String? hint;
  final Color guideColor;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = background);

    // Baseline guide with an "X" marker, like a paper signature line.
    final lineY = size.height * 0.72;
    final guide = Paint()
      ..color = guideColor.withValues(alpha: 0.55)
      ..strokeWidth = 1.2;
    canvas.drawLine(Offset(32, lineY), Offset(size.width - 32, lineY), guide);
    final xPainter = TextPainter(
      text: TextSpan(
        text: '✕',
        style: TextStyle(color: guideColor.withValues(alpha: 0.7), fontSize: 20),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    xPainter.paint(canvas, Offset(36, lineY - xPainter.height - 4));

    if (hint != null) {
      final hintPainter = TextPainter(
        text: TextSpan(
          text: hint,
          style: TextStyle(
            color: guideColor.withValues(alpha: 0.6),
            fontSize: 18,
            fontWeight: FontWeight.w500,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: size.width - 64);
      hintPainter.paint(
        canvas,
        Offset(
          (size.width - hintPainter.width) / 2,
          lineY - hintPainter.height - 40,
        ),
      );
    }

    canvas.save();
    canvas.clipRect(Offset.zero & size);
    _paintStrokes(canvas, strokes, color);
    canvas.restore();
  }

  // Strokes are mutated in place, so always repaint when notified.
  @override
  bool shouldRepaint(covariant _SignaturePainter oldDelegate) => true;
}

/// What [SignatureCaptureScreen] returns when the signer confirms.
class SignatureCaptureResult {
  const SignatureCaptureResult({required this.png, this.name});

  final Uint8List png;

  /// The typed signer name, when the screen asked for one.
  final String? name;
}

/// Full-screen page for signing with the stylus. Pops with a
/// [SignatureCaptureResult], or null if cancelled.
class SignatureCaptureScreen extends StatefulWidget {
  const SignatureCaptureScreen({
    super.key,
    required this.title,
    this.statement,
    this.nameLabel,
    this.initialName,
    this.nameReadOnly = false,
    this.nameHelper,
    this.confirmLabel = 'Confirm Signature',
  });

  final String title;
  final String? statement;

  /// When set, a required name field with this label is shown above the pad.
  final String? nameLabel;
  final String? initialName;

  /// Shows the name but does not let the signer change it.
  final bool nameReadOnly;
  final String? nameHelper;
  final String confirmLabel;

  /// Pushes the screen and returns the result, or null if cancelled.
  static Future<SignatureCaptureResult?> open(
    BuildContext context, {
    required String title,
    String? statement,
    String? nameLabel,
    String? initialName,
    bool nameReadOnly = false,
    String? nameHelper,
    String confirmLabel = 'Confirm Signature',
  }) {
    return Navigator.of(context).push<SignatureCaptureResult>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => SignatureCaptureScreen(
          title: title,
          statement: statement,
          nameLabel: nameLabel,
          initialName: initialName,
          nameReadOnly: nameReadOnly,
          nameHelper: nameHelper,
          confirmLabel: confirmLabel,
        ),
      ),
    );
  }

  @override
  State<SignatureCaptureScreen> createState() => _SignatureCaptureScreenState();
}

class _SignatureCaptureScreenState extends State<SignatureCaptureScreen> {
  final _controller = SignatureController();
  late final TextEditingController _nameCtrl;
  bool _saving = false;

  bool get _needsName => widget.nameLabel != null;

  bool get _canConfirm =>
      !_saving &&
      _controller.isNotEmpty &&
      (!_needsName || _nameCtrl.text.trim().isNotEmpty);

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.initialName ?? '');
    _controller.addListener(_onChanged);
    _nameCtrl.addListener(_onChanged);
  }

  void _onChanged() => setState(() {});

  @override
  void dispose() {
    _controller.removeListener(_onChanged);
    _controller.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _confirm() async {
    if (!_canConfirm) return;
    setState(() => _saving = true);
    final png = await _controller.toPngBytes();
    if (!mounted) return;
    setState(() => _saving = false);
    if (png == null) return;
    Navigator.of(context).pop(
      SignatureCaptureResult(
        png: png,
        name: _needsName ? _nameCtrl.text.trim() : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      backgroundColor: const Color(0xFFF1F5F9),
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          IconButton(
            tooltip: 'Undo last stroke',
            onPressed: _controller.isEmpty ? null : _controller.undo,
            icon: const Icon(Icons.undo),
          ),
          TextButton.icon(
            onPressed: _controller.isEmpty ? null : _controller.clear,
            icon: const Icon(Icons.delete_sweep_outlined),
            label: const Text('Clear'),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.statement != null) ...[
                Text(
                  widget.statement!,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 12),
              ],
              if (_needsName) ...[
                TextField(
                  controller: _nameCtrl,
                  readOnly: widget.nameReadOnly,
                  textCapitalization: TextCapitalization.words,
                  decoration: InputDecoration(
                    labelText: widget.nameLabel,
                    helperText: widget.nameHelper,
                    suffixIcon: widget.nameReadOnly
                        ? const Icon(Icons.lock_outline, size: 18)
                        : null,
                    prefixIcon: const Icon(Icons.badge_outlined),
                    filled: true,
                    fillColor: Colors.white,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              Expanded(
                child: Container(
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: theme.colorScheme.outline.withValues(alpha: 0.4),
                    ),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: SignaturePad(controller: _controller),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(context).pop(),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 18),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18),
                        ),
                      ),
                      child: const Text('Cancel'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: ElevatedButton.icon(
                      onPressed: _canConfirm ? _confirm : null,
                      icon: const Icon(Icons.check_circle_outline),
                      label: Text(widget.confirmLabel),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(kGoldColor),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 18),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18),
                        ),
                        textStyle: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 17,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
