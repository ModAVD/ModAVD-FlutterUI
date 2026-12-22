import 'values.dart';

enum UnityRefreshStatus {
  unavailable,
  ready,
  skipped,
  testing,
  observed,
  unsupported,
  error,
  unknown,
}

final class UnityRefreshState {
  UnityRefreshState.read(Json value, int index)
    : valid = value['index'] == index,
      available = value['available'] == true,
      installable = value['installable'] == true,
      enabled = value['enabled'] == true,
      highRefresh = value['target'] is num && value['target'] > 60,
      status = UnityRefreshStatus.values.firstWhere(
        (state) => state.name == value['state'],
        orElse: () => UnityRefreshStatus.unknown,
      ),
      message = safe(val(value['message']));

  final bool valid, available, installable, enabled, highRefresh;
  final UnityRefreshStatus status;
  final String message;

  bool get canConfigure => valid && (available || installable);
  bool get canPrepare => valid && (available || installable);
  bool get canTest =>
      valid &&
      available &&
      enabled &&
      highRefresh &&
      status != UnityRefreshStatus.testing &&
      status != UnityRefreshStatus.unknown &&
      status != UnityRefreshStatus.unavailable;
}
