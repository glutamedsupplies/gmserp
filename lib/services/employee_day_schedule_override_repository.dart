import '../models/company_model.dart';
import '../models/employee_day_schedule_override.dart';
import '../models/employee_time_card_profile.dart';
import '../models/user_model.dart';
import 'rtdb/rtdb_paths.dart';
import 'rtdb/rtdb_queries.dart';
import 'rtdb/rtdb_service.dart';

class EmployeeDayScheduleOverrideRepository {
  EmployeeDayScheduleOverrideRepository({RtdbService? rtdb})
    : _rtdb = rtdb ?? RtdbService();

  final RtdbService _rtdb;

  static const String collectionName = RtdbPaths.timeCardDayOverrides;

  String _path(String id) => '${RtdbPaths.timeCardDayOverrides}/$id';

  Future<List<EmployeeDayScheduleOverride>> _load(
    Future<Map<String, Map<String, dynamic>>> Function() read,
  ) async {
    try {
      final children = await read();
      return children.entries
          .map(
            (entry) => EmployeeDayScheduleOverride.fromFirestore(
              id: entry.key,
              data: entry.value,
            ),
          )
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<List<EmployeeDayScheduleOverride>> listByCompanyId(
    String companyId, {
    String? companyDocumentId,
  }) {
    return _load(
      () => queryCompanyChildren(
        _rtdb,
        RtdbPaths.timeCardDayOverrides,
        companyId: companyId,
        companyDocumentId: companyDocumentId,
      ),
    );
  }

  Future<List<EmployeeDayScheduleOverride>> listForUserCompany({
    required String userId,
    required String companyId,
    String? companyDocumentId,
  }) async {
    final docId = companyDocumentId?.trim() ?? '';
    final mine = await _load(
      () => queryUserChildren(
        _rtdb,
        RtdbPaths.timeCardDayOverrides,
        userId: userId,
      ),
    );
    return mine
        .where(
          (item) =>
              item.companyId == companyId ||
              item.companyDocumentId == companyId ||
              (docId.isNotEmpty &&
                  (item.companyId == docId || item.companyDocumentId == docId)),
        )
        .toList();
  }

  Future<EmployeeDayScheduleOverride?> findForUserDate({
    required String userId,
    required String companyId,
    String? companyDocumentId,
    required String workDate,
  }) async {
    final items = await listForUserCompany(
      userId: userId,
      companyId: companyId,
      companyDocumentId: companyDocumentId,
    );
    for (final item in items) {
      if (item.workDate == workDate) return item;
    }
    return null;
  }

  Future<void> setDayOverride({
    required UserModel actor,
    required CompanyModel company,
    required String employeeId,
    required String workDate,
    required bool dayOff,
    bool emergencyLeave = false,
    bool unpaidLeave = false,
    bool pioneeringLeave = false,
    bool regularWorkDay = false,
    String note = '',
    DayShiftSchedule? shift,
  }) async {
    if (shift != null &&
        (dayOff ||
            emergencyLeave ||
            unpaidLeave ||
            pioneeringLeave ||
            !shift.isWorkDay)) {
      throw StateError('Custom hours require a working day.');
    }
    if (regularWorkDay &&
        (dayOff || emergencyLeave || unpaidLeave || pioneeringLeave)) {
      throw StateError('Choose only one attendance status.');
    }
    if ((dayOff ? 1 : 0) +
            (emergencyLeave ? 1 : 0) +
            (unpaidLeave ? 1 : 0) +
            (pioneeringLeave ? 1 : 0) >
        1) {
      throw StateError('Choose only one attendance status.');
    }
    if (emergencyLeave && note.trim().isEmpty) {
      throw StateError('A note is required for emergency leave.');
    }
    final existing = await findForUserDate(
      userId: employeeId,
      companyId: company.id,
      companyDocumentId: company.firestoreId,
      workDate: workDate,
    );

    if (!dayOff &&
        !emergencyLeave &&
        !unpaidLeave &&
        !pioneeringLeave &&
        !regularWorkDay &&
        shift == null) {
      if (existing != null) {
        await _rtdb.remove(_path(existing.id));
      }
      return;
    }

    final id = existing?.id ?? _rtdb.newKey(RtdbPaths.timeCardDayOverrides);
    final actorName = actor.username.trim().isNotEmpty
        ? actor.username.trim()
        : actor.email;
    final data = EmployeeDayScheduleOverride(
      id: id,
      userId: employeeId,
      companyId: company.id,
      companyDocumentId: company.firestoreId,
      workDate: workDate,
      isDayOff: dayOff,
      isRegularWorkDay: regularWorkDay,
      isEmergencyLeave: emergencyLeave,
      isUnpaidLeave: unpaidLeave,
      isPioneeringLeave: pioneeringLeave,
      shift: shift,
      note: emergencyLeave ? note.trim() : '',
      setById: actor.id,
      setByName: actorName,
      createdAt: existing?.createdAt,
    ).toFirestore();

    await _rtdb.set(_path(id), data);
  }
}
