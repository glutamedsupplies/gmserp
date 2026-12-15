import '../core/utils/company_id.dart';
import '../core/utils/firebase_data.dart';
import '../core/utils/password_hasher.dart';
import '../models/company_job_role.dart';
import '../models/company_model.dart';
import '../models/company_task.dart';
import '../models/employee_time_card_profile.dart';
import '../models/staff_assignment.dart';
import '../models/time_card_profile_change.dart';
import '../models/time_in_qr.dart';
import '../models/user_model.dart';
import '../models/user_role.dart';
import 'rtdb/rtdb_paths.dart';
import 'rtdb/rtdb_service.dart';
import 'time_card_profile_change_repository.dart';

class CompanyRepository {
  CompanyRepository({
    RtdbService? rtdb,
    TimeCardProfileChangeRepository? profileChanges,
  }) : _rtdb = rtdb ?? RtdbService(),
       _profileChanges = profileChanges ?? TimeCardProfileChangeRepository();

  final RtdbService _rtdb;
  final TimeCardProfileChangeRepository _profileChanges;

  static const String collectionName = RtdbPaths.companies;

  /// Companies with this `layoutVersion` keep staff, roles and tasks in
  /// [RtdbPaths.companyStaff], [RtdbPaths.companyRoles] and
  /// [RtdbPaths.companyTasks]; older ones nest them under `companies/{docId}`.
  static const int splitLayoutVersion = 2;

  static bool _isSplit(Map<String, dynamic>? data) =>
      parseFirebaseInt(data?['layoutVersion']) >= splitLayoutVersion;

  String _companyPath(String companyId) => '${RtdbPaths.companies}/$companyId';

  String _childRoot(_CompanyRef company, String legacyKey, String collection) =>
      company.split
      ? '$collection/${company.docId}'
      : '${_companyPath(company.docId)}/$legacyKey';

  String _staffRoot(_CompanyRef company) =>
      _childRoot(company, 'staff', RtdbPaths.companyStaff);

  String _rolesRoot(_CompanyRef company) =>
      _childRoot(company, 'roles', RtdbPaths.companyRoles);

  String _tasksRoot(_CompanyRef company) =>
      _childRoot(company, 'tasks', RtdbPaths.companyTasks);

  String _staffPath(_CompanyRef company, String userId) =>
      '${_staffRoot(company)}/$userId';

  /// [legacyKey] children of every company, from whichever layout each uses.
  Future<Map<String, Map<String, Map<String, dynamic>>>> _childrenByCompany(
    Map<String, Map<String, dynamic>> companies,
    String legacyKey,
    String collection,
  ) async {
    final moved = companies.values.any(_isSplit)
        ? await _rtdb.getChildren(collection)
        : const <String, Map<String, dynamic>>{};
    return {
      for (final entry in companies.entries)
        entry.key: mapOrListChildren(
          _isSplit(entry.value) ? moved[entry.key] : entry.value[legacyKey],
        ),
    };
  }

  Future<List<CompanyModel>> listCompaniesForMember({
    required String userId,
    String? email,
  }) async {
    final companies = await _rtdb.getChildren(RtdbPaths.companies);
    // Split companies: read only this user's staff record in each.
    final splitIds = [
      for (final entry in companies.entries)
        if (_isSplit(entry.value)) entry.key,
    ];
    final ownRecords = await Future.wait([
      for (final docId in splitIds)
        _rtdb.getMap('${RtdbPaths.companyStaff}/$docId/$userId'),
    ]);
    final memberIds = {
      for (var i = 0; i < splitIds.length; i++)
        if (ownRecords[i] != null) splitIds[i],
    };

    final needle = email?.trim().toLowerCase() ?? '';
    bool listed(Map<String, Map<String, dynamic>> staff) =>
        staff.containsKey(userId) ||
        staff.entries.any((member) {
          final assignment = StaffAssignment.fromFirestore(
            id: member.key,
            data: member.value,
          );
          return assignment.userId == userId ||
              (needle.isNotEmpty &&
                  assignment.email.trim().toLowerCase() == needle);
        });
    for (final entry in companies.entries) {
      if (!_isSplit(entry.value) && listed(mapOrListChildren(entry.value['staff']))) {
        memberIds.add(entry.key);
      }
    }
    // Staff saved under another key (older imports) are only found by
    // scanning, so that full read is left for users found nowhere else.
    if (memberIds.isEmpty && splitIds.isNotEmpty) {
      final allStaff = await _rtdb.getChildren(RtdbPaths.companyStaff);
      for (final docId in splitIds) {
        if (listed(mapOrListChildren(allStaff[docId]))) memberIds.add(docId);
      }
    }

    final matches = [
      for (final entry in companies.entries)
        if (memberIds.contains(entry.key))
          CompanyModel.fromFirestore(id: entry.key, data: entry.value),
    ]..sort((a, b) => a.name.compareTo(b.name));
    return matches;
  }

  Future<bool> isCompanyMember({
    required String companyId,
    required String userId,
    String? email,
  }) async {
    final assignment = await getAssignment(
      companyId: companyId,
      userId: userId,
      email: email,
    );
    return assignment != null;
  }

  Future<List<CompanyModel>> listCompanies() async {
    final children = await _rtdb.getChildren(RtdbPaths.companies);
    final companies = children.entries
        .map(
          (entry) =>
              CompanyModel.fromFirestore(id: entry.key, data: entry.value),
        )
        .toList();
    companies.sort((a, b) => a.name.compareTo(b.name));
    return companies;
  }

  Future<CompanyModel> getCompanyById(String companyId) async {
    final raw = companyId.trim();
    final id = CompanyId.normalize(raw);

    for (final key in {id, raw, companyId}) {
      if (key.isEmpty) continue;
      final data = await _rtdb.getMap(_companyPath(key));
      if (data != null) {
        return CompanyModel.fromFirestore(id: key, data: data);
      }
    }

    final match = await _findByCompanyId(id) ??
        (id.isEmpty ? null : await _scanByCodeOrName(id));
    if (match != null) {
      return CompanyModel.fromFirestore(id: match.key, data: match.value);
    }

    throw StateError('Company not found.');
  }

  Future<CompanyModel> createCompany({
    required String companyId,
    required String name,
    required String password,
    required String staffPassword,
    required String createdBy,
  }) async {
    final id = CompanyId.normalize(companyId);
    final existing = await _rtdb.getMap(_companyPath(id));
    if (existing != null) {
      throw StateError('That company ID is already in use.');
    }

    final founderHash = PasswordHasher.hash(password.trim());
    final staffHash = PasswordHasher.hash(staffPassword.trim());
    await _rtdb.set(_companyPath(id), {
      'companyId': id,
      'name': name.trim(),
      'passwordHash': founderHash,
      'staffPasswordHash': staffHash,
      'createdBy': createdBy,
      'createdAt': serverTimestamp(),
      'updatedAt': serverTimestamp(),
    });

    final now = DateTime.now();
    return CompanyModel(
      id: id,
      name: name.trim(),
      passwordHash: founderHash,
      staffPasswordHash: staffHash,
      createdBy: createdBy,
      createdAt: now,
      updatedAt: now,
    );
  }

  Future<void> updateCompany({
    required String id,
    required String name,
    String? newPassword,
    String? newStaffPassword,
  }) async {
    final docId = (await _resolve(id)).docId;
    final data = <String, dynamic>{
      'name': name.trim(),
      'updatedAt': serverTimestamp(),
    };
    if (newPassword != null && newPassword.isNotEmpty) {
      data['passwordHash'] = PasswordHasher.hash(newPassword.trim());
    }
    if (newStaffPassword != null && newStaffPassword.isNotEmpty) {
      data['staffPasswordHash'] = PasswordHasher.hash(newStaffPassword.trim());
    }
    await _rtdb.merge(_companyPath(docId), data);
  }

  Future<void> updateLogoUrl({
    required String companyId,
    required String logoUrl,
  }) async {
    final docId = (await _resolve(companyId)).docId;
    await _rtdb.merge(_companyPath(docId), {
      'logoUrl': logoUrl,
      'updatedAt': serverTimestamp(),
    });
  }

  /// Latest company record with a time-in QR token, creating one if missing.
  /// [regenerate] replaces it, invalidating every printed copy of the old one.
  Future<CompanyModel> ensureTimeInQrToken(
    String companyId, {
    bool regenerate = false,
  }) async {
    final docId = (await _resolve(companyId)).docId;
    final data = await _rtdb.getMap(_companyPath(docId)) ?? <String, dynamic>{};
    final company = CompanyModel.fromFirestore(id: docId, data: data);
    if (company.timeInQrToken.isNotEmpty && !regenerate) return company;
    final token = TimeInQr.newToken();
    await _rtdb.merge(_companyPath(docId), {'timeInQrToken': token});
    return CompanyModel.fromFirestore(
      id: docId,
      data: {...data, 'timeInQrToken': token},
    );
  }

  /// Fresh company record, bypassing any cached company list.
  Future<CompanyModel?> fetchCompany(String companyId) async {
    final docId = (await _resolve(companyId)).docId;
    final data = await _rtdb.getMap(_companyPath(docId));
    return data == null ? null : CompanyModel.fromFirestore(id: docId, data: data);
  }

  bool matchesFounderPassword({
    required CompanyModel company,
    required String password,
  }) {
    return PasswordHasher.matches(
      plainText: password,
      hash: company.passwordHash,
    );
  }

  bool matchesStaffCode({required CompanyModel company, required String code}) {
    final plain = code.trim();
    if (plain.isEmpty || company.staffPasswordHash.isEmpty) return false;
    return PasswordHasher.matches(
      plainText: plain,
      hash: company.staffPasswordHash,
    );
  }

  bool unlockCompany({
    required CompanyModel company,
    required String password,
  }) {
    return matchesStaffCode(company: company, code: password);
  }

  Future<void> deleteCompany({
    required CompanyModel company,
    required String password,
  }) async {
    if (!matchesFounderPassword(company: company, password: password)) {
      throw StateError('Incorrect company password.');
    }

    final docId = (await _resolve(company.id)).docId;
    _splitRefs.removeWhere((_, ref) => ref.docId == docId);
    await _rtdb.updatePaths({
      '${RtdbPaths.companyStaff}/$docId': null,
      '${RtdbPaths.companyRoles}/$docId': null,
      '${RtdbPaths.companyTasks}/$docId': null,
      _companyPath(docId): null,
    });
  }

  Future<List<StaffAssignment>> listStaff(String companyId) async =>
      _listStaff(await _resolve(companyId));

  Future<List<StaffAssignment>> listStaffByDocumentId(String documentId) =>
      listStaff(documentId);

  Future<List<StaffAssignment>> _listStaff(_CompanyRef company) async {
    final snapshot = await _rtdb.getChildren(_staffRoot(company));
    return snapshot.entries
        .map(
          (entry) =>
              StaffAssignment.fromFirestore(id: entry.key, data: entry.value),
        )
        .toList();
  }

  Future<List<StaffMembershipListing>> listAllStaffMemberships() async {
    final children = await _rtdb.getChildren(RtdbPaths.companies);
    final staffByCompany = await _childrenByCompany(
      children,
      'staff',
      RtdbPaths.companyStaff,
    );
    final listings = <StaffMembershipListing>[];
    for (final entry in children.entries) {
      try {
        final company = CompanyModel.fromFirestore(
          id: entry.key,
          data: entry.value,
        );
        for (final member in (staffByCompany[entry.key] ?? const {}).entries) {
          listings.add(
            StaffMembershipListing(
              companyDocumentId: entry.key,
              company: company,
              assignment: StaffAssignment.fromFirestore(
                id: member.key,
                data: member.value,
              ),
            ),
          );
        }
      } catch (_) {}
    }
    return listings;
  }

  Future<StaffAssignment?> getAssignment({
    required String companyId,
    required String userId,
    String? email,
  }) async {
    final company = await _resolve(companyId);
    try {
      final data = await _rtdb.getMap(_staffPath(company, userId));
      if (data != null) {
        return StaffAssignment.fromFirestore(id: userId, data: data);
      }
    } catch (_) {}

    try {
      final staff = await _listStaff(company);
      final needle = email?.trim().toLowerCase();
      for (final member in staff) {
        if (member.userId == userId) return member;
        if (needle != null &&
            needle.isNotEmpty &&
            member.email.trim().toLowerCase() == needle) {
          return member;
        }
      }
    } catch (_) {}
    return null;
  }

  Future<void> assignStaff({
    required String companyId,
    required StaffAssignment assignment,
  }) async {
    final company = await _resolve(companyId);
    await _rtdb.merge(_staffPath(company, assignment.userId), {
      ...assignment.toFirestore(),
      'userId': assignment.userId,
      'updatedAt': serverTimestamp(),
    });
  }

  /// Replaces [timeCardWeek] entirely (non-numeric `d1`…`d7` keys) so RTDB
  /// does not coerce weekday maps into arrays and wipe Saturday/Sunday.
  ///
  /// When [actor] is set and the profile changed, writes an audit row to
  /// [RtdbPaths.timeCardProfileChanges] for the Activity / Notifications page.
  Future<TimeCardProfileChange?> saveStaffTimeCardProfile({
    required String companyId,
    required String userId,
    required EmployeeTimeCardProfile profile,
    String? companyDocumentId,
    String companyName = '',
    String employeeName = '',
    String employeeEmail = '',
    String? actorId,
    String actorName = '',
    List<String> recipientIds = const [],
  }) async {
    final company = await _resolve(companyId);
    final docId = company.docId;
    final existing = await getAssignment(companyId: companyId, userId: userId);
    if (existing == null) {
      throw StateError('Could not load the existing employee rate. Try again.');
    }
    final previousProfile = existing.timeCardProfile;

    final staffPath = _staffPath(company, userId);
    final rateChanged = profile.dailyRate != previousProfile.dailyRate;
    final effective = profile.rateEffectiveFrom;
    if (!profile.dailyRate.isFinite || profile.dailyRate < 0) {
      throw StateError('Daily rate must be a valid nonnegative amount.');
    }
    if (rateChanged &&
        (effective == null ||
            !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(effective))) {
      throw StateError('Choose when the new daily rate takes effect.');
    }
    await _rtdb.merge(staffPath, {
      'timeCardDailyRate': profile.dailyRate,
      if (rateChanged && previousProfile.rateHistory.isEmpty)
        'timeCardRateHistory/0001-01-01': previousProfile.dailyRate,
      if (rateChanged) 'timeCardRateHistory/$effective': profile.dailyRate,
      'timeCardWeek': profile.weeklySchedule.toFirestore(),
      'updatedAt': serverTimestamp(),
    });

    final actor = actorId?.trim() ?? '';
    if (actor.isEmpty ||
        TimeCardProfileChange.profilesEqual(previousProfile, profile)) {
      return null;
    }

    final recipients = recipientIds.toSet()
      ..add(userId)
      ..add(actor);
    return _profileChanges.create(
      companyId: companyId,
      companyDocumentId: companyDocumentId ?? docId,
      companyName: companyName,
      employeeId: userId,
      employeeName: employeeName.isNotEmpty ? employeeName : existing.username,
      employeeEmail: employeeEmail.isNotEmpty ? employeeEmail : existing.email,
      actorId: actor,
      actorName: actorName.isNotEmpty ? actorName : 'Admin',
      previousRate: previousProfile.dailyRate,
      newRate: profile.dailyRate,
      rateEffectiveFrom: rateChanged ? effective : null,
      previousScheduleSummary: previousProfile.weeklySchedule.summaryLabel,
      newScheduleSummary: profile.weeklySchedule.summaryLabel,
      recipientIds: recipients.toList(),
    );
  }

  Future<int> getClockDeclineCount({
    required String companyId,
    required String userId,
  }) async {
    final counts = await getClockDeclineCounts(
      members: [(companyId: companyId, userId: userId)],
    );
    return counts['$companyId|$userId'] ?? 0;
  }

  /// One staff fetch per company instead of one RTDB read per employee.
  Future<Map<String, int>> getClockDeclineCounts({
    required Iterable<({String companyId, String userId})> members,
  }) async {
    final byCompany = <String, Set<String>>{};
    for (final member in members) {
      final companyId = member.companyId.trim();
      final userId = member.userId.trim();
      if (companyId.isEmpty || userId.isEmpty) continue;
      byCompany.putIfAbsent(companyId, () => {}).add(userId);
    }

    final out = <String, int>{};
    for (final entry in byCompany.entries) {
      final staff = await _rtdb.getChildren(
        _staffRoot(await _resolve(entry.key)),
      );
      for (final userId in entry.value) {
        final data = staff[userId];
        final count = data == null
            ? 0
            : parseFirebaseInt(data['clockDeclineCount']);
        out['${entry.key}|$userId'] = count;
      }
    }
    return out;
  }

  Future<void> incrementClockDeclineCount({
    required String companyId,
    required String userId,
  }) async {
    final company = await _resolve(companyId);
    await _rtdb.merge(_staffPath(company, userId), {
      'clockDeclineCount': increment(1),
      'updatedAt': serverTimestamp(),
    });
  }

  Future<void> resetClockDeclineCount({
    required String companyId,
    required String userId,
  }) async {
    final company = await _resolve(companyId);
    await _rtdb.merge(_staffPath(company, userId), {
      'clockDeclineCount': 0,
      'updatedAt': serverTimestamp(),
    });
  }

  Future<void> ensureStaffMember({
    required String companyId,
    required UserModel user,
    UserRole accessLevel = UserRole.employee,
    bool overwriteAccessLevel = false,
  }) async {
    final existing = await getAssignment(companyId: companyId, userId: user.id);
    final level = accessLevel == UserRole.admin
        ? UserRole.admin
        : UserRole.employee;
    final resolvedAccess =
        (!overwriteAccessLevel &&
            existing != null &&
            existing.accessLevel.trim().isNotEmpty)
        ? existing.accessLevel
        : level.storageValue;
    await assignStaff(
      companyId: companyId,
      assignment: StaffAssignment(
        userId: user.id,
        username: user.username,
        email: user.email,
        roleId: existing?.roleId ?? '',
        jobRole: existing?.jobRole ?? '',
        tasks: existing?.tasks ?? const [],
        accessLevel: resolvedAccess,
        clockDeclineCount: existing?.clockDeclineCount ?? 0,
        timeCardProfile: existing?.timeCardProfile,
      ),
    );
  }

  Future<void> setStaffAccessLevel({
    required String companyId,
    required String userId,
    required UserRole accessLevel,
  }) async {
    final existing = await getAssignment(companyId: companyId, userId: userId);
    if (existing == null) return;
    final level = accessLevel == UserRole.admin
        ? UserRole.admin
        : UserRole.employee;
    await assignStaff(
      companyId: companyId,
      assignment: existing.copyWith(accessLevel: level.storageValue),
    );
  }

  Future<void> removeStaff({
    required String companyId,
    required String userId,
  }) async {
    await _rtdb.remove(_staffPath(await _resolve(companyId), userId));
  }

  Future<void> removeUserFromAllCompanies({required String userId}) async {
    RtdbService.invalidateCollections({
      RtdbPaths.companies,
      RtdbPaths.companyStaff,
    });
    final children = await _rtdb.getChildren(RtdbPaths.companies);
    final staffByCompany = await _childrenByCompany(
      children,
      'staff',
      RtdbPaths.companyStaff,
    );
    for (final entry in children.entries) {
      if (!(staffByCompany[entry.key]?.containsKey(userId) ?? false)) continue;
      try {
        final company = (docId: entry.key, split: _isSplit(entry.value));
        await _rtdb.remove(_staffPath(company, userId));
      } catch (_) {}
    }
  }

  Future<List<CompanyTaskListing>> listAllTasks() async {
    final children = await _rtdb.getChildren(RtdbPaths.companies);
    final tasksByCompany = await _childrenByCompany(
      children,
      'tasks',
      RtdbPaths.companyTasks,
    );
    final listings = <CompanyTaskListing>[];
    for (final entry in children.entries) {
      try {
        final company = CompanyModel.fromFirestore(
          id: entry.key,
          data: entry.value,
        );
        for (final task in _tasks(tasksByCompany[entry.key])) {
          listings.add(CompanyTaskListing(company: company, task: task));
        }
      } catch (_) {}
    }
    listings.sort((a, b) {
      final aDate = a.task.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final bDate = b.task.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final byDate = bDate.compareTo(aDate);
      if (byDate != 0) return byDate;
      return a.task.title.toLowerCase().compareTo(b.task.title.toLowerCase());
    });
    return listings;
  }

  Future<List<CompanyRoleListing>> listAllRoles() async {
    final children = await _rtdb.getChildren(RtdbPaths.companies);
    final rolesByCompany = await _childrenByCompany(
      children,
      'roles',
      RtdbPaths.companyRoles,
    );
    final listings = <CompanyRoleListing>[];
    for (final entry in children.entries) {
      try {
        final company = CompanyModel.fromFirestore(
          id: entry.key,
          data: entry.value,
        );
        for (final role in _roles(rolesByCompany[entry.key])) {
          listings.add(CompanyRoleListing(company: company, role: role));
        }
      } catch (_) {}
    }
    listings.sort((a, b) {
      final byName = a.role.name.toLowerCase().compareTo(
        b.role.name.toLowerCase(),
      );
      if (byName != 0) return byName;
      return a.company.name.toLowerCase().compareTo(
        b.company.name.toLowerCase(),
      );
    });
    return listings;
  }

  Future<List<CompanyJobRole>> listRoles(String companyId) async {
    final roles = _roles(
      await _rtdb.getChildren(_rolesRoot(await _resolve(companyId))),
    );
    roles.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return roles;
  }

  Future<CompanyJobRole> addRole({
    required String companyId,
    required String name,
    String description = '',
  }) async {
    final role = CompanyJobRole(
      id: _rtdb.newKey(RtdbPaths.companies),
      name: name.trim(),
      description: description.trim(),
    );
    final company = await _resolve(companyId);
    await _rtdb.set('${_rolesRoot(company)}/${role.id}', role.toFirestore());
    return role;
  }

  Future<CompanyJobRole> updateRole({
    required String companyId,
    required CompanyJobRole role,
    required String name,
    String description = '',
  }) async {
    final updated = role.copyWith(
      name: name.trim(),
      description: description.trim(),
    );
    final company = await _resolve(companyId);
    final docId = company.docId;
    await _rtdb.set('${_rolesRoot(company)}/${role.id}', updated.toFirestore());

    if (updated.name != role.name) {
      final fanOutErrors = <Object>[];
      final companyTasks = await listTasks(docId);
      for (final task in companyTasks) {
        if (task.roleId != role.id) continue;
        try {
          await updateTask(
            companyId: docId,
            task: task,
            title: task.title,
            description: task.description,
            roleId: task.roleId,
            roleName: updated.name,
          );
        } catch (error) {
          fanOutErrors.add(error);
        }
      }

      try {
        final members = await listStaff(docId);
        for (final member in members) {
          if (member.roleId != role.id) continue;
          await assignStaff(
            companyId: docId,
            assignment: member.copyWith(jobRole: updated.name),
          );
        }
      } catch (error) {
        fanOutErrors.add(error);
      }

      if (fanOutErrors.isNotEmpty) {
        throw StateError(
          'Role saved, but ${fanOutErrors.length} linked staff/task '
          'update(s) failed.',
        );
      }
    }

    return updated;
  }

  Future<void> deleteRole({
    required String companyId,
    required String roleId,
  }) async {
    await _rtdb.remove('${_rolesRoot(await _resolve(companyId))}/$roleId');
  }

  Future<List<CompanyTask>> listTasks(String companyId) async {
    final tasks = _tasks(
      await _rtdb.getChildren(_tasksRoot(await _resolve(companyId))),
    );
    tasks.sort((a, b) {
      final aDate = a.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final bDate = b.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      return bDate.compareTo(aDate);
    });
    return tasks;
  }

  Future<CompanyTask> addTask({
    required String companyId,
    required String title,
    String description = '',
    String roleId = '',
    String roleName = '',
  }) async {
    final now = DateTime.now();
    final task = CompanyTask(
      id: _rtdb.newKey(RtdbPaths.companies),
      title: title.trim(),
      description: description.trim(),
      roleId: roleId.trim(),
      roleName: roleName.trim(),
      createdAt: now,
    );
    final payload = {...task.toFirestore(), 'createdAt': now.toIso8601String()};
    final company = await _resolve(companyId);
    await _rtdb.set('${_tasksRoot(company)}/${task.id}', payload);
    return task;
  }

  Future<CompanyTask> updateTask({
    required String companyId,
    required CompanyTask task,
    required String title,
    String description = '',
    String? roleId,
    String? roleName,
  }) async {
    final updated = task.copyWith(
      title: title.trim(),
      description: description.trim(),
      roleId: roleId ?? task.roleId,
      roleName: roleName ?? task.roleName,
      updatedAt: DateTime.now(),
    );
    final payload = {
      ...updated.toFirestore(),
      if (updated.createdAt != null)
        'createdAt': updated.createdAt!.toIso8601String(),
      'updatedAt': updated.updatedAt!.toIso8601String(),
    };
    final company = await _resolve(companyId);
    await _rtdb.set('${_tasksRoot(company)}/${task.id}', payload);
    return updated;
  }

  Future<void> deleteTask({
    required String companyId,
    required String taskId,
  }) async {
    await _rtdb.remove('${_tasksRoot(await _resolve(companyId))}/$taskId');
  }

  /// Moves every company still on the nested layout to
  /// [splitLayoutVersion]. Each company's copy, delete and flag go in one
  /// atomic write, so no reader ever sees it half-moved. App builds that
  /// predate the split layout stop seeing staff, roles and tasks afterwards.
  Future<CompanyLayoutMigrationResult> migrateToSplitLayout() async {
    RtdbService.invalidateCollections({RtdbPaths.companies});
    final docIds = (await _rtdb.getChildren(RtdbPaths.companies)).keys;
    var companies = 0, staff = 0, roles = 0, tasks = 0;
    final failures = <String>[];
    for (final docId in docIds) {
      try {
        final data = await _rtdb.getMap(_companyPath(docId));
        if (data == null || _isSplit(data)) continue;
        final moved = {
          RtdbPaths.companyStaff: mapOrListChildren(data['staff']),
          RtdbPaths.companyRoles: mapOrListChildren(data['roles']),
          RtdbPaths.companyTasks: mapOrListChildren(data['tasks']),
        };
        await _rtdb.updatePaths({
          for (final entry in moved.entries)
            '${entry.key}/$docId': entry.value.isEmpty ? null : entry.value,
          '${_companyPath(docId)}/staff': null,
          '${_companyPath(docId)}/roles': null,
          '${_companyPath(docId)}/tasks': null,
          '${_companyPath(docId)}/layoutVersion': splitLayoutVersion,
        });
        companies++;
        staff += moved[RtdbPaths.companyStaff]!.length;
        roles += moved[RtdbPaths.companyRoles]!.length;
        tasks += moved[RtdbPaths.companyTasks]!.length;
      } catch (error) {
        failures.add('$docId: $error');
      }
    }
    return CompanyLayoutMigrationResult(
      companies: companies,
      staff: staff,
      roles: roles,
      tasks: tasks,
      failures: failures,
    );
  }

  /// Companies never move back to the nested layout, so split ones are
  /// remembered instead of re-reading the company record.
  final Map<String, _CompanyRef> _splitRefs = {};

  Future<_CompanyRef> _resolve(String companyId) async {
    final remembered = _splitRefs[companyId];
    if (remembered != null) return remembered;
    final ref = await _lookup(companyId);
    if (ref.split) _splitRefs[companyId] = ref;
    return ref;
  }

  Future<_CompanyRef> _lookup(String companyId) async {
    final raw = companyId.trim();
    final id = CompanyId.normalize(raw);
    for (final key in {id, raw, companyId}) {
      if (key.isEmpty) continue;
      final data = await _rtdb.getMap(_companyPath(key));
      if (data != null) return (docId: key, split: _isSplit(data));
    }
    final byCode = await _findByCompanyId(id);
    if (byCode != null) {
      return (docId: byCode.key, split: _isSplit(byCode.value));
    }
    final scanned = await _scanByCodeOrName(raw);
    if (scanned != null) {
      return (docId: scanned.key, split: _isSplit(scanned.value));
    }
    return (docId: id.isNotEmpty ? id : raw, split: false);
  }

  /// Last resort for records whose stored code is not normalized, or a
  /// lookup by company name: reads the whole company list.
  Future<MapEntry<String, Map<String, dynamic>>?> _scanByCodeOrName(
    String raw,
  ) async {
    final id = CompanyId.normalize(raw);
    final needle = raw.toLowerCase();
    for (final entry in (await _rtdb.getChildren(RtdbPaths.companies)).entries) {
      final data = entry.value;
      final name = data['name']?.toString().trim().toLowerCase() ?? '';
      final stored = CompanyId.normalize(data['companyId']?.toString() ?? '');
      if (name == needle || (id.isNotEmpty && stored == id)) return entry;
    }
    return null;
  }

  /// The company whose record's `companyId` or `id` is [id], by index.
  Future<MapEntry<String, Map<String, dynamic>>?> _findByCompanyId(
    String id,
  ) async {
    if (id.isEmpty) return null;
    for (final field in const ['companyId', 'id']) {
      final matches = await _rtdb.queryChildren(
        RtdbPaths.companies,
        orderBy: field,
        equalTo: id,
      );
      if (matches.isNotEmpty) return matches.entries.first;
    }
    return null;
  }

  static List<CompanyTask> _tasks(Map<String, Map<String, dynamic>>? raw) => [
    for (final entry in (raw ?? const {}).entries)
      CompanyTask.fromFirestore(id: entry.key, data: entry.value),
  ];

  static List<CompanyJobRole> _roles(Map<String, Map<String, dynamic>>? raw) =>
      [
        for (final entry in (raw ?? const {}).entries)
          CompanyJobRole.fromFirestore(id: entry.key, data: entry.value),
      ];
}

typedef _CompanyRef = ({String docId, bool split});

class CompanyLayoutMigrationResult {
  const CompanyLayoutMigrationResult({
    required this.companies,
    required this.staff,
    required this.roles,
    required this.tasks,
    required this.failures,
  });

  final int companies;
  final int staff;
  final int roles;
  final int tasks;
  final List<String> failures;

  String get summary {
    final moved =
        'Moved $companies ${companies == 1 ? 'company' : 'companies'}: '
        '$staff staff, $roles roles, $tasks tasks.';
    return failures.isEmpty
        ? moved
        : '$moved ${failures.length} failed: ${failures.join('; ')}';
  }
}
