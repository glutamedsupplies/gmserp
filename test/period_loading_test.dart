import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:new_gmserp/models/loaded_periods.dart';
import 'package:new_gmserp/models/time_card_table.dart';
import 'package:new_gmserp/services/rtdb/rtdb_rest_reader.dart';
import 'package:new_gmserp/services/rtdb/rtdb_service.dart';
import 'package:new_gmserp/services/time_entry_repository.dart';

class _EntriesDb implements RtdbService {
  _EntriesDb(this.rows);
  final Map<String, Map<String, dynamic>> rows;
  final queries = <String>[];
  var writes = 0;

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
    queries.add(orderBy);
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
  Future<void> updatePaths(Map<String, Object?> updates) async {
    writes++;
    for (final update in updates.entries) {
      final parts = update.key.split('/');
      if (parts.length == 2 && update.value == null) {
        rows.remove(parts[1]);
      } else {
        rows[parts[1]]![parts[2]] = update.value;
      }
    }
  }

  @override
  String newKey(String path) => 'new${rows.length}';

  @override
  Future<void> set(String path, Map<String, dynamic> data) async {
    rows[path.split('/').last] = data;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, dynamic> _entry(
  String user,
  String doc,
  String day, {
  bool indexed = true,
}) => {
  'userId': user,
  'companyId': doc == 'doc1' ? 'ACME' : 'ZED',
  'companyDocumentId': doc,
  'workDate': day,
  'status': 'closed',
  'timeIn': DateTime.parse('${day}T09:00:00').millisecondsSinceEpoch,
  if (indexed) ...TimeEntryRepository.periodFields(
    userId: user,
    companyDocumentId: doc,
    workDate: day,
  ),
};

void main() {
  setUp(TimeEntryRepository.resetPeriodIndexState);

  group('cut-offs', () {
    test('bounds, previous cut-off and feed start', () {
      final early = cutoffBounds(DateTime(2026, 9, 3));
      expect(early.start, DateTime(2026, 9, 1));
      expect(early.end, DateTime(2026, 9, 15));
      final late = cutoffBounds(DateTime(2026, 2, 20));
      expect(late.start, DateTime(2026, 2, 16));
      expect(late.end, DateTime(2026, 2, 28));
      expect(cutoffFilterFor(DateTime(2026, 9, 16)), TimeCardPeriodFilter.days16ToEnd);
      expect(previousCutoffStart(DateTime(2026, 9, 16)), DateTime(2026, 9, 1));
      expect(previousCutoffStart(DateTime(2026, 1, 1)), DateTime(2025, 12, 16));
      expect(recentFeedStart(DateTime(2026, 9, 30)), DateTime(2026, 9, 1));
      expect(activityFeedStart(DateTime(2026, 10, 3, 15)), DateTime(2026, 9, 26));
      expect(previousActivityStart(DateTime(2026, 9, 26)), DateTime(2026, 9, 19));
    });

    test('default range widens to the start of the week', () {
      // Wednesday 2026-09-16: the week began on Monday the 14th.
      final range = defaultLoadRange(DateTime(2026, 9, 16, 10));
      expect(range.start, DateTime(2026, 9, 14));
      expect(range.end, DateTime(2026, 9, 16));
      final mid = defaultLoadRange(DateTime(2026, 9, 25, 10));
      expect(mid.start, DateTime(2026, 9, 16));
    });

    test('loaded periods ignore future days and reset per owner', () {
      final periods = LoadedPeriods()..useOwner('u:c');
      periods.add(DateTime(2026, 9, 16), DateTime(2026, 9, 20));
      final now = DateTime(2026, 9, 20, 12);
      expect(periods.covers(DateTime(2026, 9, 16), DateTime(2026, 9, 30), now: now), isTrue);
      expect(periods.covers(DateTime(2026, 9, 1), DateTime(2026, 9, 30), now: now), isFalse);
      periods.add(DateTime(2026, 9, 1), DateTime(2026, 9, 15));
      expect(periods.covers(DateTime(2026, 9, 1), DateTime(2026, 9, 30), now: now), isTrue);
      periods.useOwner('other');
      expect(periods.covers(DateTime(2026, 9, 16), DateTime(2026, 9, 16), now: now), isFalse);
    });
  });

  test('local queries follow RTDB range and limit semantics', () {
    final rows = {
      for (final day in ['01', '02', '03', '04'])
        'k$day': {'userDay': 'u|2026-09-$day'},
      'other': {'userDay': 'v|2026-09-02'},
      'legacy': <String, dynamic>{},
    };
    final ranged = RtdbQuery(
      orderBy: 'userDay',
      startAt: 'u|2026-09-02',
      endAt: 'u|2026-09-03',
    ).apply(rows);
    expect(ranged.keys.toSet(), {'k02', 'k03'});
    final latest = RtdbQuery(
      orderBy: 'userDay',
      startAt: 'u|',
      endAt: 'u|\uf8ff',
      limitToLast: 2,
    ).apply(rows);
    expect(latest.keys.toSet(), {'k03', 'k04'});
    final first = RtdbQuery(orderBy: 'userDay', limitToFirst: 1).apply(rows);
    expect(first.keys, ['legacy'], reason: 'missing values sort first');
  });

  test('desktop sends range and limit parameters to the server', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      RtdbService.clearReadCache();
    });
    RtdbService.clearReadCache();
    final uris = <Uri>[];
    final service = RtdbService(
      restReader: RtdbRestReader(
        databaseUrl: 'https://example.firebaseio.com',
        tokenProvider: (_) async => 'token',
        clientFactory: () => MockClient((request) async {
          uris.add(request.url);
          return http.Response(jsonEncode({}), 200);
        }),
      ),
    );
    await service.queryChildren(
      'timeEntries',
      orderBy: 'userDay',
      startAt: 'u|2026-09-16',
      endAt: 'u|2026-09-30',
      limitToLast: 5,
    );
    final params = uris.single.queryParameters;
    expect(params['orderBy'], '"userDay"');
    expect(params['startAt'], '"u|2026-09-16"');
    expect(params['endAt'], '"u|2026-09-30"');
    expect(params['limitToLast'], '5');
  });

  group('time entry periods', () {
    test('indexed entries are fetched by date range only', () async {
      final db = _EntriesDb({
        'aug': _entry('u', 'doc1', '2026-08-20'),
        'sep1': _entry('u', 'doc1', '2026-09-16'),
        'sep2': _entry('u', 'doc1', '2026-09-18'),
        'otherUser': _entry('v', 'doc1', '2026-09-17'),
        'otherCompany': _entry('u', 'doc2', '2026-09-17'),
      });
      final repo = TimeEntryRepository(rtdb: db);
      final mine = await repo.listForUserPeriod(
        userId: 'u',
        companyId: 'ACME',
        companyDocumentId: 'doc1',
        start: DateTime(2026, 9, 16),
        end: DateTime(2026, 9, 30),
      );
      expect(mine.map((e) => e.id).toSet(), {'sep1', 'sep2'});
      final company = await repo.listForCompanyPeriod(
        'ACME',
        companyDocumentId: 'doc1',
        start: DateTime(2026, 9, 16),
        end: DateTime(2026, 9, 30),
      );
      expect(company.map((e) => e.id).toSet(), {'sep1', 'sep2', 'otherUser'});
      expect(
        db.queries,
        everyElement(isIn(['userDay', 'companyDay'])),
        reason: 'never downloads a whole user or company history',
      );
    });

    test('entries missing period fields fall back, then get repaired', () async {
      final db = _EntriesDb({
        'legacy': _entry('u', 'doc1', '2026-09-17', indexed: false),
        'modern': _entry('u', 'doc1', '2026-09-18'),
      });
      final repo = TimeEntryRepository(rtdb: db);
      expect(await repo.periodIndexState(), PeriodIndexState.needsBackfill);
      final before = await repo.listForUserPeriod(
        userId: 'u',
        companyId: 'ACME',
        companyDocumentId: 'doc1',
        start: DateTime(2026, 9, 16),
        end: DateTime(2026, 9, 30),
      );
      expect(before.map((e) => e.id).toSet(), {'legacy', 'modern'});
      expect(db.queries, contains('userId'));

      expect(await repo.backfillPeriodFields(), 1);
      expect(db.rows['legacy']!['userDay'], 'u|2026-09-17');
      expect(db.rows['legacy']!['companyDay'], 'doc1|2026-09-17');
      expect(await repo.periodIndexState(), PeriodIndexState.ready);

      db.queries.clear();
      final after = await repo.listForUserPeriod(
        userId: 'u',
        companyId: 'ACME',
        companyDocumentId: 'doc1',
        start: DateTime(2026, 9, 16),
        end: DateTime(2026, 9, 30),
      );
      expect(after.map((e) => e.id).toSet(), {'legacy', 'modern'});
      expect(db.queries, everyElement('userDay'));
    });

    test('entries saved later by an older app version still show', () async {
      final db = _EntriesDb({'modern': _entry('u', 'doc1', '2026-09-18')});
      final repo = TimeEntryRepository(rtdb: db);
      expect(await repo.periodIndexState(), PeriodIndexState.ready);
      db.rows['oldApp'] = _entry('u', 'doc1', '2026-09-19', indexed: false);
      db.rows['oldAppOtherUser'] = _entry(
        'v',
        'doc1',
        '2026-09-19',
        indexed: false,
      );

      final mine = await repo.listForUserPeriod(
        userId: 'u',
        companyId: 'ACME',
        companyDocumentId: 'doc1',
        start: DateTime(2026, 9, 16),
        end: DateTime(2026, 9, 30),
      );
      expect(mine.map((e) => e.id).toSet(), {'modern', 'oldApp'});
      final recent = await repo.listRecent(
        userId: 'u',
        companyId: 'ACME',
        companyDocumentId: 'doc1',
      );
      expect(recent.map((e) => e.id).toSet(), {'modern', 'oldApp'});
      final company = await repo.listForCompanyPeriod(
        'ACME',
        companyDocumentId: 'doc1',
        start: DateTime(2026, 9, 16),
        end: DateTime(2026, 9, 30),
      );
      expect(
        company.map((e) => e.id).toSet(),
        {'modern', 'oldApp', 'oldAppOtherUser'},
      );
    });

    test('day off or leave removes only that employee\'s days', () async {
      final db = _EntriesDb({
        'before': _entry('u', 'doc1', '2026-09-16'),
        'leave1': _entry('u', 'doc1', '2026-09-17'),
        'leave2': _entry('u', 'doc1', '2026-09-18'),
        'otherUser': _entry('v', 'doc1', '2026-09-17'),
        'otherCompany': _entry('u', 'doc2', '2026-09-17'),
      });
      final repo = TimeEntryRepository(rtdb: db);
      final removed = await repo.removeEntriesForDates(
        userId: 'u',
        companyId: 'ACME',
        companyDocumentId: 'doc1',
        start: DateTime(2026, 9, 17),
        end: DateTime(2026, 9, 18),
      );
      expect(removed, 2);
      expect(db.rows.keys.toSet(), {'before', 'otherUser', 'otherCompany'});
    });

    test('new entries are saved with period fields', () async {
      final db = _EntriesDb({});
      final repo = TimeEntryRepository(rtdb: db);
      final entry = await repo.applyApprovedClockIn(
        userId: 'u',
        userEmail: '',
        username: '',
        companyId: 'ACME',
        companyDocumentId: 'doc1',
        companyName: '',
        workDate: '2026-09-18',
        timeIn: DateTime(2026, 9, 18, 9),
      );
      expect(db.rows[entry.id]!['userDay'], 'u|2026-09-18');
      expect(db.rows[entry.id]!['companyDay'], 'doc1|2026-09-18');
    });
  });
}
