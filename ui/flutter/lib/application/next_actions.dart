import 'dart:async';

import '../backend.dart';
import '../domain/instance_target.dart';
import '../domain/next_games.dart';
import '../features/tools/targeted_actions.dart';
import '../l10n/generated/app_localizations.dart';
import '../model.dart';

/// An operation stays bound to the original page, manager and occupant of
/// the selected slot. The Manager's job ledger is fed by the existing SSE
/// connection. No write is replayed on reconnect or after a timeout.
final class NextActions {
  NextActions(this.manager, Json row, this.strings, this.page)
    : actions = manager.actions,
      target = InstanceTarget.capture(manager.sessionKey, row);

  final Manager manager;
  final ManagerActions actions;
  final AppLocalizations strings;
  final Completer<void> page;
  InstanceTarget target;
  String get route => '/instances/${target.index}';
  bool get current => actions.writable && !page.isCompleted;

  void _check() {
    if (!current) throw const Problem.local(ManagerFault.instanceTargetChanged);
  }

  Future<Json> verify({bool afterStart = false, bool running = true}) async {
    _check();
    final fresh = await actions.preflight(route);
    _check();
    if (fresh == null ||
        !target.matches(actions.owner, fresh, sameProcess: !afterStart) ||
        fresh['engine'] != 'next' ||
        val(fresh['busy']).isNotEmpty ||
        (running && !canInstallApk(fresh))) {
      throw const Problem.local(ManagerFault.instanceTargetChanged);
    }
    if (afterStart) target = InstanceTarget.capture(actions.owner, fresh);
    return fresh;
  }

  Future<Json> _finish(ActionReceipt? receipt, String kind) async {
    _check();
    if (receipt == null || receipt.tasks.length != 1) {
      throw Problem(strings.taskNotAcknowledged);
    }
    final task = receipt.tasks.single;
    if (task.kind != kind || task.instance != target.index) {
      throw Problem(strings.taskNotAcknowledged);
    }
    final JobSnapshot job;
    try {
      job = await manager.waitForJob(task, cancel: page.future);
    } on TimeoutException {
      throw Problem(strings.nextMacTimeout);
    }
    _check();
    if (job.state != JobState.completed || job.launchFailed) {
      final error = obj(job.raw['error']);
      throw Problem(switch (obj(error['details'])['reason']) {
        'package_mismatch' => strings.nextMacWrongPackage,
        'package_already_installed' => strings.nextMacExistsPackage,
        _ =>
          error['message'] is String ? fault(error) : strings.nextMacGameError,
      });
    }
    return obj(job.raw['result']);
  }

  Future<void> _start(Json row, {String? launch, bool game = false}) async {
    final offline = row['running'] == false && row['status'] == 'offline';
    if (!allowed(row, 'boot') || (!offline && (!game || !canInstallApk(row)))) {
      throw const Problem.local(ManagerFault.instanceTargetChanged);
    }
    final result = await _finish(
      await actions.submit(
        '$route/start',
        body: {
          'launch': ?launch,
          if (game) 'game': true else 'headless': true,
        },
      ),
      'start',
    );
    // A completed start is not sufficient evidence that an app opened.
    if (launch != null &&
        (obj(result['app'])['ok'] != true ||
            obj(result['game'])['interrupted'] == true)) {
      throw Problem(strings.nextMacGameError);
    }
    await verify(afterStart: offline);
  }

  Future<void> window({bool hide = false, bool detach = false}) async {
    final fresh = await verify();
    final supported = switch ((hide, detach)) {
      (true, false) =>
        manager.gameSessions &&
            obj(fresh['engine_caps'])['window_hide'] == true,
      (false, true) => manager.canDetachWindow(fresh),
      (false, false) => manager.canShowWindow(fresh),
      (true, true) => false,
    };
    if (!supported) {
      throw Problem(strings.nextMacUnsupported);
    }
    await actions.submit(
      hide ? '$route/window/hide' : '$route/window',
      method: detach ? WriteMethod.delete : WriteMethod.post,
    );
    _check();
    await manager.refresh();
  }

  Future<void> openSettings() =>
      _launch('com.android.settings/.Settings', strings.nextMacSettingsError);

  Future<void> _launch(String app, String failure) async {
    await verify();
    final response = await actions.submit('$route/launch', body: {'app': app});
    _check();
    if (obj(response?.response['app'])['ok'] != true) {
      throw Problem(failure);
    }
  }

  Future<bool> _installed(String package) async {
    await verify();
    final result = await actions.preflight('$route/packages');
    _check();
    final packages = result?['packages'];
    if (result?['cached'] == true ||
        packages is! List ||
        packages.any((e) => e is! Json || val(e['package']).isEmpty)) {
      throw Problem(strings.nextMacQuery);
    }
    return packages.any((e) => e['package'] == package);
  }

  Future<bool> startGame(
    GameRequest request, {
    required Future<bool> Function(String file) confirmInstall,
  }) async {
    var row = await verify(running: false);
    final offline = row['running'] == false && row['status'] == 'offline';
    final game = request.source;
    if (offline && game == null) {
      await _start(
        row,
        launch: request.target,
        game: request.window && manager.canStartGame(row),
      );
      return true;
    }
    // Only the separate APK flow needs a running guest for inventory and
    // confirmation. Never use the filtered package list for saved shortcuts.
    if (offline) await _start(row);
    if (game != null && !await _installed(game.package)) {
      final path = request.apk;
      if (path == null) {
        throw Problem(strings.nextMacNeedsInstall);
      }
      if (manager.info['install_new_package'] != true ||
          val(row['created_at']).isEmpty) {
        throw Problem(strings.nextMacUnsupported);
      }
      final reviewed = await inspectApk(path);
      if (reviewed == null) throw Problem(strings.nextMacApkError);
      _check();
      if (!await confirmInstall(path)) return false;
      _check();
      final tools = TargetedActions(actions, () => current);
      await _finish(
        await tools.install(
          target,
          path,
          firstInstall: game,
          reviewed: reviewed,
        ),
        'install',
      );
      if (!await _installed(request.package)) {
        throw Problem(strings.nextMacQuery);
      }
    }
    if (game != null) row = await verify();
    if (request.window && manager.canStartGame(row)) {
      await _start(row, launch: request.target, game: true);
    } else {
      await _launch(request.target, strings.nextMacGameError);
    }
    return true;
  }
}
