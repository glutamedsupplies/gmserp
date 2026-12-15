import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/utils/rtdb_platform.dart';

/// Limits concurrent RTDB I/O on desktop. Windows reads and writes over
/// HTTP, which handles parallel requests; Linux still goes through the
/// Firebase C++ SDK, which aborts when many requests run at once.
class RtdbDesktopLimiter {
  RtdbDesktopLimiter._();

  static int _inFlight = 0;
  static int _heavyLoadDepth = 0;
  static final _waitQueue = <Completer<void>>[];

  static int get _maxConcurrent =>
      defaultTargetPlatform == TargetPlatform.windows ? 6 : 1;

  /// True while a screen is performing a multi-read load (e.g. Requests inbox).
  static bool get isHeavyLoading => _heavyLoadDepth > 0;

  /// Marks a heavy screen load so background polls defer until it finishes.
  static Future<T> runHeavy<T>(Future<T> Function() action) async {
    if (!preferRtdbPolling) {
      return action();
    }
    _heavyLoadDepth++;
    try {
      return await action();
    } finally {
      _heavyLoadDepth--;
    }
  }

  static Future<T> run<T>(Future<T> Function() action) async {
    if (!preferRtdbPolling) {
      return action();
    }

    await _acquire();
    try {
      return await action();
    } finally {
      _release();
    }
  }

  static Future<void> _acquire() async {
    if (_inFlight < _maxConcurrent) {
      _inFlight++;
      return;
    }
    final waiter = Completer<void>();
    _waitQueue.add(waiter);
    await waiter.future;
    _inFlight++;
  }

  static void _release() {
    _inFlight--;
    if (_waitQueue.isEmpty) return;
    _waitQueue.removeAt(0).complete();
  }
}
