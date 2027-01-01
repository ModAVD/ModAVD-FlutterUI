part of 'windows_frame_bench.dart';

// A full-size portrait PNG also exercises managers which return an unscaled
// picture. Fresh buffers model the ownership of independent HTTP responses.
Future<Uint8List> fixturePng() async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  for (var i = 0; i < 20; i++) {
    canvas.drawRect(
      Rect.fromLTWH(0, 96.0 * i, 1080, 96),
      Paint()..color = Color(0xff141412 + i * 0x060808),
    );
  }
  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(1080, 1920);
    try {
      return Uint8List.sublistView(
        (await image.toByteData(format: ui.ImageByteFormat.png))!,
      );
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}

final class _ClassicFixture extends FrameFixture {
  _ClassicFixture(super.image) {
    setThemeStyle(ModAvdThemeStyle.classic);
    info['live_screenshots'] = true;
    instances = instances
        .take(4)
        .map(
          (item) => {
            ...item,
            'status': 'online',
            'running': true,
            'booted': true,
            'pid': 100 + (item['index'] as int),
          },
        )
        .toList();
    listSnapshot = {'instances': instances};
  }

  late final source = _ClassicSource(this);

  @override
  Backend get api => source;

  @override
  void dispose() {
    source.close();
    super.dispose();
  }

  Future<void> exercise(WidgetsBinding binding, Phase measure) async {
    Future<void> wait(int ms) =>
        Future<void>.delayed(Duration(milliseconds: ms));
    ClassicDeskView? desk;
    void findDesk(Element e) {
      if (e.widget case final ClassicDeskView d) {
        desk = d;
      } else {
        e.visitChildren(findDesk);
      }
    }

    binding.rootElement!.visitChildren(findDesk);
    final zoom = desk!.zoomController;
    await wait(900);
    if (initial != instances.length) throw StateError('Missing thumbnails');
    await measure('cardsStill', () => wait(3200));
    await measure('logNotifications', () async {
      for (var i = 0; i < 40; i++) {
        logRevision.value++;
        await wait(50);
      }
    });
    zoom.zoomIn(0);
    await wait(1000);
    if (source.rawPictures == 0) throw StateError('Missing zoom frame');
    await measure('zoomStill', () => wait(3200));
    await measure('zoomMotion', () async {
      // Count the same number of new pictures even on slower machines.
      source.remaining = 45;
      while (source.remaining > 0) {
        await wait(20);
      }
      await wait(200);
    });
    zoom.zoomOut();
    await wait(1000);
    await measure('cardsRestored', () => wait(2500));

    source.icon = Uint8List.sublistView(
      await rootBundle.load('assets/modavd-icon-256.png'),
    );
    await measure('appsOpen', () async {
      desk!.paneController.openPane(
        const ClassicPaneLocation(id: 0, page: 'apps'),
      );
      await wait(1800);
    });
    if (source.iconReads == 0) throw StateError('Missing application icons');
    ScrollPosition? position;
    void findScroll(Element e) {
      if (e case StatefulElement(state: final ScrollableState scroller)) {
        position ??= scroller.position;
      } else {
        e.visitChildren(findScroll);
      }
    }

    void findApps(Element e) {
      e.visitChildren(e.widget is ClassicPaneApps ? findScroll : findApps);
    }

    binding.rootElement!.visitChildren(findApps);
    if (position == null || position!.maxScrollExtent < 2400) {
      throw StateError('Incomplete application list');
    }
    await measure('appsScroll', () async {
      await position!.animateTo(
        2400,
        duration: const Duration(seconds: 2),
        curve: Curves.linear,
      );
      await wait(250);
    });
    desk!.paneController.closePane(restoreFocus: false);
    await wait(800);
  }
}

final class _ClassicSource extends Backend {
  _ClassicSource(this.fixture)
    : super(
        Session.parse('cards-fixture', {
          'root': 'cards-fixture',
          'pid': 1,
          'port': 1,
          'url': 'http://127.0.0.1:1/',
          'token': List.filled(64, '0').join(),
        }),
      );

  final _ClassicFixture fixture;
  int remaining = 0, rawPictures = 0, iconReads = 0;
  Uint8List? icon;

  @override
  Future<dynamic> request(
    String method,
    String route, {
    Object? body,
    Json? query,
    List<String>? files,
    String field = 'file',
    Uint8List? raw,
    bool binary = false,
    bool plain = false,
  }) async {
    if (method != 'GET') throw UnsupportedError('Read-only fixture');
    if (route == '/instances/0/apps' && icon != null) {
      return {
        'at': 'sample',
        'apps': [
          for (var i = 0; i < 240; i++)
            {
              'name': 'App $i',
              'package': 'sample.app$i',
              'icon': 'sample$i.png',
              'system': false,
            },
        ],
      };
    }
    if (route == '/page-state') {
      return {
        'layout': {'mode': 'free'},
      };
    }
    return <String, dynamic>{};
  }

  @override
  Future<({int statusCode, Uint8List bytes, Map<String, String> headers})>
  getBinary(
    String route, {
    Json? query,
    Future<void>? abort,
    Duration timeout = const Duration(seconds: 90),
    int maxBytes = 32 << 20,
    String? accept,
  }) async {
    if (route.startsWith('/app-icons/') && icon != null) {
      iconReads++;
      return (
        statusCode: 200,
        bytes: Uint8List.fromList(icon!),
        headers: const {'content-type': 'image/png'},
      );
    }
    if (!route.endsWith('/screenshot')) {
      throw UnsupportedError('Read-only fixture');
    }
    final raw = query?['format'] == 'rgba';
    if (query?['after'] != null && !(raw && remaining > 0)) {
      fixture.unchanged++;
      return (
        statusCode: 204,
        bytes: Uint8List(0),
        headers: const <String, String>{},
      );
    }
    fixture.initial++;
    if (!raw) {
      return (
        statusCode: 200,
        bytes: Uint8List.fromList(fixture.image),
        headers: const {'content-type': 'image/png', 'x-shot-frame': 'still'},
      );
    }
    if (remaining > 0) remaining--;
    rawPictures++;
    final bytes = Uint8List(1080 * 1920 * 4);
    Uint32List.view(
      bytes.buffer,
    ).fillRange(0, 1080 * 1920, 0xff634000 + rawPictures % 256);
    return (
      statusCode: 200,
      bytes: bytes,
      headers: {
        'content-type': 'application/octet-stream',
        'x-shot-frame': 'live-$rawPictures',
        'x-shot-width': '1080',
        'x-shot-height': '1920',
        'x-shot-stride': '4320',
        'x-shot-rotation': '0',
        'x-shot-layout': 'portrait',
      },
    );
  }
}

// Unique mounted RGBA surfaces, independent of whether the engine stores the
// pixels on the CPU or GPU. This is not the process working set.
int _mountedImageBytes(WidgetsBinding binding) {
  final images = <ui.Image>[];
  void visit(Element e) {
    final render = e is RenderObjectElement ? e.renderObject : null;
    if (render case RenderImage(:final image?)) {
      if (!images.any(image.isCloneOf)) images.add(image);
    }
    e.visitChildren(visit);
  }

  binding.rootElement!.visitChildren(visit);
  return images.fold<int>(0, (n, i) => n + i.width * i.height * 4);
}
