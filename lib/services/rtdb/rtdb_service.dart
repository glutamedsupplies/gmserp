import 'dart:async';
import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/foundation.dart';

import '../../core/utils/firebase_data.dart';
import '../../core/utils/rtdb_platform.dart';
import '../../firebase_options.dart';
import 'rtdb_desktop_limiter.dart';
import 'reconnecting_stream.dart';
import 'rtdb_paths.dart';
import 'rtdb_rest_reader.dart';

class _CacheEntry {
  const _CacheEntry(this.at, this.data);

  final DateTime at;
  final Object? data;
}

class RtdbService {
  RtdbService({FirebaseDatabase? database, RtdbRestReader? restReader})
    : _providedDatabase = database,
      _restReader = restReader ?? RtdbRestReader();

  final FirebaseDatabase? _providedDatabase;
  FirebaseDatabase get _database => _providedDatabase ?? _defaultDatabase();
  final RtdbRestReader _restReader;

  /// Windows reads and writes over REST so it sees and changes exactly what
  /// the server holds, like the phones do through the SDK.
  bool get _useRest =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  static final Map<String, _CacheEntry> _readCache = {};
  static final Map<String, Future<Object?>> _pendingReads = {};
  static final Map<String, int> _cacheGenerations = {};
  static int _cacheEpoch = 0;

  /// Upper bound on staleness for writes the change feed cannot see (older
  /// app versions that do not stamp `changes`).
  static const _readCacheTtl = Duration(seconds: 30);

  static FirebaseDatabase _defaultDatabase() {
    final url = DefaultFirebaseOptions.currentPlatform.databaseURL;
    if (url == null || url.isEmpty) {
      return FirebaseDatabase.instance;
    }
    return FirebaseDatabase.instanceFor(app: Firebase.app(), databaseURL: url);
  }

  static void clearReadCache() {
    _cacheEpoch++;
    _readCache.clear();
    _pendingReads.clear();
  }

  /// Drops cached reads under the given top-level collections.
  static void invalidateCollections(Iterable<String> collections) {
    final targets = collections.toSet();
    if (targets.isEmpty) return;
    for (final collection in targets) {
      _cacheGenerations[collection] = (_cacheGenerations[collection] ?? 0) + 1;
    }
    bool stale(String path) => targets.contains(RtdbPaths.collectionOf(path));
    _readCache.removeWhere((path, _) => stale(path));
    _pendingReads.removeWhere((path, _) => stale(path));
  }

  DatabaseReference ref(String path) => _database.ref(path);

  String newKey(String parentPath) {
    final key = ref(parentPath).push().key;
    if (key == null || key.isEmpty) {
      throw StateError('Unable to allocate Realtime Database key.');
    }
    return key;
  }

  Future<DataSnapshot> get(String path) => RtdbDesktopLimiter.run(
    () => ref(path).get().timeout(const Duration(seconds: 30)),
  );

  Future<Map<String, dynamic>?> getMap(String path) async {
    final value = await getValue(path);
    return value is Map ? deepMap(value) : null;
  }

  /// Cached like [getChildren]; this device's writes and the change feed
  /// evict it. The change feed's own stamps are always read fresh.
  Future<Object?> getValue(String path) {
    Future<Object?> fetch() async {
      if (_useRest) {
        return RtdbDesktopLimiter.run(() => _restReader.get(path));
      }
      final snapshot = await get(path);
      return snapshot.exists ? snapshot.value : null;
    }

    if (RtdbPaths.collectionOf(path) == RtdbPaths.changes) return fetch();
    return _cached(path, fetch);
  }

  static Map<String, dynamic>? snapshotMap(DataSnapshot snapshot) {
    if (!snapshot.exists || snapshot.value == null) return null;
    final value = snapshot.value;
    if (value is Map) {
      return deepMap(value);
    }
    return null;
  }

  static Map<String, Map<String, dynamic>> snapshotChildren(
    DataSnapshot snapshot,
  ) {
    if (!snapshot.exists || snapshot.value == null) return {};
    return mapOrListChildrenDeep(snapshot.value);
  }

  /// Like [mapOrListChildren] but deep-converts nested maps.
  static Map<String, Map<String, dynamic>> mapOrListChildrenDeep(
    dynamic value,
  ) {
    final out = <String, Map<String, dynamic>>{};
    if (value is Map) {
      for (final entry in value.entries) {
        final child = entry.value;
        if (child is Map) {
          out[entry.key.toString()] = deepMap(child);
        }
      }
      return out;
    }
    if (value is List) {
      for (var i = 0; i < value.length; i++) {
        final child = value[i];
        if (child is Map) {
          out['$i'] = deepMap(child);
        }
      }
    }
    return out;
  }

  /// Recursively converts RTDB nested maps to [Map<String, dynamic>].
  static Map<String, dynamic> deepMap(Map value) {
    final out = <String, dynamic>{};
    for (final entry in value.entries) {
      out[entry.key.toString()] = deepValue(entry.value);
    }
    return out;
  }

  static dynamic deepValue(dynamic value) {
    if (value is Map) return deepMap(value);
    if (value is List) return value.map(deepValue).toList();
    return value;
  }

  /// Cached for [_readCacheTtl] and shared between concurrent callers;
  /// the change feed evicts a collection as soon as its stamp moves.
  Future<Map<String, Map<String, dynamic>>> getChildren(String path) =>
      _cachedChildren('$path/?', () => _fetchChildren(path));

  /// Children of [path] whose [orderBy] child equals [equalTo], or sorts
  /// between [startAt] and [endAt] in RTDB order, optionally only the first or
  /// last few. Queries on a child without an `.indexOn` rule fall back to a
  /// full read filtered locally, unless [requireIndex] is set (desktop only;
  /// the mobile SDK filters unindexed queries itself).
  Future<Map<String, Map<String, dynamic>>> queryChildren(
    String path, {
    required String orderBy,
    Object? equalTo,
    Object? startAt,
    Object? endAt,
    int? limitToFirst,
    int? limitToLast,
    bool requireIndex = false,
  }) {
    final query = RtdbQuery(
      orderBy: orderBy,
      equalTo: equalTo,
      startAt: startAt,
      endAt: endAt,
      limitToFirst: limitToFirst,
      limitToLast: limitToLast,
    );
    return _cachedChildren(
      '$path/?${query.cacheKey}',
      () => _fetchQuery(path, query, requireIndex: requireIndex),
    );
  }

  Future<Map<String, Map<String, dynamic>>> _cachedChildren(
    String key,
    Future<Map<String, Map<String, dynamic>>> Function() fetch,
  ) async => (await _cached(key, fetch)) as Map<String, Map<String, dynamic>>;

  Future<Object?> _cached(String key, Future<Object?> Function() fetch) {
    final cached = _readCache[key];
    if (cached != null && DateTime.now().difference(cached.at) < _readCacheTtl) {
      return Future.value(cached.data);
    }
    final pending = _pendingReads[key];
    if (pending != null) return pending;

    final collection = RtdbPaths.collectionOf(key);
    final generation = _cacheGenerations[collection] ?? 0;
    final epoch = _cacheEpoch;
    late final Future<Object?> request;
    request = fetch()
        .then((data) {
          if (epoch == _cacheEpoch &&
              generation == (_cacheGenerations[collection] ?? 0)) {
            _readCache[key] = _CacheEntry(DateTime.now(), data);
          }
          return data;
        })
        .whenComplete(() {
          if (identical(_pendingReads[key], request)) {
            _pendingReads.remove(key);
          }
        });
    _pendingReads[key] = request;
    return request;
  }

  Future<Map<String, Map<String, dynamic>>> _fetchQuery(
    String path,
    RtdbQuery q, {
    bool requireIndex = false,
  }) async {
    try {
      if (_useRest) {
        final value = await RtdbDesktopLimiter.run(
          () => _restReader.get(path, query: q.restParameters),
        );
        return mapOrListChildrenDeep(value);
      }
      var query = ref(path).orderByChild(q.orderBy);
      if (q.equalTo != null) query = query.equalTo(q.equalTo);
      if (q.startAt != null) query = query.startAt(q.startAt);
      if (q.endAt != null) query = query.endAt(q.endAt);
      if (q.limitToFirst != null) query = query.limitToFirst(q.limitToFirst!);
      if (q.limitToLast != null) query = query.limitToLast(q.limitToLast!);
      final snapshot = await RtdbDesktopLimiter.run(
        () => query.get().timeout(const Duration(seconds: 30)),
      );
      return snapshotChildren(snapshot);
    } on FirebaseException catch (error) {
      if (error.code != RtdbRestReader.indexNotDefined || requireIndex) {
        rethrow;
      }
      debugPrint('Add ".indexOn": ["${q.orderBy}"] to $path; reading it in full.');
      return q.apply(await getChildren(path));
    }
  }

  /// Local equivalent of an `equalTo` / `startAt` / `endAt` filter on one
  /// child value.
  static bool queryMatches(
    Object? value, {
    Object? equalTo,
    Object? startAt,
    Object? endAt,
  }) {
    if (equalTo != null) return value == equalTo;
    if (startAt != null && compareValues(value, startAt) < 0) return false;
    if (endAt != null && compareValues(value, endAt) > 0) return false;
    return true;
  }

  /// RTDB child ordering: null, false, true, numbers, strings, objects.
  static int compareValues(Object? a, Object? b) {
    final byType = _sortRank(a).compareTo(_sortRank(b));
    if (byType != 0) return byType;
    if (a is num && b is num) return a.compareTo(b);
    if (a is String && b is String) return a.compareTo(b);
    return 0;
  }

  static int _sortRank(Object? value) {
    if (value == null) return 0;
    if (value == false) return 1;
    if (value == true) return 2;
    if (value is num) return 3;
    if (value is String) return 4;
    return 5;
  }

  Future<Map<String, Map<String, dynamic>>> _fetchChildren(String path) async {
    return _useRest
        ? mapOrListChildrenDeep(
            await RtdbDesktopLimiter.run(() => _restReader.get(path)),
          )
        : snapshotChildren(await get(path));
  }

  Future<void> set(String path, Map<String, dynamic> data) async {
    final value = sanitizeForWrite(data);
    await RtdbDesktopLimiter.run(
      () => _useRest
          ? _restReader.write('PUT', path, value)
          : ref(path).set(value),
    );
    _stampChange(path);
  }

  Future<void> merge(String path, Map<String, dynamic> data) async {
    final value = sanitizeForWrite(data);
    await RtdbDesktopLimiter.run(
      () => _useRest
          ? _restReader.write('PATCH', path, value)
          : ref(path).update(value),
    );
    _stampChange(path);
  }

  Future<void> remove(String path) async {
    await RtdbDesktopLimiter.run(
      () => _useRest ? _restReader.write('DELETE', path) : ref(path).remove(),
    );
    _stampChange(path);
  }

  /// Atomic multi-path write from the root; a null value deletes that path.
  Future<void> updatePaths(Map<String, Object?> updates) async {
    if (updates.isEmpty) return;
    final payload = {
      for (final entry in updates.entries)
        entry.key: switch (entry.value) {
          final Map<String, dynamic> map => sanitizeForWrite(map),
          final DateTime date => writeFirebaseDate(date),
          final other => other,
        },
    };
    await RtdbDesktopLimiter.run(
      () => _useRest
          ? _restReader.write('PATCH', '', payload)
          : _database.ref().update(payload),
    );
    _stampChanges(updates.keys);
  }

  void _stampChange(String path) => _stampChanges([path]);

  /// A failed stamp must never fail the write; peers then catch up via the
  /// cache TTL or the next stamp.
  void _stampChanges(Iterable<String> paths) {
    invalidateCollections(paths.map(RtdbPaths.collectionOf));
    final keys = paths.map(RtdbPaths.stampKeyFor).whereType<String>().toSet();
    if (keys.isEmpty) return;
    final stamps = {
      for (final key in keys) key: ServerValue.timestamp,
      RtdbPaths.changesAny: ServerValue.timestamp,
    };
    unawaited(
      RtdbDesktopLimiter.run(
        () => _useRest
            ? _restReader.write('PATCH', RtdbPaths.changes, stamps)
            : ref(RtdbPaths.changes).update(stamps),
      ).catchError((Object error) {
        debugPrint('Change stamp for $keys failed: $error');
      }),
    );
  }

  Stream<DatabaseEvent> onValue(String path) {
    if (preferRtdbPolling) {
      return Stream.error(
        UnsupportedError(
          'RTDB onValue is disabled on desktop. Use get() or getChildren().',
        ),
      );
    }
    return reconnectingStream(() => ref(path).onValue);
  }

  /// Live `equalTo` or `startAt` query; only matching children (at most the
  /// last [limitToLast], newest by key) are synced.
  Stream<DatabaseEvent> onQueryValue(
    String path, {
    required String orderBy,
    Object? equalTo,
    Object? startAt,
    int? limitToLast,
  }) {
    assert((equalTo == null) != (startAt == null), 'Pass equalTo or startAt.');
    if (preferRtdbPolling) {
      return Stream.error(
        UnsupportedError(
          'RTDB onValue is disabled on desktop. Use queryChildren().',
        ),
      );
    }
    return reconnectingStream(() {
      var query = ref(path).orderByChild(orderBy);
      query = equalTo != null ? query.equalTo(equalTo) : query.startAt(startAt);
      if (limitToLast != null) query = query.limitToLast(limitToLast);
      return query.onValue;
    });
  }

  static Map<String, dynamic> sanitizeForWrite(Map<String, dynamic> data) {
    final out = <String, dynamic>{};
    for (final entry in data.entries) {
      final value = entry.value;
      if (value == null) continue;
      if (value is DateTime) {
        out[entry.key] = writeFirebaseDate(value);
      } else if (value is Map) {
        out[entry.key] = sanitizeForWrite(Map<String, dynamic>.from(value));
      } else {
        out[entry.key] = value;
      }
    }
    return out;
  }
}

/// One `orderByChild` query, sent to the server or applied locally.
class RtdbQuery {
  RtdbQuery({
    required this.orderBy,
    this.equalTo,
    this.startAt,
    this.endAt,
    this.limitToFirst,
    this.limitToLast,
  }) : assert(
         equalTo == null || (startAt == null && endAt == null),
         'equalTo cannot be combined with startAt / endAt.',
       ),
       assert(
         limitToFirst == null || limitToLast == null,
         'Pass limitToFirst or limitToLast, not both.',
       );

  final String orderBy;
  final Object? equalTo;
  final Object? startAt;
  final Object? endAt;
  final int? limitToFirst;
  final int? limitToLast;

  String get cacheKey => jsonEncode([
    orderBy,
    equalTo,
    startAt,
    endAt,
    limitToFirst,
    limitToLast,
  ]);

  Map<String, String> get restParameters => {
    'orderBy': jsonEncode(orderBy),
    if (equalTo != null) 'equalTo': jsonEncode(equalTo),
    if (startAt != null) 'startAt': jsonEncode(startAt),
    if (endAt != null) 'endAt': jsonEncode(endAt),
    if (limitToFirst != null) 'limitToFirst': '$limitToFirst',
    if (limitToLast != null) 'limitToLast': '$limitToLast',
  };

  /// Filters and limits [children] the way the server would.
  Map<String, Map<String, dynamic>> apply(
    Map<String, Map<String, dynamic>> children,
  ) {
    final matches = children.entries
        .where(
          (entry) => RtdbService.queryMatches(
            entry.value[orderBy],
            equalTo: equalTo,
            startAt: startAt,
            endAt: endAt,
          ),
        )
        .toList();
    if (limitToFirst != null || limitToLast != null) {
      matches.sort((a, b) {
        final byValue = RtdbService.compareValues(
          a.value[orderBy],
          b.value[orderBy],
        );
        return byValue != 0 ? byValue : a.key.compareTo(b.key);
      });
    }
    final kept = limitToFirst != null
        ? matches.take(limitToFirst!)
        : limitToLast != null
        ? matches.skip(
            matches.length > limitToLast! ? matches.length - limitToLast! : 0,
          )
        : matches;
    return {for (final entry in kept) entry.key: entry.value};
  }
}
