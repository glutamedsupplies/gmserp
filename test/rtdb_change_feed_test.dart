import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:new_gmserp/services/rtdb/rtdb_change_feed.dart';
import 'package:new_gmserp/services/rtdb/rtdb_paths.dart';
import 'package:new_gmserp/services/rtdb/rtdb_queries.dart';
import 'package:new_gmserp/services/rtdb/rtdb_rest_reader.dart';
import 'package:new_gmserp/services/rtdb/rtdb_service.dart';

class _StampDb implements RtdbService {
  Map<String, Object?> changes = {};
  int fullReads = 0;

  @override
  Future<Object?> getValue(String path) async {
    if (path == '${RtdbPaths.changes}/${RtdbPaths.changesAny}') {
      return changes[RtdbPaths.changesAny];
    }
    fullReads++;
    return {...changes};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('stamp keys are per record only for per-user/company collections', () {
    expect(RtdbPaths.stampKeyFor('timeEntries/e1'), 'timeEntries');
    expect(RtdbPaths.stampKeyFor('users/u1'), 'users/u1');
    expect(RtdbPaths.stampKeyFor('companies/c1/staff/u1'), 'companies/c1');
    expect(
      RtdbPaths.stampKeyFor('announcementReads/u1/a1'),
      'announcementReads/u1',
    );
    expect(RtdbPaths.stampKeyFor('changes/users'), isNull);
    expect(RtdbPaths.stampAffects('users/u1', 'users'), isTrue);
    expect(RtdbPaths.stampAffects('users/u1', 'users/u1'), isTrue);
    expect(RtdbPaths.stampAffects('users/u2', 'users/u1'), isFalse);
    expect(RtdbPaths.stampAffects('timeEntries', 'timeEntries'), isTrue);
    expect(RtdbPaths.stampAffects('leaveRequests', 'timeEntries'), isFalse);
  });

  test(
    'desktop feed polls one stamp and wakes only affected watchers',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const interval = Duration(milliseconds: 20);
      Future<void> tick() => Future<void>.delayed(interval * 2);
      final db = _StampDb()
        ..changes = {
          RtdbPaths.changesAny: 1,
          'timeEntries': 1,
          'users': {'u1': 1},
        };
      final feed = RtdbChangeFeed(rtdb: db, pollInterval: interval);
      var timeEvents = 0;
      var meEvents = 0;
      final subs = [
        feed.watch(['timeEntries']).listen((_) => timeEvents++),
        feed.watch(['users/u1']).listen((_) => meEvents++),
      ];

      await tick();
      expect(db.fullReads, 1, reason: 'first poll records a baseline');
      await tick();
      expect(db.fullReads, 1, reason: 'unchanged _any skips the full read');
      expect(timeEvents + meEvents, 0);

      db.changes = {
        RtdbPaths.changesAny: 2,
        'timeEntries': 1,
        'users': {'u1': 1, 'u2': 2},
      };
      await tick();
      expect(db.fullReads, 2);
      expect(meEvents, 0, reason: 'another user changed');
      expect(timeEvents, 0);

      db.changes = {
        RtdbPaths.changesAny: 3,
        'timeEntries': 3,
        'users': {'u1': 3, 'u2': 2},
      };
      await tick();
      expect(timeEvents, 1);
      expect(meEvents, 1);

      for (final sub in subs) {
        await sub.cancel();
      }
      db.changes = {...db.changes, RtdbPaths.changesAny: 4};
      await tick();
      await tick();
      expect(db.fullReads, 3, reason: 'polling stops without listeners');
    },
  );

  test(
    'concurrent reads share one download and invalidation evicts it',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        RtdbService.clearReadCache();
      });
      RtdbService.clearReadCache();
      var requests = 0;
      final service = RtdbService(
        restReader: RtdbRestReader(
          databaseUrl: 'https://example.firebaseio.com',
          tokenProvider: (_) async => 'token',
          clientFactory: () => MockClient((_) async {
            requests++;
            return http.Response(
              jsonEncode({
                'e1': {'userId': 'u$requests'},
              }),
              200,
            );
          }),
        ),
      );

      final results = await Future.wait([
        service.getChildren('timeEntries'),
        service.getChildren('timeEntries'),
        service.getChildren('timeEntries'),
      ]);
      expect(requests, 1);
      expect(results.every((r) => r['e1']?['userId'] == 'u1'), isTrue);

      expect((await service.getChildren('timeEntries'))['e1']?['userId'], 'u1');
      expect(requests, 1, reason: 'served from cache');

      RtdbService.invalidateCollections({'leaveRequests'});
      await service.getChildren('timeEntries');
      expect(requests, 1, reason: 'other collections keep their cache');

      RtdbService.invalidateCollections({'timeEntries'});
      expect((await service.getChildren('timeEntries'))['e1']?['userId'], 'u2');
      expect(requests, 2);
    },
  );

  test('queries send orderBy/equalTo and fall back when unindexed', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      RtdbService.clearReadCache();
    });
    RtdbService.clearReadCache();
    final uris = <Uri>[];
    var indexed = true;
    final rows = {
      'a': {'userId': 'u1'},
      'b': {'userId': 'u2'},
    };
    final service = RtdbService(
      restReader: RtdbRestReader(
        databaseUrl: 'https://example.firebaseio.com',
        tokenProvider: (_) async => 'token',
        clientFactory: () => MockClient((request) async {
          uris.add(request.url);
          final orderBy = request.url.queryParameters['orderBy'];
          if (orderBy == null) return http.Response(jsonEncode(rows), 200);
          if (!indexed) {
            return http.Response('{"error":"Index not defined"}', 400);
          }
          return http.Response(jsonEncode({'a': rows['a']}), 200);
        }),
      ),
    );

    final indexedResult = await service.queryChildren(
      'timeEntries',
      orderBy: 'userId',
      equalTo: 'u1',
    );
    expect(indexedResult.keys, ['a']);
    expect(uris.single.queryParameters['orderBy'], '"userId"');
    expect(uris.single.queryParameters['equalTo'], '"u1"');

    indexed = false;
    final fallback = await service.queryChildren(
      'leaveRequests',
      orderBy: 'userId',
      equalTo: 'u2',
    );
    expect(fallback.keys, ['b']);
  });

  test('company queries use document ids and pick up legacy rows', () async {
    final db = _QueryDb({
      'modern': {'companyId': 'ACME', 'companyDocumentId': 'doc1'},
      'renamed': {'companyId': 'OLDCODE', 'companyDocumentId': 'doc1'},
      'legacy': {'companyId': 'ACME'},
      'fallbackDoc': {'companyId': 'ACME', 'companyDocumentId': 'ACME'},
      'other': {'companyId': 'ZED', 'companyDocumentId': 'doc2'},
      'otherLegacy': {'companyId': 'ZED'},
    });
    final result = await queryCompanyChildren(
      db,
      'timeEntries',
      companyId: 'ACME',
      companyDocumentId: 'doc1',
    );
    expect(result.keys.toSet(), {'modern', 'renamed', 'legacy', 'fallbackDoc'});
    expect(
      db.queries,
      everyElement(contains('companyDocumentId')),
      reason: 'never downloads the whole collection',
    );
  });

  test('queryMatches follows RTDB ordering for endAt', () {
    expect(RtdbService.queryMatches(null, endAt: ''), isTrue);
    expect(RtdbService.queryMatches(3, endAt: ''), isTrue);
    expect(RtdbService.queryMatches('', endAt: ''), isTrue);
    expect(RtdbService.queryMatches('doc1', endAt: ''), isFalse);
    expect(RtdbService.queryMatches('u1', equalTo: 'u1'), isTrue);
    expect(RtdbService.queryMatches('u2', equalTo: 'u1'), isFalse);
  });
}

class _QueryDb implements RtdbService {
  _QueryDb(this.rows);
  final Map<String, Map<String, dynamic>> rows;
  final queries = <String>[];

  @override
  Future<Map<String, Map<String, dynamic>>> queryChildren(
    String path, {
    required String orderBy,
    Object? equalTo,
    Object? startAt,
    Object? endAt,
    int? limitToFirst,
    int? limitToLast,
    bool requireIndex = false,
  }) async {
    queries.add('$orderBy=$equalTo/$endAt');
    return RtdbQuery(
      orderBy: orderBy,
      equalTo: equalTo,
      startAt: startAt,
      endAt: endAt,
      limitToFirst: limitToFirst,
      limitToLast: limitToLast,
    ).apply(rows);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
