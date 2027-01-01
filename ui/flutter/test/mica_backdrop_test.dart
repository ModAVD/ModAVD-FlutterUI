import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modavd_fluent/presentation/mica_backdrop.dart';

Future<File> _sample(Directory dir) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawColor(const Color(0xffff0000), BlendMode.src);
  canvas.drawRect(
    const Rect.fromLTWH(512, 0, 512, 512),
    Paint()..color = const Color(0xff0000ff),
  );
  final picture = recorder.endRecording();
  final sample = await picture.toImage(1024, 512);
  picture.dispose();
  final png = await sample.toByteData(format: ui.ImageByteFormat.png);
  sample.dispose();
  return File('${dir.path}/wall.png').writeAsBytes(png!.buffer.asUint8List());
}

void main() {
  testWidgets('Mica blurs once per monitor size and tracks physical offsets', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('mica-test-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = (await tester.runAsync(() => _sample(dir)))!;
    final geometry = ValueNotifier<MicaGeometry?>(null);
    addTearDown(geometry.dispose);
    final key = GlobalKey();
    Widget backdrop(String path, {bool dark = false, bool active = true}) =>
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(
              devicePixelRatio: 2,
              disableAnimations: true,
            ),
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 160,
                height: 100,
                child: RepaintBoundary(
                  key: key,
                  child: MicaBackdrop(
                    base: const Color(0xffeeeeee),
                    path: path,
                    geometry: geometry,
                    active: active,
                    dark: dark,
                    child: const SizedBox.shrink(),
                  ),
                ),
              ),
            ),
          ),
        );
    MicaGeometry position(int offset, {int height = 1024}) => MicaGeometry(
      originX: -2048 + offset,
      originY: 320,
      monitorX: -2048,
      monitorY: 0,
      monitorWidth: 2048,
      monitorHeight: height,
    );
    ui.Image? sample() => tester.widget<RawImage>(find.byType(RawImage)).image;
    Future<void> until(bool Function() ready) async {
      for (var i = 0; i < 100 && !ready(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(ready(), isTrue);
    }

    Future<Color> center() async {
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final pixel = await tester.runAsync(() async {
        final img = await boundary.toImage();
        final data = (await img.toByteData())!;
        img.dispose();
        final offset = 4 * (160 * 50 + 80);
        return Color.fromARGB(
          255,
          data.getUint8(offset),
          data.getUint8(offset + 1),
          data.getUint8(offset + 2),
        );
      });
      return pixel!;
    }

    await tester.pumpWidget(backdrop(file.path));
    expect(find.byType(RawImage), findsNothing);
    geometry.value = position(0);
    await tester.pump();
    await until(() => sample() != null);
    final first = sample()!;
    expect((first.width, first.height), (128, 64));
    expect(find.byType(ImageFiltered), findsNothing);
    final left = await center();
    expect(left.r, greaterThan(left.b));
    geometry.value = position(864);
    await tester.pump();
    final middle = await center();
    geometry.value = position(1600);
    await tester.pump();
    final right = await center();
    expect(right.b, greaterThan(right.r));
    expect(
      middle.r - middle.b,
      inExclusiveRange(right.r - right.b, left.r - left.b),
    );
    await tester.pumpWidget(backdrop(file.path, dark: true));
    expect(sample(), same(first));
    expect((await center()).b, lessThan(0.5));
    await tester.pumpWidget(backdrop(file.path, active: false));
    await tester.pumpAndSettle();
    expect(await center(), const Color(0xfff3f3f3));
    geometry.value = position(0, height: 1536);
    await tester.pumpWidget(backdrop(file.path));
    await until(() => sample()?.height == 96);
    expect(first.debugDisposed, isTrue);
    final last = sample()!;
    await tester.pumpWidget(backdrop('${dir.path}/missing.png'));
    await until(() => sample() == null);
    expect(last.debugDisposed, isTrue);
    expect(await center(), const Color(0xfff3f3f3));
    await tester.pumpWidget(backdrop(file.path));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });
}
