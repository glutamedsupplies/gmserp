import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/utils/rtdb_platform.dart';
import 'rtdb_paths.dart';
import 'rtdb_service.dart';

/// App-wide watcher of the small `changes` node. Screens react to the stamps
/// of the collections they show instead of listening to whole collections.
class RtdbChangeFeed {
  RtdbChangeFeed({RtdbService? rtdb, this.pollInterval = defaultPollInterval})
    : _rtdb = rtdb ?? RtdbService() {
    _controller = StreamController<Set<String>>.broadcast(
      onListen: _start,
      onCancel: _stop,
    );
  }

  static final instance = RtdbChangeFeed();
  static const defaultPollInterval = Duration(seconds: 5);

  final RtdbService _rtdb;
  final Duration pollInterval;
  late final StreamController<Set<String>> _controller;
  StreamSubscription<Object?>? _live;
  Timer? _poll;
  bool _polling = false;
  Object? _lastAny;

  /// Stamp values from the last snapshot; kept across stop/start so changes
  /// made while nobody listened are still detected on the next start.
  Map<String, Object?>? _stamps;

  /// Emits whenever a stamp affecting any of [paths] changes.
  Stream<void> watch(Iterable<String> paths) {
    final watched = paths.toList();
    return _controller.stream
        .where(
          (keys) => keys.any(
            (key) => watched.any((path) => RtdbPaths.stampAffects(key, path)),
          ),
        )
        .map((_) {});
  }

  void _start() {
    if (preferRtdbPolling) {
      _poll = Timer.periodic(pollInterval, (_) => unawaited(_pollOnce()));
      unawaited(_pollOnce());
      return;
    }
    _live = _rtdb
        .onValue(RtdbPaths.changes)
        .listen(
          (event) =>
              _apply(event.snapshot.exists ? event.snapshot.value : null),
          onError: (Object _) {},
        );
  }

  void _stop() {
    _poll?.cancel();
    _poll = null;
    unawaited(_live?.cancel());
    _live = null;
  }

  Future<void> _pollOnce() async {
    if (_polling) return;
    _polling = true;
    try {
      final any = await _rtdb.getValue(
        '${RtdbPaths.changes}/${RtdbPaths.changesAny}',
      );
      if (_stamps != null && any == _lastAny) return;
      final all = await _rtdb.getValue(RtdbPaths.changes);
      _lastAny = any;
      _apply(all);
    } catch (error) {
      debugPrint('Change feed poll failed: $error');
    } finally {
      _polling = false;
    }
  }

  void _apply(Object? value) {
    final next = flattenStamps(value);
    final previous = _stamps;
    _stamps = next;
    if (previous == null) return;
    final changed = <String>{
      for (final key in {...previous.keys, ...next.keys})
        if (previous[key] != next[key]) key,
    };
    if (changed.isEmpty) return;
    RtdbService.invalidateCollections(changed.map(RtdbPaths.collectionOf));
    if (!_controller.isClosed) _controller.add(changed);
  }

  @visibleForTesting
  static Map<String, Object?> flattenStamps(Object? value) {
    final out = <String, Object?>{};
    if (value is! Map) return out;
    for (final entry in value.entries) {
      final key = entry.key.toString();
      if (key == RtdbPaths.changesAny) continue;
      final stamp = entry.value;
      if (stamp is Map) {
        for (final child in stamp.entries) {
          out['$key/${child.key}'] = child.value;
        }
      } else {
        out[key] = stamp;
      }
    }
    return out;
  }
}
