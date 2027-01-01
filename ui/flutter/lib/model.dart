import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io' show FileSystemException;
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'backend.dart';
import 'brand.dart';
import 'features/instances/gallery_source.dart';
import 'application/manager_actions.dart';
export 'application/manager_actions.dart';

import 'domain/manager_launch.dart';
import 'domain/manager_update.dart';
import 'domain/instance_state.dart';
import 'domain/host_gpu.dart';
import 'domain/jobs.dart';
import 'transport/view_preference.dart';
export 'domain/engine_resources.dart';
export 'domain/host_gpu.dart';
export 'domain/jobs.dart';
export 'domain/proxy_state.dart';
export 'domain/instance_state.dart';

/// The connected manager owns its per-user settings. The disconnected
/// welcome screen can have its own client-only defaults.
typedef UiPreferences = ({
  String? theme,
  String? languageChoice,
  String? language,
  String? systemLanguage,
});
typedef ManagerLogEntry = ({
  String time,
  String level,
  String msg,
  String jobId,
});
const UiPreferences emptyUiPreferences = (
  theme: null,
  languageChoice: null,
  language: null,
  systemLanguage: null,
);

class Manager extends ChangeNotifier implements GallerySource {
  void notifyChanged() => notifyListeners();
  Manager({
    ManagerLaunch launch = const ManagerLaunch(),
    Backend Function(Session)? openBackend,
    Future<Session?> Function(String root)? reopenSession,
    Duration? reconnectTimeout,
    Duration? reconnectPollInterval,
  }) : entry = launch,
       _openBackend = openBackend ?? Backend.new,
       _reopenSession = reopenSession ?? Session.findForRoot,
       _reconnectTimeout = reconnectTimeout ?? const Duration(minutes: 3),
       _reconnectPollInterval =
           reconnectPollInterval ?? const Duration(seconds: 2);

  Manager.forLaunch(this.entry)
    : _openBackend = Backend.new,
      _reopenSession = Session.findForRoot,
      _reconnectTimeout = const Duration(minutes: 3),
      _reconnectPollInterval = const Duration(seconds: 2);

  @visibleForTesting
  Manager.withTransport(
    this._openBackend, {
    Future<Session?> Function(String root)? reopenSession,
    Duration? reconnectTimeout,
    Duration? reconnectPollInterval,
  }) : entry = const ManagerLaunch(),
       _reopenSession = reopenSession ?? ((_) async => null),
       _reconnectTimeout = reconnectTimeout ?? const Duration(seconds: 1),
       _reconnectPollInterval =
           reconnectPollInterval ?? const Duration(milliseconds: 50);

  ClientFiles? welcomeFiles;

  void loadWelcome(ClientFiles files) {
    welcomeFiles = files;
    final saved = files.appearance();
    uiPreferences.value = (
      theme: saved.theme,
      languageChoice: saved.language,
      language: saved.language,
      systemLanguage: null,
    );
    themeStyle.value = ModAvdThemeStyle.parse(files.themeStyle());
  }

  final Backend Function(Session) _openBackend;
  final Future<Session?> Function(String root) _reopenSession;
  final Duration _reconnectTimeout;
  final Duration _reconnectPollInterval;
  final ManagerLaunch entry;
  Backend? _api;
  Backend get api =>
      _api ?? (throw const Problem.local(ManagerFault.connectFirst));
  @override
  Object get sessionKey => _api ?? this;

  // On macOS the Manager advertises this only for a configured NextDisplay.
  bool get gameSessions => info['game_sessions'] == true;

  // Older Managers only advertise game_sessions. Respect per-instance
  // restrictions when the Manager also supplies them.
  bool canShowWindow(Json row) =>
      gameSessions && obj(row['engine_caps'])['window_show'] != false;
  bool canDetachWindow(Json row) =>
      gameSessions && obj(row['engine_caps'])['window_detach'] != false;

  ManagerActions get actions {
    final epoch = _epoch;
    final owner = sessionKey;
    return ManagerActions(
      owner: owner,
      backend: api,
      ownsSession: () => epoch == _epoch && identical(owner, sessionKey),
      ready: () => live && !expired,
      reconcile: (job, source) => saveJob(job, source: source),
    );
  }

  Future<Uint8List> preview(int index, Future<void> canceled) =>
      api.thumbnail(index, canceled);
  @override
  Future<PreviewFrame> galleryFrame(
    int index,
    Future<void> canceled, {
    String? after,
  }) => api.galleryFrame(index, canceled, after: after);
  @override
  Future<Uint8List> captureManually(int index) => api.captureManually(index);
  @override
  InstancePower power(Json row) => powerState(row, jobs);

  @override
  InstanceActivity? activityFor(Json row, InstancePower value) =>
      activityForInstance(row, value, jobs);

  Json info = {}, proxy = {}, listSnapshot = {};
  UpdateStatus? update;
  Json get root => obj(info['root']);
  bool get hostGpuSupported => info['host_gpu_supported'] == true;
  HostGpuCatalog? hostGpus;
  Object? hostGpuIssue;
  bool hostGpuLoading = false;
  bool _hostGpuUnsupported = false;
  DateTime? _hostGpuCheckedAt;
  Future<void>? _hostGpuRefresh;

  // Only a short debounce for reopening the editor, not a cache lifetime.
  @visibleForTesting
  Duration hostGpuRefreshInterval = const Duration(seconds: 30);

  bool get hostGpuVisible =>
      hostGpuSupported && !_hostGpuUnsupported && hostGpus?.supported != false;
  @override
  String get installationRoot => val(root['root']);
  String? get connectedRoot => _connectedRoot;
  String? _connectedRoot;
  bool get connected => _api != null;
  bool connecting = false, expired = false;
  @override
  bool live = false;
  Object? issue;
  List<Json> instances = [], jobs = [];
  final uiPreferences = ValueNotifier<UiPreferences>(emptyUiPreferences);
  final themeStyle = ValueNotifier<ModAvdThemeStyle>(ModAvdThemeStyle.fluent);
  final themeColor = ValueNotifier<String>('');
  final appsRevision = ValueNotifier<int>(0);
  int? lastAppsChangedIndex;
  final _appsChanged = StreamController<int?>.broadcast();
  Stream<int?> get appsChanges => _appsChanged.stream;
  int _themeRevision = 0, _languageRevision = 0;

  // Each theme keeps its own layout. Both workspaces use the same session.
  ClientFiles? _layoutFiles;
  Map<String, bool> _workspaceLayouts = {};

  void loadWorkspaceLayouts(ClientFiles files) {
    _layoutFiles = files;
    _workspaceLayouts = files.workspaceLayouts();
  }

  bool get cardWorkspace =>
      _workspaceLayouts[themeStyle.value.storageKey] ??
      themeStyle.value == ModAvdThemeStyle.classic;

  void setCardWorkspace(bool cards) {
    if (cardWorkspace == cards) return;
    _workspaceLayouts[themeStyle.value.storageKey] = cards;
    try {
      _layoutFiles?.saveWorkspaceLayouts(_workspaceLayouts);
    } on FileSystemException {
      // Keep the selection for this session on read-only profiles.
    }
    notifyChanged();
  }

  void setThemeStyle(ModAvdThemeStyle style) {
    if (themeStyle.value == style) return;
    themeStyle.value = style;
  }
  final logRevision = ValueNotifier<int>(0);
  final _explorerRevision = ValueNotifier<int>(0);

  /// The explorer consumes lifecycle, instance and creation state, but not
  /// download byte counts, proxy marks or updater metadata. Other listeners
  /// still receive the full feed, including while the explorer is visible.
  Listenable get explorerChanges => _explorerRevision;

  @override
  @protected
  void notifyListeners({bool explorer = true}) {
    if (explorer) _explorerRevision.value++;
    super.notifyListeners();
  }

  @override
  final ValueNotifier<bool> viewSuspended = ValueNotifier<bool>(false);
  final _logs = ListQueue<List<int>>(80);
  // The event stream allows large messages. Bound both row count and text
  // (at most 1 MiB of UTF-16) without charging short messages a fixed quota.
  static const _logTextBudget = 512 << 10;
  final _structuredLogs = ListQueue<ManagerLogEntry>();
  int _logUnits = 0;
  int _logBytes = 0;
  Iterable<String> get logs =>
      _logs.map((line) => utf8.decode(line, allowMalformed: true));
  List<ManagerLogEntry> get structuredLogs =>
      List.unmodifiable(_structuredLogs);
  int _epoch = 0, _listSeq = 0, _jobsSeq = 0, _feedEpoch = 0;
  Completer<void>? _abortFeed;
  bool _viewSuspended = false;
  int get running => instances
      .where(
        (e) =>
            e['running'] == true &&
            e['status'] == 'online' &&
            e['booted'] == true,
      )
      .length;
  int get pending => jobs.where((e) => JobSnapshot(e).active).length;
  String get manualSdkAdvice => val(root['manual_sdk_advice']);
  bool get next => rows(root['engines']).any((x) => x['kind'] == 'next');
  static UiPreferences _appearanceValues(
    UiPreferences old, {
    Json? theme,
    Json? locale,
  }) {
    final t = theme?['preference'], preferred = locale?['preference'];
    final active = locale?['language'], system = locale?['system'];
    return (
      theme: const {'system', 'light', 'dark'}.contains(t)
          ? t as String
          : old.theme,
      languageChoice: preferred is String && preferred.isNotEmpty
          ? preferred
          : old.languageChoice,
      language: active is String && active.isNotEmpty ? active : old.language,
      systemLanguage: system is String && system.isNotEmpty
          ? system
          : old.systemLanguage,
    );
  }

  Future<void> refreshUiPreferences() async {
    final b = _api;
    if (b == null || expired) return;
    final tr = ++_themeRevision, lr = ++_languageRevision;
    Future<Json?> read(String route) async {
      try {
        return await b.get(route);
      } on Object {
        return null;
      }
    }

    final results = await Future.wait([read('/theme'), read('/locale')]);
    if (b != _api || expired) return;
    final themeRes = tr == _themeRevision ? results[0] : null;
    uiPreferences.value = _appearanceValues(
      uiPreferences.value,
      theme: themeRes,
      locale: lr == _languageRevision ? results[1] : null,
    );
    if (themeRes != null && themeRes.containsKey('color')) {
      themeColor.value = val(themeRes['color']);
    }
  }

  Future<void> writeTheme(String value) async {
    if (!const {'system', 'light', 'dark'}.contains(value)) return;
    if (!live || expired) {
      throw const Problem.local(ManagerFault.reconnectToChange);
    }
    final b = api;
    final r = ++_themeRevision;
    final result = obj(
      await b.request('PUT', '/theme', body: {'preference': value}),
    );
    if (b != _api || r != _themeRevision) return;
    uiPreferences.value = _appearanceValues(uiPreferences.value, theme: result);
    if (result.containsKey('color')) {
      themeColor.value = val(result['color']);
    }
  }

  Future<void> writeThemeColor(String color) async {
    if (!live || expired) {
      throw const Problem.local(ManagerFault.reconnectToChange);
    }
    final b = api;
    final r = ++_themeRevision;
    final result = obj(
      await b.request('PUT', '/theme', body: {'color': color}),
    );
    if (b != _api || r != _themeRevision) return;
    uiPreferences.value = _appearanceValues(uiPreferences.value, theme: result);
    themeColor.value = val(result['color'], color);
  }

  Future<Json> getPageState() async {
    if (!connected) {
      throw const Problem.local(ManagerFault.connectFirst);
    }
    return api.getPageState();
  }

  Future<Json> putPageState(Json patch) async {
    if (!live || expired) {
      throw const Problem.local(ManagerFault.reconnectToChange);
    }
    return api.putPageState(patch);
  }

  Future<void> writeLanguage(String value) async {
    if (!const {'auto', 'zh-CN', 'en'}.contains(value)) return;
    if (!live || expired) {
      throw const Problem.local(ManagerFault.reconnectToChange);
    }
    final b = api;
    final r = ++_languageRevision;
    final result = obj(
      await b.request('PUT', '/locale', body: {'preference': value}),
    );
    if (b != _api || r != _languageRevision) return;
    uiPreferences.value = _appearanceValues(
      uiPreferences.value,
      locale: result,
    );
  }

  // Runtime cache and event-feed management are separate from the authenticated
  // session. Commands/jobs stay on the same backend and never get replayed.
  void setViewSuspended(bool paused) {
    if (_viewSuspended == paused) return;
    _viewSuspended = paused;
    viewSuspended.value = paused;
    _syncFeed();
    if (!paused) {
      // Surface changes accumulated while a pending job kept the feed alive.
      notifyListeners();
    }
  }

  void _syncFeed() {
    final backend = _api;
    if (backend == null || connecting || expired) return;
    if (_viewSuspended && pending == 0) {
      if (_abortFeed != null) _stopFeed();
      live = false;
    } else if (_abortFeed == null) {
      // The HTTP receipt may have arrived after the window was minimized.
      // Drain only this session's work, then suspend the idle feed again.
      _startFeed(backend, _epoch);
    }
  }

  void _stopFeed() {
    _feedEpoch++;
    _abortFeed?.complete();
    _abortFeed = null;
  }

  void _startFeed(Backend b, int epoch) {
    final id = ++_feedEpoch;
    final abort = _abortFeed = Completer<void>();
    unawaited(_stream(b, epoch, id, abort.future));
  }

  static int _textLength(ManagerLogEntry e) =>
      e.time.length + e.level.length + e.msg.length + e.jobId.length;

  static String _logField(Object? field) {
    // Redact before clipping so a boundary cannot expose part of a token.
    final text = safe(val(field));
    const limit = _logTextBudget ~/ 4;
    if (text.length <= limit) return text;
    final end = (text.codeUnitAt(limit - 2) & 0xfc00) == 0xd800
        ? limit - 2
        : limit - 1;
    return '${text.substring(0, end)}…';
  }

  void _addLog(Json event) {
    final entry = (
      time: _logField(event['time']),
      level: _logField(event['level']),
      msg: _logField(event['msg']),
      jobId: _logField(event['job_id']),
    );
    _structuredLogs.addLast(entry);
    _logUnits += _textLength(entry);
    // Retain the previous 600-row / 100-row eviction behavior for small logs.
    var trim = _structuredLogs.length > 600 ? 100 : 0;
    while (trim > 0 || _logUnits > _logTextBudget) {
      _logUnits -= _textLength(_structuredLogs.removeFirst());
      trim--;
    }

    // The compact task log also redacts credentials spanning field boundaries.
    final text = safe('${entry.time}   ${entry.jobId}   ${entry.msg}');
    final bytes = utf8.encode(
      text.length <= 2048 ? text : String.fromCharCodes(text.runes.take(2048)),
    );
    while (_logs.isNotEmpty &&
        (_logs.length >= 80 || _logBytes + bytes.length > 65536)) {
      _logBytes -= _logs.removeLast().length;
    }
    _logs.addFirst(bytes);
    _logBytes += bytes.length;
    logRevision.value++;
  }

  static bool _sameJson(Object? a, Object? b) {
    if (identical(a, b) || a == b) return true;
    if (a is List && b is List && a.length == b.length) {
      for (var i = 0; i < a.length; i++) {
        if (!_sameJson(a[i], b[i])) return false;
      }
      return true;
    }
    if (a is Map && b is Map && a.length == b.length) {
      for (final key in a.keys) {
        if (!b.containsKey(key) || !_sameJson(a[key], b[key])) return false;
      }
      return true;
    }
    return false;
  }

  void disconnect() {
    _epoch++;
    _stopFeed();
    _api?.close();
    _api = null;
    _connectedRoot = null;
    if (welcomeFiles case final files?) loadWelcome(files);
    live = expired = connecting = false;
    issue = null;
    info = {};
    listSnapshot = {};
    update = null;
    proxy = {};
    instances = [];
    jobs = [];
    _resetHostGpus();
    themeColor.value = '';
    lastAppsChangedIndex = null;
    _structuredLogs.clear();
    _logUnits = 0;
    _logs.clear();
    _logBytes = 0;
    logRevision.value++;
    notifyListeners();
  }

  @override
  void dispose() {
    _epoch++;
    _stopFeed();
    uiPreferences.dispose();
    themeStyle.dispose();
    themeColor.dispose();
    appsRevision.dispose();
    unawaited(_appsChanged.close());
    logRevision.dispose();
    _explorerRevision.dispose();
    viewSuspended.dispose();
    _resetHostGpus();
    _api?.close();
    _api = null;
    super.dispose();
  }

  // An invalid transport payload is not an empty list. Retain the last good
  // rows and wait for the authenticated stream to resynchronize.
  static List<Json> _snapshot(Json response, String key) {
    final value = response[key];
    if (response.containsKey(key) && value == null) return [];
    if (value is! List ||
        value.any(
          (row) =>
              row is! Json ||
              (key == 'instances'
                  ? row['index'] is! int
                  : row['id'] is! String || row['state'] is! String),
        )) {
      throw Problem.local(
        key == 'instances'
            ? ManagerFault.invalidInstanceList
            : ManagerFault.invalidJsonResponse,
      );
    }
    return rows(value);
  }

  Future<void> connect(String path, {bool launch = true}) =>
      _connect(() => Session.open(path, launch: launch));

  Future<void> connectSession(Future<Session> Function() open) =>
      _connect(open);

  /// Relaunches and reconnects to the last connected installation root after
  /// a session timeout or manual manager exit.
  Future<void> reconnectCurrent({bool launch = true}) async {
    final target = _connectedRoot;
    if (target == null || target.isEmpty) {
      throw const Problem.local(ManagerFault.connectFirst);
    }
    await connect(target, launch: launch);
  }

  Future<void> _connect(Future<Session> Function() open) async {
    disconnect();
    final epoch = _epoch;
    connecting = true;
    notifyListeners();
    Backend? b;
    try {
      final session = await open();
      b = _openBackend(session);
      final header = await b.handshake();
      final list = await b.get('/instances');
      final task = await b.get('/jobs');
      if (epoch != _epoch) {
        b.close();
        return;
      }
      final initialInstances = _snapshot(list, 'instances');
      final initialJobs = _snapshot(task, 'jobs');
      _api = b;
      _connectedRoot = session.root;
      await refreshUiPreferences();
      if (epoch != _epoch || _api != b) return;
      info = header;
      listSnapshot = list;
      instances = initialInstances;
      jobs = JobLedger.merge([], initialJobs, JobSource.snapshot);
      if (!_viewSuspended || pending != 0) _startFeed(b, epoch);
    } catch (e) {
      b?.close();
      if (epoch == _epoch) issue = e;
      rethrow;
    } finally {
      if (epoch == _epoch) {
        connecting = false;
        notifyListeners();
      }
    }
  }

  Future<void> refresh() => _refresh();

  void _resetHostGpus() {
    hostGpus = null;
    hostGpuIssue = null;
    hostGpuLoading = false;
    _hostGpuUnsupported = false;
    _hostGpuCheckedAt = null;
    _hostGpuRefresh = null;
  }

  /// Refresh the host-level catalog without clearing the last good one.
  /// Concurrent callers share one request. Reopening the editor passes
  /// [revalidate] and silently refreshes after [hostGpuRefreshInterval];
  /// the backend owns its longer cache.
  Future<void> ensureHostGpus({bool revalidate = false}) {
    if (!connected || !hostGpuVisible) return Future<void>.value();
    final active = _hostGpuRefresh;
    if (active != null) return active;
    final cached = hostGpus;
    if (cached != null && cached.supported) {
      if (!revalidate) return Future<void>.value();
      final checked = _hostGpuCheckedAt;
      if (checked != null &&
          DateTime.now().difference(checked) < hostGpuRefreshInterval) {
        return Future<void>.value();
      }
    }
    final backend = api;
    final epoch = _epoch;
    final first = cached == null || !cached.supported;
    if (first) {
      hostGpuLoading = true;
      hostGpuIssue = null;
    }
    _hostGpuCheckedAt = DateTime.now();
    final request = _loadHostGpus(backend, epoch);
    _hostGpuRefresh = request;
    if (first) notifyListeners(explorer: false);
    return request;
  }

  bool _hostGpuCurrent(Backend backend, int epoch) =>
      epoch == _epoch && connected && identical(backend, api);

  Future<void> _loadHostGpus(Backend backend, int epoch) async {
    try {
      final response = await backend.get('/host-gpus');
      if (!_hostGpuCurrent(backend, epoch)) return;
      final catalog = HostGpuCatalog.read(response);
      if (catalog == null) {
        throw const Problem.local(ManagerFault.invalidJsonResponse);
      }
      if (catalog.supported) {
        hostGpus = catalog;
        hostGpuIssue = null;
      } else {
        _hideHostGpus();
      }
    } on Problem catch (error) {
      if (!_hostGpuCurrent(backend, epoch)) return;
      if (error.status == 404 || error.status == 405) {
        _hideHostGpus();
      } else if (hostGpus?.supported == true) {
        hostGpuIssue = null;
      } else {
        hostGpuIssue = error;
      }
    } catch (error) {
      if (!_hostGpuCurrent(backend, epoch)) return;
      if (hostGpus?.supported == true) {
        hostGpuIssue = null;
      } else {
        hostGpuIssue = error;
      }
    } finally {
      if (_hostGpuCurrent(backend, epoch)) {
        hostGpuLoading = false;
        _hostGpuRefresh = null;
        notifyListeners(explorer: false);
      }
    }
  }

  void _hideHostGpus() {
    _hostGpuUnsupported = true;
    hostGpus = null;
    hostGpuIssue = null;
    hostGpuLoading = false;
  }

  Future<void> _refresh({bool publish = true}) async {
    final b = api;
    final ls = ++_listSeq, js = ++_jobsSeq;
    final result = await Future.wait([b.get('/instances'), b.get('/jobs')]);
    if (b != _api) return;
    final incoming = ls == _listSeq ? _snapshot(result[0], 'instances') : null;
    final history = js == _jobsSeq ? _snapshot(result[1], 'jobs') : null;
    var changed = false;
    if (ls == _listSeq && !_sameJson(listSnapshot, result[0])) {
      listSnapshot = result[0];
      changed = true;
    }
    if (incoming != null && !_sameJson(instances, incoming)) {
      instances = incoming;
      changed = true;
    }
    if (history != null) {
      final merged = JobLedger.merge(jobs, history, JobSource.snapshot);
      if (!_sameJson(jobs, merged)) {
        jobs = merged;
        changed = true;
      }
    }
    _syncFeed();
    if (changed && publish && !_viewSuspended) notifyListeners();
  }

  /// Observe an accepted job on this session. Leaving the page abandons only
  /// the wait, never the server's job. A terminal event may precede HTTP 202.
  Future<JobSnapshot> waitForJob(
    JobSnapshot task, {
    required Future<void> cancel,
    Duration timeout = const Duration(minutes: 15),
  }) async {
    final epoch = _epoch;
    final owner = sessionKey;
    final done = Completer<JobSnapshot>();
    void stop() {
      if (!done.isCompleted) {
        done.completeError(
          const Problem.local(ManagerFault.instanceTargetChanged),
        );
      }
    }

    void update() {
      if (done.isCompleted) return;
      if (epoch != _epoch ||
          !identical(owner, sessionKey) ||
          !live ||
          expired) {
        return stop();
      }
      final row = jobs.where((j) => j['id'] == task.id).firstOrNull;
      final latest = row == null ? task : JobSnapshot(row);
      if (latest.kind != task.kind || latest.instance != task.instance) {
        return stop();
      }
      if (!latest.active) done.complete(latest);
    }

    final cancellation = cancel.asStream().listen((_) => stop());
    addListener(update);
    try {
      update();
      return await done.future.timeout(timeout);
    } finally {
      removeListener(update);
      await cancellation.cancel();
    }
  }

  JobSnapshot saveJob(Json job, {JobSource source = JobSource.acceptance}) {
    if (source == JobSource.event) {
      final slot = JobLedger.progressSlot(jobs, job);
      if (slot >= 0) {
        if (_sameJson(jobs[slot], job)) return JobSnapshot(jobs[slot]);
        _jobsSeq++;
        jobs = List<Json>.of(jobs)..[slot] = job;
        // Still active: the feed's suspension decision cannot have changed.
        if (!_viewSuspended) {
          notifyListeners(
            explorer: !const {
              'components',
              'update',
              'playstore-import',
              'ksu-import',
              'framegen-fetch',
            }.contains(job['kind']),
          );
        }
        return JobSnapshot(job);
      }
    }
    final next = JobLedger.merge(jobs, [job], source);
    final effective = JobSnapshot(
      next.where((row) => row['id'] == job['id']).firstOrNull ?? job,
    );
    if (_sameJson(next, jobs)) return effective;
    _jobsSeq++;
    jobs = next;
    _syncFeed();
    if (!_viewSuspended) notifyListeners();
    return effective;
  }

  /// Attempts to re-discover the manager state file (`ui-*.json`) after a
  /// disconnect, 401/403, or manager update restart (API v1 step 4).
  /// Never automatically relaunches the manager so a user-initiated exit is
  /// respected; returns the swapped [Backend] on success or null on timeout.
  Future<Backend?> _rediscoverBackend(
    int epoch,
    int id,
    Future<void> abort,
  ) async {
    final targetRoot = _connectedRoot;
    if (targetRoot == null || targetRoot.isEmpty) return null;
    final deadline = DateTime.now().add(_reconnectTimeout);
    bool current() => epoch == _epoch && id == _feedEpoch;

    while (current() && DateTime.now().isBefore(deadline)) {
      try {
        final nextSession = await _reopenSession(targetRoot);
        if (!current()) return null;
        if (nextSession != null) {
          final candidate = _openBackend(nextSession);
          try {
            final header = await candidate.handshake();
            if (!current()) {
              candidate.close();
              return null;
            }
            final previous = _api;
            _resetHostGpus();
            _api = candidate;
            info = header;
            expired = false;
            previous?.close();
            return candidate;
          } catch (_) {
            candidate.close();
          }
        }
      } catch (_) {
        // State file may not be ready yet during an update handoff.
      }
      if (!current()) return null;
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) break;
      final wait = remaining < _reconnectPollInterval
          ? remaining
          : _reconnectPollInterval;
      await Future.any([abort, Future<void>.delayed(wait)]);
    }
    return null;
  }

  Future<void> _stream(Backend b, int epoch, int id, Future<void> abort) async {
    var active = b;
    var delay = 1;
    bool current() => epoch == _epoch && id == _feedEpoch;
    while (current()) {
      var sessionLost = false;
      Object? lastError;
      try {
        await for (final e in active.events(abort: abort)) {
          if (!current()) return;
          switch (e.name) {
            case 'connected':
              delay = 1;
              // Resynchronize after hibernation or any transport gap before
              // re-enabling actions backed by the live rows.
              await Future.wait([
                _refresh(publish: false),
                refreshUiPreferences(),
              ]);
              if (!current()) return;
              live = true;
              expired = false;
              issue = null;
            case 'instances':
              _listSeq++;
              delay = 1;
              final incoming = _snapshot(e.data, 'instances');
              final listChanged = !_sameJson(listSnapshot, e.data);
              if (listChanged) listSnapshot = e.data;
              if (_sameJson(instances, incoming)) {
                if (listChanged && !_viewSuspended) {
                  notifyListeners(explorer: false);
                }
                continue;
              }
              instances = incoming;
            case 'job':
              saveJob(e.data, source: JobSource.event);
              continue;
            case 'log':
              _addLog(e.data);
              continue;
            case 'proxy':
              if (_sameJson(proxy, e.data)) continue;
              proxy = e.data;
              if (!_viewSuspended) notifyListeners(explorer: false);
              continue;
            case 'apps':
              final idx = e.data['index'] is int ? e.data['index'] as int : null;
              lastAppsChangedIndex = idx;
              appsRevision.value++;
              if (!_appsChanged.isClosed) _appsChanged.add(idx);
              if (!_viewSuspended) notifyListeners(explorer: false);
              continue;
            case 'update':
              final next = readUpdateStatus(e.data);
              if (update == next) continue;
              update = next;
              if (!_viewSuspended) notifyListeners(explorer: false);
              continue;
            case 'ping':
              delay = 1;
              continue;
            default:
              continue;
          }
          if (!_viewSuspended) notifyListeners();
        }
      } catch (e) {
        if (!current()) return;
        lastError = e;
        if (e is Problem &&
            ([401, 403].contains(e.status) ||
                e.fault == ManagerFault.managerChanged ||
                e.fault == ManagerFault.sessionExpired)) {
          sessionLost = true;
        }
      }
      if (!current()) return;
      live = false;
      issue = Problem.reconnecting(delay);
      if (!_viewSuspended) notifyListeners();

      if (sessionLost) {
        // Per API v1 step 4: re-read ui-*.json for the same root to pick up
        // a new port/token (for example after an update restart).
        final replacement = await _rediscoverBackend(epoch, id, abort);
        if (!current()) return;
        if (replacement != null) {
          active = replacement;
          delay = 1;
          continue;
        }
        _abortFeed = null;
        live = false;
        expired = true;
        issue =
            lastError ?? const Problem.local(ManagerFault.sessionExpired, 401);
        if (!_viewSuspended) notifyListeners();
        return;
      }

      await Future.any([abort, Future<void>.delayed(Duration(seconds: delay))]);
      if (!current()) return;
      // If the manager restarted with a new port/token while we were offline,
      // check ui-*.json before retrying the old backend.
      try {
        final nextSession = _connectedRoot == null
            ? null
            : await _reopenSession(_connectedRoot!);
        if (!current()) return;
        if (nextSession != null &&
            (nextSession.port != active.session.port ||
                nextSession.pid != active.session.pid)) {
          final candidate = _openBackend(nextSession);
          try {
            final header = await candidate.handshake();
            if (!current()) {
              candidate.close();
              return;
            }
            final previous = _api;
            _resetHostGpus();
            _api = candidate;
            active = candidate;
            info = header;
            previous?.close();
            delay = 1;
            continue;
          } catch (_) {
            candidate.close();
          }
        }
      } catch (_) {}
      try {
        await refresh();
      } catch (_) {}
      delay = min(delay * 2, 20);
    }
  }
}
