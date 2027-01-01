import 'dart:async';

/// One timer for the earliest visible time label that will change. The next
/// build considers every still-visible deadline again, including later ones.
final class ClassicDeadline {
  ClassicDeadline(this.onDue);

  final void Function() onDue;
  Timer? _timer;
  int? _at;

  void schedule(int atMs) {
    if (_at != null && _at! <= atMs) return;
    _timer?.cancel();
    _at = atMs;
    final delay = atMs - DateTime.now().millisecondsSinceEpoch;
    _timer = Timer(Duration(milliseconds: delay), () {
      _timer = null;
      _at = null;
      onDue();
    });
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
    _at = null;
  }
}
