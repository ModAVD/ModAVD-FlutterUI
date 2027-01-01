import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modavd_fluent/backend.dart';
import 'package:modavd_fluent/features/classic/state/classic_store.dart';
import 'package:modavd_fluent/model.dart';

const _root = r'C:\ClassicLoopback';
String get _token => 'c' * 64;

Json _state(int port) => {
  'root': _root,
  'pid': 1,
  'port': port,
  'url': 'http://127.0.0.1:$port/',
  'token': _token,
};

void main() {
  test('fragmented screenshots respect byte limits, layout and cancellation', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final b = Backend.forLoopback(
      Session.parse(_root, _state(server.port), windows: true),
      () async => true,
    );
    const size = 512 * 256;
    final body = Uint8List.fromList(List.generate(size, (i) => i % 251));
    final halfSent = Completer<void>(), finish = Completer<void>();
    final sub = server.listen((req) async {
      final route = req.uri.queryParameters['after'];
      final res = req.response..bufferOutput = false;
      res.headers.contentType = ContentType.binary;
      res.headers.set('X-Shot-Width', '128');
      res.headers.set('X-Shot-Height', '256');
      res.headers.set('X-Shot-Stride', '512');
      res.headers.set('X-Shot-Rotation', '90');
      res.headers.set('X-Shot-Frame', 'fresh');
      if (route == 'fixed') res.contentLength = size;
      try {
        for (var i = 0; i < size; i += 16384) {
          res.add(Uint8List.sublistView(body, i, i + 16384));
          await res.flush();
          if (route == 'short' && i == 32768) break;
          if (route == 'cancel' && i == 49152) {
            halfSent.complete();
            await finish.future;
            break;
          }
        }
        if (route == 'extra') res.add([99]);
        await res.close();
      } on IOException {
        // An intentionally cancelled or over-budget read can close the socket.
      }
    });
    addTearDown(() async {
      if (!finish.isCompleted) finish.complete();
      b.close();
      await sub.cancel();
      await server.close(force: true);
    });
    final abort = Completer<void>();
    final streamed = await b.captureLive(0, abort.future, null);
    expect(streamed.data, body);
    expect(streamed.turns, -1);
    final fixed = await b.captureClassicLive(0, abort.future, 'fixed');
    expect(fixed.data, body);
    Matcher fault(ManagerFault fault) => throwsA(
      isA<Problem>().having((p) => p.fault, 'fault', fault),
    );
    await expectLater(
      b.captureClassicLive(0, abort.future, 'short'),
      fault(ManagerFault.unsupportedSnapshot),
    );
    await expectLater(
      b.captureLive(0, abort.future, 'extra'),
      fault(ManagerFault.responseTooLarge),
    );
    final oversized = await b.getBinary(
      '/instances/0/screenshot',
      query: {'after': 'extra'},
      maxBytes: size + 1,
    );
    expect(oversized.bytes.length, size + 1);
    expect(oversized.bytes.last, 99);
    expect(Uint8List.sublistView(oversized.bytes, 0, size), body);
    final canceled = b.captureClassicLive(0, abort.future, 'cancel');
    await halfSent.future.timeout(const Duration(seconds: 2));
    abort.complete();
    await expectLater(canceled.timeout(const Duration(seconds: 2)), throwsA(isNot(isA<TimeoutException>())));
  });

  test('Backend HTTP helpers: getBinary, postBytes, postMultipartFiles, delete, put, patch, query lists', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final b = Backend.forLoopback(
      Session.parse(_root, _state(server.port), windows: true),
      () async => true,
    );
    addTearDown(() async {
      b.close();
      await server.close(force: true);
    });

    final requests = <({String method, String path, Uri uri, String contentType, List<int> body})>[];
    final sub = server.listen((req) async {
      final bytes = await req.fold<List<int>>(<int>[], (acc, chunk) => acc..addAll(chunk));
      requests.add((
        method: req.method,
        path: req.uri.path,
        uri: req.uri,
        contentType: req.headers.contentType?.toString() ?? '',
        body: bytes,
      ));

      if (req.uri.path == '/api/app-icons/abc.png') {
        req.response.statusCode = 200;
        req.response.add([137, 80, 78, 71]);
        await req.response.close();
        return;
      }
      if (req.uri.path == '/api/instances/0/screenshot' &&
          req.uri.queryParameters['format'] == 'thumbnail') {
        if (req.uri.queryParameters['after'] == 'tok1') {
          req.response.statusCode = 204;
          await req.response.close();
          return;
        }
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType('image', 'png');
        req.response.headers.set('X-Shot-Frame', 'tok2');
        req.response.add([
          0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
          0, 0, 0, 0x0D, 0x49, 0x48, 0x44, 0x52,
          0, 0, 0, 1, 0, 0, 0, 1, 8, 2, 0, 0, 0,
          0, 0, 0, 0,
        ]);
        await req.response.close();
        return;
      }
      if (req.uri.path == '/api/instances/0/screenshot') {
        req.response.statusCode = 200;
        req.response.headers.contentType =
            ContentType('application', 'octet-stream');
        req.response.headers.set('X-Shot-Frame', 'live1');
        req.response.headers.set('X-Shot-Width', '2');
        req.response.headers.set('X-Shot-Height', '2');
        req.response.headers.set('X-Shot-Stride', '8');
        req.response.headers.set('X-Shot-Rotation', '0');
        req.response.headers.set('X-Shot-Layout', 'landscape');
        req.response.add(List<int>.filled(16, 255));
        await req.response.close();
        return;
      }
      if (req.uri.path == '/api/instances/0/keymap/vendor-draft') {
        req.response.statusCode = 200;
        req.response.add([9, 8, 7]);
        await req.response.close();
        return;
      }
      req.response.statusCode = 200;
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({'ok': true}));
      await req.response.close();
    });
    addTearDown(sub.cancel);

    // Dotted app-icons path works without routeUnsupported
    final icon = await b.getAppIcon('abc.png');
    expect(icon.statusCode, 200);
    expect(icon.bytes, [137, 80, 78, 71]);

    // Dotted non-icon non-install-new path still rejected
    expect(
      () => b.get('/a.b/c.d'),
      throwsA(isA<Problem>().having((e) => e.fault, 'fault', ManagerFault.routeUnsupported)),
    );

    // DELETE sends JSON {} by default
    await b.detachWindow(0);
    expect(requests.last.method, 'DELETE');
    expect(utf8.decode(requests.last.body), '{}');

    // PUT & PATCH
    await b.putTheme(preference: 'dark', color: 'amber');
    expect(requests.last.method, 'PUT');
    expect(jsonDecode(utf8.decode(requests.last.body)), {'preference': 'dark', 'color': 'amber'});

    await b.patch('/instances/0', {'cpu': 8});
    expect(requests.last.method, 'PATCH');

    // postBytes + Iterable<String> repeated query params (?rewrite=1&rewrite=2)
    final draftBytes = await b.createVendorDraft(
      0,
      vendor: 'ldplayer',
      rotation: 0,
      draftHash: 'h1',
      rewrite: const [1, 2],
      bytes: Uint8List.fromList([4, 5]),
    );
    expect(draftBytes, [9, 8, 7]);
    expect(requests.last.uri.queryParametersAll['rewrite'], ['1', '2']);

    // Multipart upload with XFile temp file & fallback
    final tmpDir = await Directory.systemTemp.createTemp('classic-upload-');
    final tmpFile = await File('${tmpDir.path}${Platform.pathSeparator}mod.zip')
        .writeAsBytes([11, 22]);
    addTearDown(() => tmpDir.delete(recursive: true));
    await b.installKsuModules(0, [XFile(tmpFile.path)]);
    expect(requests.last.contentType, contains('multipart/form-data'));
    expect(utf8.decode(requests.last.body, allowMalformed: true), contains('mod.zip'));

    // Live capture + layout + thumbnail 200 / 204
    final live = await b.captureClassicLive(0, Completer<void>().future, null);
    expect(live.id, 'live1');
    expect(live.layout, 'landscape');
    expect(live.data!.length, 16);

    final thumb200 = await b.classicThumbnailFrame(0, Completer<void>().future, edge: 360);
    expect(thumb200.frame, 'tok2');
    expect(thumb200.png!.take(4).toList(), [0x89, 0x50, 0x4E, 0x47]);
    expect(thumb200.offline, isFalse);

    final thumb204 = await b.classicThumbnailFrame(0, Completer<void>().future, after: 'tok1');
    expect(thumb204.png, isNull);
    expect(thumb204.frame, 'tok1');
    expect(thumb204.offline, isFalse);

    // Touch / Typing helpers
    await b.sendClassicTouch(0, 'landscape', const [
      {'id': 1, 'down': true, 'x': 0.5, 'y': 0.5},
    ]);
    expect(requests.last.path, '/api/instances/0/input');

    await b.sendClassicTyping(0, const [
      {'op': 'text', 'text': 'hi'},
    ]);
    expect(requests.last.path, '/api/instances/0/input');
    expect(jsonDecode(utf8.decode(requests.last.body)), {
      'type': 'typing',
      'ops': [
        {'op': 'text', 'text': 'hi'},
      ],
    });

    await b.sendClassicTypingEnd(0);
    expect(requests.last.path, '/api/instances/0/input');
    expect(jsonDecode(utf8.decode(requests.last.body)), {
      'type': 'typing_end',
    });
  });

  test('Manager handles apps SSE event, structuredLogs cap, themeColor, listSnapshot, and pageState', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final session = Session.parse(_root, _state(server.port), windows: true);
    final b = Backend.forLoopback(session, () async => true);
    HttpResponse? sseRes;
    var putPageStateCalls = 0;
    Json? savedPageState;

    final sub = server.listen((req) async {
      if (req.uri.path == '/api/info') {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({
          'api_version': 1,
          'version': '2.10.0',
          'platform': 'windows',
          'arch': 'amd64',
          'root': {'root': _root},
        }));
        await req.response.close();
        return;
      }
      if (req.uri.path == '/api/instances') {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({
          'root': _root,
          'host_memory': {'total_mb': 16384, 'free_mb': 8192},
          'instances': const [],
        }));
        await req.response.close();
        return;
      }
      if (req.uri.path == '/api/jobs') {
        req.response.headers.contentType = ContentType.json;
        req.response.write('{"jobs":[]}');
        await req.response.close();
        return;
      }
      if (req.uri.path == '/api/theme') {
        if (req.method == 'PUT') {
          final raw = await utf8.decoder.bind(req).join();
          req.response.headers.contentType = ContentType.json;
          req.response.write(raw);
          await req.response.close();
          return;
        }
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({'preference': 'light', 'color': 'sea'}));
        await req.response.close();
        return;
      }
      if (req.uri.path == '/api/locale') {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({'preference': 'en', 'effective': 'en'}));
        await req.response.close();
        return;
      }
      if (req.uri.path == '/api/page-state') {
        if (req.method == 'PUT') {
          putPageStateCalls++;
          savedPageState = jsonDecode(await utf8.decoder.bind(req).join()) as Json;
        }
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({
          'seen': ['job:1@now'],
          'preview_fps': 30,
          'apps': {'0': ['com.example.app']},
        }));
        await req.response.close();
        return;
      }
      if (req.uri.path == '/api/events') {
        sseRes = req.response;
        req.response.bufferOutput = false;
        req.response.headers.contentType = ContentType('text', 'event-stream', charset: 'utf-8');
        req.response.write(':ok\r\n\r\n');
        await req.response.flush();
        return;
      }
      req.response.statusCode = 200;
      req.response.headers.contentType = ContentType.json;
      req.response.write('{}');
      await req.response.close();
    });

    final manager = Manager.withTransport(
      (_) => b,
      reconnectTimeout: const Duration(seconds: 5),
      reconnectPollInterval: const Duration(milliseconds: 20),
    );
    addTearDown(() async {
      manager.dispose();
      b.close();
      await sseRes?.close();
      await sub.cancel();
      await server.close(force: true);
    });

    await manager.connectSession(() async => session);
    final liveReady = Completer<void>();
    void onManager() {
      if (manager.live && !liveReady.isCompleted) liveReady.complete();
    }
    manager.addListener(onManager);
    onManager();
    await liveReady.future.timeout(const Duration(seconds: 3));
    manager.removeListener(onManager);
    expect(manager.listSnapshot['host_memory'], {'total_mb': 16384, 'free_mb': 8192});
    expect(manager.themeColor.value, 'sea');

    // ClassicStore loads pageState
    final store = ClassicStore(manager);
    addTearDown(store.dispose);
    await store.loadPageState();
    expect(store.previewFps, 30);
    expect(store.chosenApps(0), ['com.example.app']);
    expect(store.isSeen('job:1@now'), isTrue);

    await manager.writeThemeColor('amber');
    expect(manager.themeColor.value, 'amber');

    // Verify SSE `apps` and `log` events (including 600-entry cap / 100-entry splice)
    final appsEvent = Completer<int?>();
    final appsSub = manager.appsChanges.listen((idx) {
      if (!appsEvent.isCompleted) appsEvent.complete(idx);
    });
    addTearDown(appsSub.cancel);

    sseRes!.write('event: apps\r\ndata: {"index": 2}\r\n\r\n');
    await sseRes!.flush();
    expect(await appsEvent.future.timeout(const Duration(seconds: 3)), 2);

    final revision = manager.logRevision.value;
    for (var i = 0; i < 605; i++) {
      sseRes!.write('event: log\r\ndata: {"time":"t$i","level":"info","msg":"m$i"}\r\n\r\n');
    }
    await sseRes!.flush();
    Future<void> awaitLogs(int target) async {
      final done = Completer<void>();
      void check() {
        if (manager.logRevision.value >= target && !done.isCompleted) done.complete();
      }
      manager.logRevision.addListener(check);
      try {
        check();
        await done.future.timeout(const Duration(seconds: 5));
      } finally {
        manager.logRevision.removeListener(check);
      }
    }
    await awaitLogs(revision + 605);
    expect(manager.structuredLogs.length, 505);
    expect(manager.structuredLogs.first.msg, 'm100');

    final previous = manager.structuredLogs;
    final big = '行' * 80000;
    for (var i = 0; i < 8; i++) {
      final log = jsonEncode({'msg': '$i $big Bearer secret-$i'});
      sseRes!.write('event: log\ndata: $log\n\n');
    }
    final large = jsonEncode({'msg': '${'=' * 131070}🚀${'z' * 3000}'});
    sseRes!.write('event: log\ndata: $large\n\n');
    await sseRes!.flush();
    await awaitLogs(revision + 614);
    final retained = manager.structuredLogs;
    expect(previous.first.msg, 'm100');
    expect(retained.length, inInclusiveRange(2, 6));
    expect(retained.fold<int>(0, (n, e) => n + e.msg.length), lessThanOrEqualTo(512 << 10));
    expect(retained.last.msg, endsWith('…'));
    expect(retained.last.msg.runes, isNot(contains(0xd83d)));
    expect(retained[retained.length - 2].msg, endsWith('[***]'));
    expect(retained.any((e) => e.msg.contains('secret-')), isFalse);
    expect(manager.logs.join(), isNot(contains('secret-')));

    // putPageState round-trip
    await manager.putPageState({'fps': 60});
    expect(putPageStateCalls, 1);
    expect(savedPageState, {'fps': 60});
  });
}
