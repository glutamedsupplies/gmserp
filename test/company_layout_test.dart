import 'package:flutter_test/flutter_test.dart';
import 'package:new_gmserp/models/staff_assignment.dart';
import 'package:new_gmserp/services/company_repository.dart';
import 'package:new_gmserp/services/rtdb/rtdb_paths.dart';
import 'package:new_gmserp/services/rtdb/rtdb_service.dart';

/// Path-addressed in-memory tree standing in for the database root.
class _TreeDb implements RtdbService {
  final root = <String, dynamic>{};
  final reads = <String>[];

  List<String> _parts(String path) =>
      path.split('/').where((p) => p.isNotEmpty).toList();

  Object? _at(String path) {
    Object? node = root;
    for (final part in _parts(path)) {
      if (node is! Map) return null;
      node = node[part];
    }
    return node;
  }

  void _put(String path, Object? value) {
    final parts = _parts(path);
    var node = root;
    for (final part in parts.take(parts.length - 1)) {
      node = (node[part] ??= <String, dynamic>{}) as Map<String, dynamic>;
    }
    if (value == null) {
      node.remove(parts.last);
    } else {
      node[parts.last] = RtdbService.deepValue(value);
    }
  }

  @override
  Future<Map<String, dynamic>?> getMap(String path) async {
    reads.add(path);
    final value = _at(path);
    return value is Map ? RtdbService.deepMap(value) : null;
  }

  @override
  Future<Map<String, Map<String, dynamic>>> getChildren(String path) async {
    reads.add(path);
    return RtdbService.mapOrListChildrenDeep(_at(path));
  }

  @override
  Future<void> set(String path, Map<String, dynamic> data) async =>
      _put(path, data);

  @override
  Future<void> merge(String path, Map<String, dynamic> data) async {
    for (final entry in data.entries) {
      _put('$path/${entry.key}', entry.value);
    }
  }

  @override
  Future<void> remove(String path) async => _put(path, null);

  @override
  Future<void> updatePaths(Map<String, Object?> updates) async {
    for (final entry in updates.entries) {
      _put(entry.key, entry.value);
    }
  }

  var _keys = 0;
  @override
  String newKey(String parentPath) => 'k${_keys++}';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, dynamic> _nestedCompany(String name) => RtdbService.deepMap({
  'companyId': name.toUpperCase(),
  'name': name,
  'staff': {
    'u1': {'userId': 'u1', 'email': 'u1@x.com', 'accessLevel': 'admin'},
  },
  'roles': {
    'r1': {'name': 'Cook'},
  },
  'tasks': {
    't1': {'title': 'Prep', 'roleId': 'r1'},
  },
});

void main() {
  setUp(RtdbService.clearReadCache);

  test('stamps on split-out company children wake company screens', () {
    expect(RtdbPaths.stampKeyFor('companyStaff/c1/u1'), 'companyStaff/c1');
    expect(RtdbPaths.stampAffects('companyStaff/c1', 'companies'), isTrue);
    expect(RtdbPaths.stampAffects('companyTasks/c1', 'companies/c1'), isTrue);
    expect(RtdbPaths.stampAffects('companyRoles/c1', 'companies/c2'), isFalse);
    expect(RtdbPaths.stampAffects('companyStaff/c1', 'companyStaff'), isTrue);
  });

  test('migration moves children out atomically and flags the company', () async {
    final db = _TreeDb();
    db.root['companies'] = {'a': _nestedCompany('a'), 'b': _nestedCompany('b')};
    final repo = CompanyRepository(rtdb: db);

    final result = await repo.migrateToSplitLayout();

    expect(result.companies, 2);
    expect((result.staff, result.roles, result.tasks), (2, 2, 2));
    expect(result.failures, isEmpty);
    final a = db.root['companies']['a'] as Map;
    expect(a.keys, unorderedEquals(['companyId', 'name', 'layoutVersion']));
    expect(db.root['companyStaff']['a']['u1']['email'], 'u1@x.com');
    expect(db.root['companyRoles']['b']['r1']['name'], 'Cook');
    expect(db.root['companyTasks']['a']['t1']['title'], 'Prep');

    final again = await repo.migrateToSplitLayout();
    expect(again.companies, 0);
  });

  test('moved companies read and write the new nodes only', () async {
    final db = _TreeDb();
    db.root['companies'] = {'a': _nestedCompany('a'), 'b': _nestedCompany('b')};
    final repo = CompanyRepository(rtdb: db);
    await repo.migrateToSplitLayout();
    RtdbService.clearReadCache();

    expect((await repo.listStaff('a')).single.userId, 'u1');
    expect((await repo.listRoles('a')).single.name, 'Cook');
    expect((await repo.listTasks('a')).single.title, 'Prep');
    expect(
      (await repo.getAssignment(companyId: 'a', userId: 'u1'))?.accessLevel,
      'admin',
    );

    await repo.assignStaff(
      companyId: 'a',
      assignment: StaffAssignment(
        userId: 'u2',
        username: 'two',
        email: '',
        jobRole: '',
      ),
    );
    await repo.addRole(companyId: 'a', name: 'Server');
    await repo.addTask(companyId: 'a', title: 'Serve');
    expect((db.root['companyStaff']['a'] as Map).keys, contains('u2'));
    expect(db.root['companyRoles']['a'], hasLength(2));
    expect(db.root['companyTasks']['a'], hasLength(2));
    expect((db.root['companies']['a'] as Map).containsKey('staff'), isFalse);
    expect((db.root['companies']['a'] as Map).containsKey('roles'), isFalse);
    expect((db.root['companies']['a'] as Map).containsKey('tasks'), isFalse);

    RtdbService.clearReadCache();
    db.reads.clear();
    final members = await repo.listCompaniesForMember(userId: 'u2');
    expect(members.map((c) => c.firestoreId), ['a']);
    expect(
      db.reads,
      isNot(contains(RtdbPaths.companyStaff)),
      reason: 'members are found by their own staff record',
    );
    expect(await repo.listAllTasks(), hasLength(3));
    expect(await repo.listAllRoles(), hasLength(3));
    expect(await repo.listAllStaffMemberships(), hasLength(3));

    await repo.removeUserFromAllCompanies(userId: 'u1');
    expect(db.root['companyStaff']['a'].containsKey('u1'), isFalse);
    expect(db.root['companyStaff']['b'].containsKey('u1'), isFalse);
  });

  test('companies not yet moved keep the nested layout', () async {
    final db = _TreeDb();
    db.root['companies'] = {'a': _nestedCompany('a')};
    final repo = CompanyRepository(rtdb: db);

    expect((await repo.listStaff('a')).single.userId, 'u1');
    expect((await repo.listTasks('a')).single.title, 'Prep');
    expect(await repo.listAllRoles(), hasLength(1));
    expect(
      (await repo.listCompaniesForMember(userId: 'x', email: 'U1@x.com'))
          .single
          .firestoreId,
      'a',
    );

    await repo.addTask(companyId: 'a', title: 'Clean');
    expect(db.root['companies']['a']['tasks'], hasLength(2));
    expect(db.root.containsKey('companyTasks'), isFalse);
    expect(db.reads, isNot(contains(RtdbPaths.companyStaff)));
  });
}
