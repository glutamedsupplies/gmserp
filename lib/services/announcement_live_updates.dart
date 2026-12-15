import 'dart:async';

/// Session-scoped refreshes: independent of the selected route or page ticker.
class AnnouncementLiveUpdates {
  AnnouncementLiveUpdates({
    required this.changes,
    required this.refresh,
    this.retryInterval = const Duration(seconds: 15),
  });

  final Stream<void> changes;
  final Future<void> Function() refresh;

  /// Delay before retrying a failed refresh. Successful refreshes wait for the
  /// next change event instead of re-downloading on a timer.
  final Duration retryInterval;
  StreamSubscription<void>? _subscription;
  Timer? _retry;
  bool _closed = false;
  bool _running = false;
  bool _dirty = false;

  void start() {
    if (_closed || _subscription != null) return;
    _subscription = changes.listen(
      (_) => requestRefresh(),
      onError: (Object _) => requestRefresh(),
    );
    requestRefresh();
  }

  Future<void> requestRefresh() async {
    if (_closed) return;
    _dirty = true;
    if (_running) return;
    _running = true;
    _retry?.cancel();
    _retry = null;
    try {
      while (_dirty && !_closed) {
        _dirty = false;
        try {
          await refresh();
        } catch (_) {
          if (!_closed) _retry ??= Timer(retryInterval, requestRefresh);
        }
      }
    } finally {
      _running = false;
    }
  }

  void dispose() {
    _closed = true;
    _retry?.cancel();
    unawaited(_subscription?.cancel());
  }
}
