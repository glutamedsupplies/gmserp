import 'dart:async';
import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:new_gmserp/services/rtdb/rtdb_rest_reader.dart';
import 'package:new_gmserp/services/rtdb/rtdb_service.dart';

void main() {
  test('authenticates reads and refreshes a rejected token once', () async {
    final refreshes = <bool>[];
    final requests = <Uri>[];
    final reader = RtdbRestReader(
      databaseUrl: 'https://example.firebaseio.com/',
      tokenProvider: (refresh) async {
        refreshes.add(refresh);
        return refresh ? 'fresh-token' : 'old-token';
      },
      clientFactory: () => MockClient((request) async {
        requests.add(request.url);
        return requests.length == 1
            ? http.Response('{"error":"Auth token is expired"}', 401)
            : http.Response('{"name":"Company"}', 200);
      }),
    );
    expect(await reader.get('/companies/acme/'), {'name': 'Company'});
    expect(refreshes, [false, true]);
    expect(requests.last.path, '/companies/acme.json');
    expect(requests.last.queryParameters['auth'], 'fresh-token');
  });

  test('keeps permission denial as an error instead of empty data', () async {
    var calls = 0;
    final reader = RtdbRestReader(
      databaseUrl: 'https://example.firebaseio.com',
      tokenProvider: (_) async => 'token',
      clientFactory: () => MockClient((_) async {
        calls++;
        return http.Response('{"error":"Permission denied"}', 401);
      }),
    );
    await expectLater(
      reader.get('companies'),
      throwsA(
        isA<FirebaseException>().having(
          (error) => error.code,
          'code',
          'permission-denied',
        ),
      ),
    );
    expect(calls, 2);
  });

  test('does not expose authenticated URLs in connection errors', () async {
    final reader = RtdbRestReader(
      databaseUrl: 'https://example.firebaseio.com',
      tokenProvider: (_) async => 'private-token',
      clientFactory: () => MockClient((request) async {
        throw http.ClientException('Connection failed', request.url);
      }),
    );
    await expectLater(
      reader.get('companies'),
      throwsA(
        isA<FirebaseException>().having(
          (error) => error.toString(),
          'message',
          isNot(contains('private-token')),
        ),
      ),
    );
  });

  test('times out a stalled request', () async {
    final reader = RtdbRestReader(
      databaseUrl: 'https://example.firebaseio.com',
      tokenProvider: (_) async => null,
      timeout: const Duration(milliseconds: 10),
      clientFactory: () => MockClient((_) => Completer<http.Response>().future),
    );
    await expectLater(
      reader.get('companies'),
      throwsA(isA<TimeoutException>()),
    );
  });

  test(
    'Windows polling reads maps, lists and null without native Firebase',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        RtdbService.clearReadCache();
      });
      final responses = <Object?>[
        {
          'name': 'Company',
          'staff': {
            'u1': {'active': true},
          },
        },
        [
          null,
          {'name': 'Company'},
        ],
        null,
      ];
      final service = RtdbService(
        restReader: RtdbRestReader(
          databaseUrl: 'https://example.firebaseio.com',
          tokenProvider: (_) async => 'token',
          clientFactory: () => MockClient(
            (_) async => http.Response(jsonEncode(responses.removeAt(0)), 200),
          ),
        ),
      );
      expect((await service.getMap('companies/acme'))?['name'], 'Company');
      expect(await service.getChildren('companies'), {
        '1': {'name': 'Company'},
      });
      expect(await service.getMap('companies/missing'), isNull);
      expect(responses, isEmpty);
    },
  );

  test('Windows writes go straight to the server over REST', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      RtdbService.clearReadCache();
    });
    final requests = <http.Request>[];
    final service = RtdbService(
      restReader: RtdbRestReader(
        databaseUrl: 'https://example.firebaseio.com',
        tokenProvider: (_) async => 'token',
        clientFactory: () => MockClient((request) async {
          requests.add(request);
          return http.Response('', 204);
        }),
      ),
    );
    Map<String, Object?> body(http.Request request) =>
        jsonDecode(request.body) as Map<String, Object?>;

    await service.set('timeEntries/e1', {
      'status': 'open',
      'timeIn': DateTime.fromMillisecondsSinceEpoch(1000),
      'timeOut': null,
    });
    await service.merge('timeEntries/e1', {'status': 'closed'});
    await service.updatePaths({'timeEntries/e2/userDay': 'u|2026-09-18'});
    await service.remove('timeEntries/e1');
    await pumpEventQueue();

    final writes = requests
        .where((r) => !r.url.path.startsWith('/changes'))
        .toList();
    expect(
      [for (final r in writes) '${r.method} ${r.url.path}'],
      [
        'PUT /timeEntries/e1.json',
        'PATCH /timeEntries/e1.json',
        'PATCH /.json',
        'DELETE /timeEntries/e1.json',
      ],
    );
    expect(body(writes[0]), {'status': 'open', 'timeIn': 1000});
    expect(body(writes[2]), {'timeEntries/e2/userDay': 'u|2026-09-18'});
    expect(writes.first.url.queryParameters['print'], 'silent');
    expect(writes.first.url.queryParameters['auth'], 'token');

    final stamp = requests.firstWhere((r) => r.url.path == '/changes.json');
    expect(stamp.method, 'PATCH');
    expect(body(stamp)['timeEntries'], {'.sv': 'timestamp'});
  });

  test('single reads are cached until this device writes there', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      RtdbService.clearReadCache();
    });
    RtdbService.clearReadCache();
    final gets = <String>[];
    final service = RtdbService(
      restReader: RtdbRestReader(
        databaseUrl: 'https://example.firebaseio.com',
        tokenProvider: (_) async => 'token',
        clientFactory: () => MockClient((request) async {
          if (request.method == 'GET') gets.add(request.url.path);
          return http.Response(jsonEncode({'name': 'A'}), 200);
        }),
      ),
    );

    await service.getMap('users/u1');
    await service.getMap('users/u1');
    expect(gets, ['/users/u1.json']);

    await service.merge('users/u1', {'name': 'B'});
    await service.getMap('users/u1');
    expect(gets, ['/users/u1.json', '/users/u1.json']);

    await service.getValue('changes/_any');
    await service.getValue('changes/_any');
    expect(gets.where((path) => path == '/changes/_any.json'), hasLength(2));
  });

  test('a rejected REST write is reported, not ignored', () async {
    final reader = RtdbRestReader(
      databaseUrl: 'https://example.firebaseio.com',
      tokenProvider: (_) async => 'token',
      clientFactory: () => MockClient(
        (_) async => http.Response('{"error":"Permission denied"}', 403),
      ),
    );
    await expectLater(
      reader.write('PUT', 'timeEntries/e1', {'status': 'open'}),
      throwsA(
        isA<FirebaseException>().having(
          (error) => error.code,
          'code',
          'permission-denied',
        ),
      ),
    );
  });
}
