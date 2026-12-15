import 'package:flutter_test/flutter_test.dart';
import 'package:new_gmserp/services/announcement_repository.dart';
import 'package:new_gmserp/services/rtdb/rtdb_service.dart';

class _AnnouncementsDb implements RtdbService {
  final queries = <String>[];
  final rows = <String, Map<String, dynamic>>{
    'everyone': {
      'companyId': 'company',
      'audience': 'everyone',
      'recipientIds': {'alice': true, 'bob': true},
      'subject': 'Meeting',
      'message': 'Please attend at 9 AM.',
      'actorName': 'Admin',
      'createdAt': 1789344000000,
    },
    'individual': {
      'companyId': 'company',
      'audience': 'specific',
      'recipientIds': {'alice': true},
      'subject': 'Schedule update',
      'message': 'Your shift starts at 10 AM.',
      'createdAt': 1789344060000,
    },
    'old': {
      'companyId': 'company',
      'audience': 'specific',
      'recipientIds': {'alice': true},
      'subject': 'Last year',
      'createdAt': 1757808000000,
    },
    'other': {
      'companyId': 'company',
      'audience': 'specific',
      'recipientIds': {'bob': true},
      'subject': 'Private',
    },
  };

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
    queries.add('$orderBy>=$startAt');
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

void main() {
  test(
    'recipient sees recent group and individual announcements with details',
    () async {
      final db = _AnnouncementsDb();
      final repository = AnnouncementRepository(rtdb: db);
      final since = DateTime.fromMillisecondsSinceEpoch(1788000000000);
      final items = await repository.listForRecipient('alice', since: since);
      expect(items.map((item) => item.id), ['individual', 'everyone']);
      expect(items.last.subject, 'Meeting');
      expect(items.last.message, 'Please attend at 9 AM.');
      expect(items.last.actorName, 'Admin');
      expect(items.last.createdAt, isNotNull);
      expect(
        await repository.listForRecipient('unaddressed', since: since),
        isEmpty,
      );
      expect(db.queries, everyElement('createdAt>=1788000000000'));
    },
  );
}
