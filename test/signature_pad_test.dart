import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shererp_flutter/widgets/signature_pad.dart';

void main() {
  Future<void> pumpPad(WidgetTester tester, SignatureController controller) {
    return tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 600,
            height: 300,
            child: SignaturePad(controller: controller),
          ),
        ),
      ),
    );
  }

  Future<void> drawStroke(
    WidgetTester tester, {
    required PointerDeviceKind kind,
    int pointer = 1,
    Offset start = const Offset(100, 150),
  }) async {
    final gesture = await tester.createGesture(kind: kind, pointer: pointer);
    await gesture.down(start);
    for (var i = 1; i <= 10; i++) {
      await gesture.moveTo(start + Offset(i * 15.0, (i.isEven ? 10 : -10)));
    }
    await gesture.up();
    await tester.pump();
  }

  testWidgets('stylus strokes are recorded and undo/clear work', (
    tester,
  ) async {
    final controller = SignatureController();
    await pumpPad(tester, controller);
    expect(controller.isEmpty, isTrue);

    await drawStroke(tester, kind: PointerDeviceKind.stylus);
    await drawStroke(
      tester,
      kind: PointerDeviceKind.stylus,
      pointer: 2,
      start: const Offset(300, 150),
    );
    expect(controller.strokes.length, 2);
    expect(controller.strokes.first.length, greaterThan(5));

    controller.undo();
    expect(controller.strokes.length, 1);
    controller.clear();
    expect(controller.isEmpty, isTrue);
  });

  testWidgets('finger works until the pen is used, then palm is ignored', (
    tester,
  ) async {
    final controller = SignatureController();
    await pumpPad(tester, controller);

    await drawStroke(tester, kind: PointerDeviceKind.touch);
    expect(controller.strokes.length, 1, reason: 'finger fallback');

    await drawStroke(tester, kind: PointerDeviceKind.stylus, pointer: 2);
    expect(controller.strokes.length, 2);

    await drawStroke(tester, kind: PointerDeviceKind.touch, pointer: 3);
    expect(controller.strokes.length, 2, reason: 'palm rejected after pen');
  });

  testWidgets('exports a PNG cropped to the signature', (tester) async {
    final controller = SignatureController();
    await pumpPad(tester, controller);
    expect(await controller.toPngBytes(), isNull);

    await drawStroke(tester, kind: PointerDeviceKind.stylus);
    final png = await tester.runAsync(() => controller.toPngBytes());

    expect(png, isNotNull);
    expect(png!.sublist(0, 8), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  });
}
