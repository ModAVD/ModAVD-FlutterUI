import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueListenable;

import '../../backend.dart' show PreviewFrame;
import '../../domain/instance_state.dart';
import '../../domain/values.dart';

/// Read-only projection for the list and screen wall. Neither can acquire a
/// write lease, edit application settings, or navigate to a different target.
abstract interface class InstanceSource {
  Object get sessionKey;
  bool get live;
  InstancePower power(Json row);
  InstanceActivity? activityFor(Json row, InstancePower value);
}

abstract interface class GallerySource implements InstanceSource {
  ValueListenable<bool> get viewSuspended;
  String get installationRoot;
  Future<PreviewFrame> galleryFrame(
    int index,
    Future<void> canceled, {
    String? after,
  });
  Future<Uint8List> captureManually(int index);
}

/// Bound simultaneous thumbnail work, including the decoder on classic cards.
final class ThumbnailQueue {
  var _active = 0;
  final _pending = <Completer<void>>[];

  Future<T?> run<T>(
    bool Function() eligible,
    Future<T> Function() fetch,
  ) async {
    if (_active >= 2) {
      final slot = Completer<void>();
      _pending.add(slot);
      await slot.future;
    } else {
      _active++;
    }
    try {
      return eligible() ? await fetch() : null;
    } finally {
      if (_pending.isEmpty) {
        _active--;
      } else {
        _pending.removeAt(0).complete();
      }
    }
  }
}
