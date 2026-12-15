import '../../core/utils/realtime_page.dart';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/constants/app_routes.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/responsive.dart';
import '../../core/utils/snackbar_helper.dart';
import '../../models/employee_day_schedule_override.dart';
import '../../models/leave_request.dart';
import '../../models/company_model.dart';
import '../../models/loaded_periods.dart';
import '../../models/staff_assignment.dart';
import '../../models/time_card_table.dart';
import '../../models/time_card_salary.dart';
import '../../models/time_entry.dart';
import '../../models/user_role.dart';
import '../../providers/auth_provider.dart';
import '../../providers/company_provider.dart';
import '../../providers/time_card_settings_provider.dart';
import '../../services/employee_day_schedule_override_repository.dart';
import '../../services/leave_request_repository.dart';
import '../../services/rtdb/rtdb_service.dart';
import '../../services/time_card_change_request_repository.dart';
import '../../services/time_entry_repository.dart';
import '../../widgets/app_loading_card.dart';
import '../../widgets/compact_page.dart';
import '../../widgets/dashboard_scaffold.dart';
import '../../widgets/load_older_prompt.dart';
import '../../widgets/time_card_month_filter.dart';
import '../../widgets/time_card_report_table.dart';
import 'time_card_png_preview_screen.dart';

class SuperAdminTimeCardDetailsScreen extends StatefulWidget {
  const SuperAdminTimeCardDetailsScreen({super.key});

  @override
  State<SuperAdminTimeCardDetailsScreen> createState() =>
      _SuperAdminTimeCardDetailsScreenState();
}

class _SuperAdminTimeCardDetailsScreenState
    extends State<SuperAdminTimeCardDetailsScreen>
    with RealtimePage {
  @override
  List<String> get realtimePaths => const [
    'companies',
    'users',
    'timeEntries',
    'leaveRequests',
    'timeCardDayOverrides',
    'timeCardSettings',
  ];

  @override
  Future<void> refreshRealtimeData() async {
    final companies = context.read<CompanyProvider>();
    await companies.loadCompanies();
    if (!mounted) return;
    final company = _activeCompany(
      companies,
      _isSuperAdmin(context.read<AuthProvider>().user?.role),
    );
    if (company == null) return;
    await companies.loadStaff(company.id);
    await companies.loadStaffUsers();
    if (!mounted) return;
    _loadedCompanyId = null;
    await _loadCompanyData(company.id, companyDocumentId: company.firestoreId);
  }

  final _timeEntriesRepo = TimeEntryRepository();
  final _leaveRepo = LeaveRequestRepository();
  final _dayOverrideRepo = EmployeeDayScheduleOverrideRepository();
  final _changeRequestRepo = TimeCardChangeRequestRepository();

  String? _loadedCompanyId;
  String? _companyId;
  bool _bootstrapped = false;
  bool _loading = false;
  String? _error;
  List<TimeEntry> _companyEntries = [];
  List<LeaveRequest> _companyLeaves = [];
  List<EmployeeDayScheduleOverride> _companyDayOverrides = [];

  final _periods = LoadedPeriods();
  bool _loadingPeriod = false;

  TimeCardPeriodFilter _periodFilter = cutoffFilterFor(DateTime.now());
  DateTime _viewDate = DateTime(
    DateTime.now().year,
    DateTime.now().month,
    DateTime.now().day,
  );
  String? _employeeFilterId; // null = all employees
  String _statusFilter = 'All';
  String _search = '';
  final _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _bootstrap());
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  bool _isSuperAdmin(UserRole? role) => role == UserRole.superAdmin;

  Future<void> _bootstrap() async {
    if (_bootstrapped) return;
    _bootstrapped = true;

    context.read<TimeCardSettingsProvider>().ensureLoaded();
    final auth = context.read<AuthProvider>().user;
    final companies = context.read<CompanyProvider>();

    if (_isSuperAdmin(auth?.role)) {
      await companies.loadCompanies();
      if (!mounted) return;
      final initial =
          companies.selectedCompany?.id ??
          (companies.companies.isNotEmpty
              ? companies.companies.first.id
              : null);
      if (initial != null) {
        await _selectCompany(initial, resetFilters: false);
      }
      return;
    }

    final company = companies.selectedCompany;
    if (company == null) return;
    await companies.loadStaff(company.id);
    companies.loadStaffUsers();
    await _loadCompanyData(company.id, companyDocumentId: company.firestoreId);
  }

  Future<void> _selectCompany(
    String companyId, {
    bool resetFilters = true,
  }) async {
    CompanyModel? company;
    for (final item in context.read<CompanyProvider>().companies) {
      if (item.id == companyId) {
        company = item;
        break;
      }
    }

    setState(() {
      _companyId = companyId;
      if (resetFilters) {
        _employeeFilterId = null;
        _statusFilter = 'All';
        _search = '';
        _searchController.clear();
      }
      _loadedCompanyId = null;
    });

    final companies = context.read<CompanyProvider>();
    await companies.loadStaff(companyId);
    companies.loadStaffUsers();
    await _loadCompanyData(companyId, companyDocumentId: company?.firestoreId);
  }

  CompanyModel? _activeCompany(CompanyProvider companies, bool isSuperAdmin) {
    if (isSuperAdmin) {
      final id = _companyId;
      if (id == null) return null;
      for (final company in companies.companies) {
        if (company.id == id) return company;
      }
      return null;
    }
    return companies.selectedCompany;
  }

  Future<void> _loadCompanyData(
    String companyId, {
    String? companyDocumentId,
  }) async {
    if (!mounted) return;
    if (_loadedCompanyId == companyId && _companyEntries.isNotEmpty) return;
    setState(() {
      if (!isRealtimeRefresh) _loading = true;
      _error = null;
      _loadedCompanyId = companyId;
    });

    _periods.useOwner(companyId);
    final range = defaultLoadRange(DateTime.now());
    _periods.add(range.start, range.end);

    try {
      final results = await Future.wait([
        _fetchLoadedPeriods(companyId, companyDocumentId),
        _leaveRepo.listByCompanyId(companyId),
        _dayOverrideRepo
            .listByCompanyId(companyId, companyDocumentId: companyDocumentId)
            .catchError((Object _) => <EmployeeDayScheduleOverride>[]),
      ]);
      if (!mounted || _loadedCompanyId != companyId) return;
      setState(() {
        _companyEntries = results[0] as List<TimeEntry>;
        _companyLeaves = results[1] as List<LeaveRequest>;
        _companyDayOverrides = results[2] as List<EmployeeDayScheduleOverride>;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || _loadedCompanyId != companyId) return;
      setState(() {
        _companyEntries = [];
        _companyLeaves = [];
        _companyDayOverrides = [];
        _loading = false;
        _error = 'Unable to load employee time cards for this company.';
      });
    }
  }

  Future<List<TimeEntry>> _fetchLoadedPeriods(
    String companyId,
    String? companyDocumentId,
  ) async {
    final batches = await Future.wait([
      for (final range in _periods.ranges)
        _timeEntriesRepo.listForCompanyPeriod(
          companyId,
          companyDocumentId: companyDocumentId,
          start: parseWorkDateString(range.start)!,
          end: parseWorkDateString(range.end)!,
        ),
    ]);
    return {
      for (final batch in batches)
        for (final entry in batch) entry.id: entry,
    }.values.toList();
  }

  /// Downloads one older period the user asked for and keeps it loaded.
  Future<void> _loadPeriod(CompanyModel company, DateRange bounds) async {
    if (_loadingPeriod) return;
    setState(() => _loadingPeriod = true);
    try {
      final entries = await _timeEntriesRepo.listForCompanyPeriod(
        company.id,
        companyDocumentId: company.firestoreId,
        start: bounds.start,
        end: bounds.end,
      );
      if (!mounted || _loadedCompanyId != company.id) return;
      _periods.add(bounds.start, bounds.end);
      final ids = {for (final entry in entries) entry.id};
      setState(() {
        _companyEntries = [
          ...entries,
          ..._companyEntries.where((entry) => !ids.contains(entry.id)),
        ];
      });
    } catch (_) {
      if (mounted) {
        SnackBarHelper.showError(context, 'Could not load that period.');
      }
    } finally {
      if (mounted) setState(() => _loadingPeriod = false);
    }
  }

  List<StaffAssignment> _staffMembers(CompanyProvider companies) {
    final members = [...companies.staff]
      ..sort(
        (a, b) => a.username.toLowerCase().compareTo(b.username.toLowerCase()),
      );
    return members.where((member) {
      final role = companies.userById(member.userId)?.role;
      return role == UserRole.employee;
    }).toList();
  }

  List<StaffTimeCardSource> _sourcesForFilter(List<StaffAssignment> staff) {
    final selected = _employeeFilterId == null
        ? staff
        : staff.where((m) => m.userId == _employeeFilterId).toList();

    final query = _search.trim().toLowerCase();
    final filtered = query.isEmpty
        ? selected
        : selected.where((m) {
            return m.username.toLowerCase().contains(query) ||
                m.email.toLowerCase().contains(query);
          }).toList();

    return _sourcesForMembers(filtered);
  }

  List<StaffTimeCardSource> _sourcesForMembers(List<StaffAssignment> members) {
    return members.map((member) {
      return StaffTimeCardSource(
        userId: member.userId,
        username: member.username,
        entries: _companyEntries
            .where((entry) => entry.userId == member.userId)
            .toList(),
        leaves: _companyLeaves
            .where((leave) => leave.userId == member.userId)
            .toList(),
        weeklySchedule: member.timeCardProfile.weeklySchedule,
        dayOverrides: overridesForUser(
          overrides: _companyDayOverrides,
          userId: member.userId,
        ),
      );
    }).toList();
  }

  List<TimeCardTableRow> _filteredRows(List<TimeCardTableRow> rows) {
    if (_statusFilter == 'All') return rows;
    if (_statusFilter == 'Early Out') {
      return rows.where((row) => row.isEarlyOut).toList();
    }
    if (_statusFilter == 'Late & Early Out') {
      return rows
          .where((row) => row.status == 'Late' && row.isEarlyOut)
          .toList();
    }
    return rows.where((row) => row.status == _statusFilter).toList();
  }

  void _openPngPreview({
    required CompanyModel company,
    required List<StaffAssignment> staff,
    required List<StaffTimeCardSource> sources,
    required List<TimeCardTableRow> rows,
    required String totalHours,
    required DateTime now,
    required TimeCardSchedule globalSchedule,
  }) {
    String employeeName = 'All employees';
    String employeeEmail = '${sources.length} staff';

    if (_employeeFilterId != null) {
      for (final member in staff) {
        if (member.userId == _employeeFilterId) {
          employeeName = member.username;
          employeeEmail = member.email;
          break;
        }
      }
    }

    final rates = {
      for (final member in staff)
        member.userId: member.timeCardProfile.dailyRate,
    };
    final names = {for (final member in staff) member.userId: member.username};
    final entriesByUser = <String, List<TimeEntry>>{};
    for (final entry in _companyEntries) {
      entriesByUser.putIfAbsent(entry.userId, () => []).add(entry);
    }
    final weeklySchedules = {
      for (final member in staff)
        member.userId: member.timeCardProfile.weeklySchedule,
    };
    final salaryBreakdowns = computeSalaryBreakdowns(
      rows: rows,
      dailyRatesByUserId: rates,
      rateHistoriesByUserId: {
        for (final member in staff)
          member.userId: member.timeCardProfile.rateHistory,
      },
      namesByUserId: names,
      entriesByUserId: entriesByUser,
      weeklySchedulesByUserId: weeklySchedules,
      dayOverrides: _companyDayOverrides,
      globalSchedule: globalSchedule,
    );
    final leaveYtdByUser = leaveDaysYtdByUserId(
      dayOverrides: _companyDayOverrides,
      leaves: _companyLeaves,
      userIds: salaryBreakdowns.map((item) => item.employeeId),
      year: _viewDate.year,
    );

    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TimeCardPngPreviewScreen(
          employeeName: employeeName,
          employeeEmail: employeeEmail,
          companyName: company.name,
          companyId: company.companyId,
          filter: _periodFilter,
          rows: rows,
          totalHours: totalHours,
          generatedAt: now,
          periodDate: _viewDate,
          salaryBreakdowns: salaryBreakdowns,
          leaveDaysYtdByUserId: leaveYtdByUser,
          highlightEmployeeId: _employeeFilterId,
        ),
      ),
    );
  }

  void _openAllEmployeeSalaries({
    required CompanyModel company,
    required List<StaffAssignment> staff,
    required DateTime now,
    required TimeCardSchedule globalSchedule,
  }) {
    final allSources = _sourcesForMembers(staff);
    final rows = buildStaffTimeCardTableRows(
      staff: allSources,
      filter: _periodFilter,
      now: now,
      viewDate: _viewDate,
      schedule: globalSchedule,
    );
    final rowsByEmployee = <String, List<TimeCardTableRow>>{};
    for (final row in rows) {
      rowsByEmployee.putIfAbsent(row.employeeId, () => []).add(row);
    }

    final breakdowns =
        [
          for (final member in staff)
            computeEmployeeSalaryBreakdown(
              employeeId: member.userId,
              employeeName: member.username,
              dailyRate: member.timeCardProfile.dailyRate,
              rateHistory: member.timeCardProfile.rateHistory,
              rows: rowsByEmployee[member.userId] ?? const [],
              entries: _companyEntries
                  .where((entry) => entry.userId == member.userId)
                  .toList(),
              weeklySchedule: member.timeCardProfile.weeklySchedule,
              dayOverrides: overridesForUser(
                overrides: _companyDayOverrides,
                userId: member.userId,
              ),
              globalSchedule: globalSchedule,
            ),
        ]..sort(
          (a, b) => a.employeeName.toLowerCase().compareTo(
            b.employeeName.toLowerCase(),
          ),
        );

    final leaveYtdByUser = leaveDaysYtdByUserId(
      dayOverrides: _companyDayOverrides,
      leaves: _companyLeaves,
      userIds: breakdowns.map((item) => item.employeeId),
      year: _viewDate.year,
    );
    final totalHours = formatDurationShort(
      totalDurationForRows(
        _companyEntries,
        _periodFilter,
        now,
        viewDate: _viewDate,
      ),
    );

    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TimeCardPngPreviewScreen(
          employeeName: 'Salary Summary - All employees',
          employeeEmail: '',
          companyName: company.name,
          companyId: company.companyId,
          filter: _periodFilter,
          rows: rows,
          totalHours: totalHours,
          periodDate: _viewDate,
          generatedAt: now,
          salaryBreakdowns: breakdowns,
          leaveDaysYtdByUserId: leaveYtdByUser,
          showSalarySummary: true,
        ),
      ),
    );
  }

  Future<void> _openEditEntryModal({
    required CompanyModel company,
    required TimeCardTableRow row,
    required List<StaffAssignment> staff,
  }) async {
    StaffAssignment? member;
    for (final m in staff) {
      if (m.userId == row.employeeId) {
        member = m;
        break;
      }
    }
    if (member == null) return;
    final selectedMember = member;

    final localCandidates =
        _companyEntries
            .where(
              (e) => e.userId == row.employeeId && e.workDate == row.workDate,
            )
            .toList()
          ..sort((a, b) => a.timeIn.compareTo(b.timeIn));
    final localExisting = localCandidates.isEmpty
        ? null
        : localCandidates.first;

    // Live Firestore lookup — don't rely only on the in-memory cache.
    TimeEntry? existing = await _timeEntriesRepo.findPriorEntry(
      userId: selectedMember.userId,
      companyId: company.id,
      companyDocumentId: company.firestoreId,
      workDate: row.workDate,
      entryId: localExisting?.id,
    );
    existing ??= localExisting;

    if (!mounted) return;

    final authRole = context.read<AuthProvider>().user?.role;
    final asSuperAdmin = _isSuperAdmin(authRole);
    if (!asSuperAdmin) {
      final pending = await _changeRequestRepo.findPendingForWorkDate(
        employeeId: selectedMember.userId,
        companyId: company.id,
        companyDocumentId: company.firestoreId,
        workDate: row.workDate,
      );
      if (!mounted) return;
      if (pending != null) {
        await showDialog<void>(
          context: context,
          builder: (dialogContext) {
            return AlertDialog(
              title: const Text('Request already pending'),
              content: Text(
                'A time-change request for ${selectedMember.username} on '
                '${row.workDate} is already waiting for Super Admin review.\n\n'
                'You can submit again only after it is approved or rejected.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('OK'),
                ),
              ],
            );
          },
        );
        return;
      }
    }

    final workDate = parseWorkDateString(row.workDate) ?? _viewDate;
    final baselineTimeIn =
        existing?.timeIn ?? parseClockTimeOnDate(workDate, row.timeIn);
    final baselineTimeOut = existing != null
        ? existing.timeOut
        : parseClockTimeOnDate(workDate, row.timeOut);

    TimeOfDay timeIn = baselineTimeIn == null
        ? const TimeOfDay(hour: 9, minute: 0)
        : TimeOfDay(hour: baselineTimeIn.hour, minute: baselineTimeIn.minute);
    var isActive = baselineTimeIn != null && baselineTimeOut == null;
    TimeOfDay timeOut = baselineTimeOut == null
        ? const TimeOfDay(hour: 18, minute: 0)
        : TimeOfDay(hour: baselineTimeOut.hour, minute: baselineTimeOut.minute);

    final scheduledOff = !selectedMember.timeCardProfile.weeklySchedule
        .isWorkDay(workDate);
    var markAsDayOff = isForcedEmployeeDayOff(
      overrides: _companyDayOverrides,
      userId: selectedMember.userId,
      workDate: row.workDate,
    );
    var markAsEmergency = isEmployeeEmergencyLeave(
      overrides: _companyDayOverrides,
      userId: selectedMember.userId,
      workDate: row.workDate,
    );
    var markAsUnpaidLeave = isEmployeeUnpaidLeave(
      overrides: _companyDayOverrides,
      userId: selectedMember.userId,
      workDate: row.workDate,
    );
    var markAsPioneeringLeave = isEmployeePioneeringLeave(
      overrides: _companyDayOverrides,
      userId: selectedMember.userId,
      workDate: row.workDate,
    );
    var regularWorkDay = isEmployeeRegularWorkDay(
      overrides: _companyDayOverrides,
      userId: selectedMember.userId,
      workDate: row.workDate,
    );
    final wasRegularWorkDay = regularWorkDay;
    var restoreOnly = false;
    var emergencyNote = '';
    for (final override in _companyDayOverrides) {
      if (override.userId == selectedMember.userId &&
          override.workDate == row.workDate &&
          override.isEmergencyLeave) {
        emergencyNote = override.note;
      }
    }
    String? noteError;
    DayShiftSchedule? savedShift;
    for (final override in _companyDayOverrides) {
      if (override.userId == selectedMember.userId &&
          override.workDate == row.workDate) {
        savedShift = override.shift;
      }
    }
    var customSchedule = savedShift != null;
    var dateShift =
        (savedShift ??
                selectedMember.timeCardProfile.weeklySchedule.forDate(workDate))
            .copyWith(isWorkDay: true);
    var scheduleOnly = false;

    final currentSummary = baselineTimeIn == null
        ? 'No prior record on file'
        : '${formatClockTime(baselineTimeIn)} → '
              '${baselineTimeOut == null ? 'Open' : formatClockTime(baselineTimeOut)}';

    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        var saving = false;

        return StatefulBuilder(
          builder: (dialogContext, setStateDialog) {
            Future<void> pickTimeIn() async {
              final picked = await showTimePicker(
                context: dialogContext,
                initialTime: timeIn,
              );
              if (picked == null) return;
              setStateDialog(() => timeIn = picked);
            }

            Future<void> pickTimeOut() async {
              final picked = await showTimePicker(
                context: dialogContext,
                initialTime: timeOut,
              );
              if (picked == null) return;
              setStateDialog(() => timeOut = picked);
            }

            return AlertDialog(
              title: Text(
                _isSuperAdmin(context.read<AuthProvider>().user?.role)
                    ? 'Edit attendance'
                    : 'Request time change',
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (!_isSuperAdmin(context.read<AuthProvider>().user?.role))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Text(
                          'Changes are sent to Super Admin for approval before they are saved.',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Text(
                        'Current: $currentSummary',
                        style: Theme.of(context).textTheme.bodySmall
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                    if (asSuperAdmin &&
                        (row.status == 'On Leave' ||
                            row.status == 'Off' ||
                            scheduledOff ||
                            markAsDayOff ||
                            markAsEmergency ||
                            markAsUnpaidLeave ||
                            markAsPioneeringLeave ||
                            regularWorkDay))
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Make regular working day'),
                        subtitle: const Text(
                          'Clears leave or day off for this date only. Save without adding attendance times.',
                        ),
                        value: restoreOnly,
                        onChanged: saving
                            ? null
                            : (value) => setStateDialog(() {
                                restoreOnly = value;
                                regularWorkDay = value || wasRegularWorkDay;
                                if (value) {
                                  regularWorkDay = true;
                                  markAsDayOff = false;
                                  markAsEmergency = false;
                                  markAsUnpaidLeave = false;
                                  markAsPioneeringLeave = false;
                                  noteError = null;
                                }
                              }),
                      ),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Mark this day as day off'),
                      subtitle: Text(
                        scheduledOff
                            ? 'Weekly schedule marks this weekday as off. '
                                  'Use Make regular working day to override this date.'
                            : 'Applies only to ${row.workDate}. The employee weekly '
                                  'schedule in time card settings stays the same.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      value: markAsDayOff,
                      onChanged: saving
                          ? null
                          : (value) => setStateDialog(() {
                              markAsDayOff = value;
                              if (value) {
                                regularWorkDay = false;
                                restoreOnly = false;
                              }
                              if (value) {
                                markAsEmergency = false;
                                markAsUnpaidLeave = false;
                                markAsPioneeringLeave = false;
                              }
                            }),
                    ),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Mark this day as emergency leave'),
                      subtitle: const Text(
                        'No salary is paid. Applies only to this date and '
                        'removes its time in and time out.',
                      ),
                      value: markAsEmergency,
                      onChanged: saving
                          ? null
                          : (value) => setStateDialog(() {
                              markAsEmergency = value;
                              if (value) {
                                regularWorkDay = false;
                                restoreOnly = false;
                              }
                              if (value) {
                                markAsDayOff = false;
                                markAsUnpaidLeave = false;
                                markAsPioneeringLeave = false;
                              }
                              noteError = null;
                            }),
                    ),
                    if (asSuperAdmin)
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Mark this day as unpaid leave'),
                        subtitle: const Text(
                          'Adds leave directly without a request. No salary is paid, and attendance times are removed.',
                        ),
                        value: markAsUnpaidLeave,
                        onChanged: saving
                            ? null
                            : (value) => setStateDialog(() {
                                markAsUnpaidLeave = value;
                                if (value) {
                                  regularWorkDay = false;
                                  restoreOnly = false;
                                  markAsDayOff = false;
                                  markAsEmergency = false;
                                  markAsPioneeringLeave = false;
                                  customSchedule = false;
                                  scheduleOnly = false;
                                  noteError = null;
                                }
                              }),
                      ),
                    if (asSuperAdmin)
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Mark this day as Pioneering Leave'),
                        subtitle: const Text(
                          'Adds paid leave directly without a request. Pays the full daily rate and removes attendance times.',
                        ),
                        value: markAsPioneeringLeave,
                        onChanged: saving
                            ? null
                            : (value) => setStateDialog(() {
                                markAsPioneeringLeave = value;
                                if (value) {
                                  regularWorkDay = false;
                                  restoreOnly = false;
                                  markAsDayOff = false;
                                  markAsEmergency = false;
                                  markAsUnpaidLeave = false;
                                  customSchedule = false;
                                  scheduleOnly = false;
                                }
                              }),
                      ),
                    if (markAsPioneeringLeave)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                          'Status will show as Pioneering Leave for ${row.workDate}. Full daily rate will be paid.',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: AppColors.warning,
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                      ),
                    if (markAsUnpaidLeave)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                          'Status will show as On Leave for ${row.workDate}.',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: AppColors.warning,
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                      ),
                    if (markAsEmergency)
                      TextFormField(
                        initialValue: emergencyNote,
                        enabled: !saving,
                        minLines: 2,
                        maxLines: 4,
                        decoration: InputDecoration(
                          labelText: 'Emergency leave note (required)',
                          errorText: noteError,
                        ),
                        onChanged: (value) => emergencyNote = value,
                      ),
                    if (markAsDayOff) ...[
                      const SizedBox(height: 4),
                      Text(
                        'Status will show as Off for this date only. '
                        'Its time in and time out will be removed.',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: AppColors.warning,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 8),
                    ] else ...[
                      const Divider(height: 20),
                    ],
                    if (asSuperAdmin &&
                        !markAsDayOff &&
                        !markAsEmergency &&
                        !markAsUnpaidLeave &&
                        !markAsPioneeringLeave) ...[
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Use custom schedule for this date'),
                        subtitle: Text(
                          'Applies only to ${row.workDate}. Weekly schedule stays unchanged. '
                          'Turn off to use the weekly hours again.',
                        ),
                        value: customSchedule,
                        onChanged: saving
                            ? null
                            : (value) => setStateDialog(() {
                                customSchedule = value;
                                scheduleOnly = true;
                              }),
                      ),
                      if (customSchedule) ...[
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Scheduled time in'),
                          trailing: Text(dateShift.timeInLabel),
                          onTap: saving
                              ? null
                              : () async {
                                  final picked = await showTimePicker(
                                    context: dialogContext,
                                    initialTime: TimeOfDay(
                                      hour: dateShift.timeInHour,
                                      minute: dateShift.timeInMinute,
                                    ),
                                  );
                                  if (picked == null ||
                                      !dialogContext.mounted) {
                                    return;
                                  }
                                  setStateDialog(() {
                                    dateShift = dateShift.copyWith(
                                      timeInHour: picked.hour,
                                      timeInMinute: picked.minute,
                                    );
                                    scheduleOnly = true;
                                  });
                                },
                        ),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Scheduled time out'),
                          trailing: Text(dateShift.timeOutLabel),
                          onTap: saving
                              ? null
                              : () async {
                                  final picked = await showTimePicker(
                                    context: dialogContext,
                                    initialTime: TimeOfDay(
                                      hour: dateShift.timeOutHour,
                                      minute: dateShift.timeOutMinute,
                                    ),
                                  );
                                  if (picked == null ||
                                      !dialogContext.mounted) {
                                    return;
                                  }
                                  setStateDialog(() {
                                    dateShift = dateShift.copyWith(
                                      timeOutHour: picked.hour,
                                      timeOutMinute: picked.minute,
                                    );
                                    scheduleOnly = true;
                                  });
                                },
                        ),
                        const Text(
                          'A time out before time in ends on the following day.',
                        ),
                      ],
                      if (!restoreOnly)
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Save schedule only'),
                          subtitle: const Text(
                            'Keep actual attendance times unchanged.',
                          ),
                          value: scheduleOnly,
                          onChanged: saving
                              ? null
                              : (value) => setStateDialog(
                                  () => scheduleOnly = value ?? false,
                                ),
                        ),
                    ],
                    if (!restoreOnly &&
                        !scheduleOnly &&
                        !markAsDayOff &&
                        !markAsEmergency &&
                        !markAsUnpaidLeave &&
                        !markAsPioneeringLeave) ...[
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Time in'),
                        trailing: Text(
                          formatHourMinute12h(timeIn.hour, timeIn.minute),
                        ),
                        onTap: saving ? null : pickTimeIn,
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Still on shift (no time out)'),
                        value: isActive,
                        onChanged: saving
                            ? null
                            : (v) => setStateDialog(() => isActive = v),
                      ),
                      if (!isActive)
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Time out'),
                          trailing: Text(
                            formatHourMinute12h(timeOut.hour, timeOut.minute),
                          ),
                          onTap: saving ? null : pickTimeOut,
                        ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: saving
                      ? null
                      : () => Navigator.of(dialogContext).pop(),
                  child: const Text('Cancel'),
                ),
                ElevatedButton(
                  onPressed: saving
                      ? null
                      : () async {
                          if (markAsEmergency && emergencyNote.trim().isEmpty) {
                            setStateDialog(
                              () => noteError =
                                  'Enter a note for emergency leave.',
                            );
                            return;
                          }
                          if (customSchedule &&
                              !markAsDayOff &&
                              !markAsEmergency &&
                              !markAsUnpaidLeave &&
                              !markAsPioneeringLeave &&
                              dateShift.timeInHour == dateShift.timeOutHour &&
                              dateShift.timeInMinute ==
                                  dateShift.timeOutMinute) {
                            SnackBarHelper.showError(
                              context,
                              'Scheduled time in and time out must be different.',
                            );
                            return;
                          }
                          setStateDialog(() => saving = true);
                          try {
                            final authUser = context.read<AuthProvider>().user;
                            final companies = context.read<CompanyProvider>();
                            final asSuperAdmin = _isSuperAdmin(authUser?.role);

                            if (authUser == null) {
                              throw StateError('Sign in to save changes.');
                            }

                            final writes = <Future<Object?>>[
                              _dayOverrideRepo.setDayOverride(
                                actor: authUser,
                                company: company,
                                employeeId: selectedMember.userId,
                                workDate: row.workDate,
                                dayOff: markAsDayOff,
                                emergencyLeave: markAsEmergency,
                                unpaidLeave: markAsUnpaidLeave,
                                pioneeringLeave: markAsPioneeringLeave,
                                note: emergencyNote,
                                regularWorkDay: regularWorkDay,
                                shift:
                                    customSchedule &&
                                        !markAsDayOff &&
                                        !markAsEmergency &&
                                        !markAsUnpaidLeave &&
                                        !markAsPioneeringLeave
                                    ? dateShift
                                    : null,
                              ),
                            ];

                            Future<int>? removal;
                            if (markAsDayOff ||
                                markAsEmergency ||
                                markAsUnpaidLeave ||
                                markAsPioneeringLeave) {
                              removal = _timeEntriesRepo.removeEntriesForDates(
                                userId: selectedMember.userId,
                                companyId: company.id,
                                companyDocumentId: company.firestoreId,
                                start: workDate,
                                end: workDate,
                              );
                              writes.add(removal);
                            }

                            Future<void> saveTimes() async {
                              final newTimeIn = DateTime(
                                workDate.year,
                                workDate.month,
                                workDate.day,
                                timeIn.hour,
                                timeIn.minute,
                              );
                              final newTimeOut = isActive
                                  ? null
                                  : DateTime(
                                      workDate.year,
                                      workDate.month,
                                      workDate.day,
                                      timeOut.hour,
                                      timeOut.minute,
                                    );

                              if (asSuperAdmin) {
                                await _timeEntriesRepo.adminSaveEntry(
                                  entryId: existing?.id,
                                  userId: selectedMember.userId,
                                  userEmail: selectedMember.email,
                                  username: selectedMember.username,
                                  company: company,
                                  timeIn: newTimeIn,
                                  timeOut: newTimeOut,
                                );
                                await Future.wait([
                                  _changeRequestRepo.recordApprovedDirectEdit(
                                    actor: authUser,
                                    company: company,
                                    employeeId: selectedMember.userId,
                                    employeeName: selectedMember.username,
                                    employeeEmail: selectedMember.email,
                                    workDate: row.workDate,
                                    proposedTimeIn: newTimeIn,
                                    proposedTimeOut: newTimeOut,
                                    currentTimeIn: baselineTimeIn,
                                    currentTimeOut: baselineTimeOut,
                                    existingEntryId: existing?.id,
                                  ),
                                  companies.unlockEmployeeClockRequests(
                                    companyId: company.id,
                                    userId: selectedMember.userId,
                                  ),
                                ]);
                              } else {
                                await _changeRequestRepo.submit(
                                  requester: authUser,
                                  company: company,
                                  employeeId: selectedMember.userId,
                                  employeeName: selectedMember.username,
                                  employeeEmail: selectedMember.email,
                                  workDate: row.workDate,
                                  proposedTimeIn: newTimeIn,
                                  proposedTimeOut: newTimeOut,
                                  currentTimeIn: baselineTimeIn,
                                  currentTimeOut: baselineTimeOut,
                                  existingEntryId: existing?.id,
                                );
                              }
                            }

                            if (!restoreOnly &&
                                !scheduleOnly &&
                                !markAsDayOff &&
                                !markAsEmergency &&
                                !markAsUnpaidLeave &&
                                !markAsPioneeringLeave) {
                              writes.add(saveTimes());
                            }
                            await Future.wait(writes);
                            final removedNote =
                                removal != null && await removal > 0
                                ? ' Time in and time out removed.'
                                : '';

                            if (!mounted || !dialogContext.mounted) return;
                            Navigator.of(dialogContext).pop();
                            _loadedCompanyId = null;
                            _loadCompanyData(
                              company.id,
                              companyDocumentId: company.firestoreId,
                            );
                            if (restoreOnly) {
                              SnackBarHelper.showSuccess(
                                context,
                                'Regular working day restored.',
                              );
                            } else if (markAsEmergency) {
                              SnackBarHelper.showSuccess(
                                context,
                                'Emergency leave saved for ${row.workDate}. '
                                'No salary will be paid.$removedNote',
                              );
                            } else if (markAsUnpaidLeave) {
                              SnackBarHelper.showSuccess(
                                context,
                                'Unpaid leave saved for ${row.workDate}. '
                                'No salary will be paid.$removedNote',
                              );
                            } else if (markAsPioneeringLeave) {
                              SnackBarHelper.showSuccess(
                                context,
                                'Pioneering Leave saved for ${row.workDate}. '
                                'Full daily rate will be paid.$removedNote',
                              );
                            } else if (markAsDayOff) {
                              SnackBarHelper.showSuccess(
                                context,
                                'Day off saved for ${row.workDate}.$removedNote',
                              );
                            } else if (asSuperAdmin && scheduleOnly) {
                              SnackBarHelper.showSuccess(
                                context,
                                'Schedule updated for ${row.workDate} only.',
                              );
                            } else if (asSuperAdmin) {
                              SnackBarHelper.showSuccess(
                                context,
                                'Time entry updated.',
                              );
                            } else {
                              SnackBarHelper.showSuccess(
                                context,
                                'Change request sent to Super Admin.',
                              );
                            }
                          } catch (e) {
                            if (!mounted) return;
                            setStateDialog(() => saving = false);
                            SnackBarHelper.showError(
                              context,
                              e is StateError
                                  ? e.message
                                  : 'Could not submit time change.',
                            );
                          }
                        },
                  child: Text(
                    _isSuperAdmin(context.read<AuthProvider>().user?.role)
                        ? 'Save'
                        : 'Submit request',
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>().user;
    final companies = context.watch<CompanyProvider>();
    final schedule = context.watch<TimeCardSettingsProvider>().schedule;
    final isSuperAdmin = _isSuperAdmin(auth?.role);
    final company = _activeCompany(companies, isSuperAdmin);

    if (!isSuperAdmin && company != null && _loadedCompanyId != company.id) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        companies.loadStaff(company.id);
        _loadCompanyData(company.id, companyDocumentId: company.firestoreId);
      });
    }

    final staff = company == null
        ? <StaffAssignment>[]
        : _staffMembers(companies);
    final sources = _sourcesForFilter(staff);
    final now = DateTime.now();
    final viewBounds = periodBounds(_periodFilter, _viewDate);
    final periodLoaded = _periods.covers(viewBounds.start, viewBounds.end);
    final tableRows = _filteredRows(
      buildStaffTimeCardTableRows(
        staff: sources,
        filter: _periodFilter,
        now: now,
        viewDate: _viewDate,
        schedule: schedule,
      ),
    );
    final entriesForTotal = _employeeFilterId == null
        ? _companyEntries
        : _companyEntries
              .where((entry) => entry.userId == _employeeFilterId)
              .toList();
    final periodTotal = formatDurationShort(
      totalDurationForRows(
        entriesForTotal,
        _periodFilter,
        now,
        viewDate: _viewDate,
      ),
    );

    return DashboardScaffold(
      title: 'Time card details',
      currentRoute: AppRoutes.superAdminTimeCardDetails,
      child: Padding(
        padding: CompactPageStyle.of(context).pagePadding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (Responsive.isWebOrDesktopShell) ...[
              SizedBox(height: CompactPageStyle.of(context).cardGap),
            ] else ...[
              CompactPageHeader(
                title: 'Time card details',
                subtitle: isSuperAdmin
                    ? 'Review attendance by company, employee, and period.'
                    : company == null
                    ? 'Select a company to review employee time cards.'
                    : 'Attendance for ${company.name} · '
                          '${staff.length} staff · shift ${schedule.shiftStartLabel}',
              ),
              SizedBox(height: CompactPageStyle.of(context).sectionGap),
            ],
            if (!isSuperAdmin && company == null)
              const _MessageCard(
                icon: Icons.business_outlined,
                message: 'Open a company from Switch company to view all employee time cards.',
              )
            else if (isSuperAdmin && companies.companies.isEmpty)
              const _MessageCard(
                icon: Icons.business_outlined,
                message: 'No companies yet. Create a company first.',
              )
            else if (company == null)
              const _MessageCard(
                icon: Icons.business_outlined,
                message: 'Select a company to view employee time cards.',
              )
            else ...[
              _FilterBar(
                isSuperAdmin: isSuperAdmin,
                companies: isSuperAdmin ? companies.companies : const [],
                selectedCompanyId: _companyId,
                periodFilter: _periodFilter,
                viewDate: _viewDate,
                employeeFilterId: _employeeFilterId,
                statusFilter: _statusFilter,
                staff: staff,
                searchController: _searchController,
                onCompanyChanged: (companyId) {
                  if (companyId != null) _selectCompany(companyId);
                },
                onPeriodChanged: (value) =>
                    setState(() => _periodFilter = value),
                onViewDateChanged: (value) => setState(() => _viewDate = value),
                onEmployeeChanged: (value) =>
                    setState(() => _employeeFilterId = value),
                onStatusChanged: (value) =>
                    setState(() => _statusFilter = value),
                onSearchChanged: (value) => setState(() => _search = value),
                onRefresh: () async {
                  RtdbService.clearReadCache();
                  _loadedCompanyId = null;
                  await companies.loadStaff(company.id);
                  await _loadCompanyData(
                    company.id,
                    companyDocumentId: company.firestoreId,
                  );
                },
                onViewPressed: tableRows.isEmpty || !periodLoaded
                    ? null
                    : () => _openPngPreview(
                        company: company,
                        staff: staff,
                        sources: sources,
                        rows: tableRows,
                        totalHours: periodTotal,
                        now: now,
                        globalSchedule: schedule,
                      ),
                onViewAllPressed: !periodLoaded || staff.isEmpty
                    ? null
                    : () => _openAllEmployeeSalaries(
                        company: company,
                        staff: staff,
                        now: now,
                        globalSchedule: schedule,
                      ),
                staffCount: sources.length,
                rowCount: tableRows.length,
                present: tableRows.where((r) => r.status == 'Present').length,
                late: tableRows.where((r) => r.status == 'Late').length,
                absent: tableRows.where((r) => r.status == 'Absent').length,
                onLeave: tableRows
                    .where(
                      (r) =>
                          r.status == 'On Leave' ||
                          r.status == 'Pioneering Leave',
                    )
                    .length,
              ),
              const SizedBox(height: 6),
              Expanded(
                child: _loading
                    ? const AppLoadingView(
                        title: 'Loading time cards',
                        message: 'Fetching staff clock entries…',
                      )
                    : _error != null
                    ? _MessageCard(icon: Icons.error_outline, message: _error!)
                    : staff.isEmpty
                    ? const _MessageCard(
                        icon: Icons.groups_outlined,
                        message: 'No employees or admins are assigned to this company.',
                      )
                    : !periodLoaded
                    ? Align(
                        alignment: Alignment.topCenter,
                        child: LoadOlderPrompt(
                          message:
                              'Only the current cut-off is downloaded '
                              'automatically. Load '
                              '${periodSubtitle(_periodFilter, _viewDate)} '
                              'to see its time cards.',
                          buttonLabel: 'Load this period',
                          loading: _loadingPeriod,
                          onLoad: () => _loadPeriod(company, viewBounds),
                        ),
                      )
                    : tableRows.isEmpty
                    ? const _MessageCard(
                        icon: Icons.filter_alt_off_outlined,
                        message: 'No time card rows match the current filters.',
                      )
                    : SingleChildScrollView(
                        child: TimeCardReportTable(
                          rows: tableRows,
                          compact: true,
                          onEditRow: (row) {
                            _openEditEntryModal(
                              company: company,
                              row: row,
                              staff: staff,
                            );
                          },
                        ),
                      ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _FilterBar extends StatelessWidget {
  const _FilterBar({
    required this.isSuperAdmin,
    required this.companies,
    required this.selectedCompanyId,
    required this.periodFilter,
    required this.viewDate,
    required this.employeeFilterId,
    required this.statusFilter,
    required this.staff,
    required this.searchController,
    required this.onCompanyChanged,
    required this.onPeriodChanged,
    required this.onViewDateChanged,
    required this.onEmployeeChanged,
    required this.onStatusChanged,
    required this.onSearchChanged,
    required this.onRefresh,
    required this.onViewPressed,
    required this.onViewAllPressed,
    required this.staffCount,
    required this.rowCount,
    required this.present,
    required this.late,
    required this.absent,
    required this.onLeave,
  });

  final bool isSuperAdmin;
  final List<CompanyModel> companies;
  final String? selectedCompanyId;
  final TimeCardPeriodFilter periodFilter;
  final DateTime viewDate;
  final String? employeeFilterId;
  final String statusFilter;
  final List<StaffAssignment> staff;
  final TextEditingController searchController;
  final ValueChanged<String?> onCompanyChanged;
  final ValueChanged<TimeCardPeriodFilter> onPeriodChanged;
  final ValueChanged<DateTime> onViewDateChanged;
  final ValueChanged<String?> onEmployeeChanged;
  final ValueChanged<String> onStatusChanged;
  final ValueChanged<String> onSearchChanged;
  final Future<void> Function() onRefresh;
  final VoidCallback? onViewPressed;
  final VoidCallback? onViewAllPressed;
  final int staffCount;
  final int rowCount;
  final int present;
  final int late;
  final int absent;
  final int onLeave;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final isDesktop = Responsive.isWebOrDesktopShell;
    final density = CompactPageStyle.of(context);
    final gap = isDesktop ? 8.0 : 6.0;
    final filterHeight = isDesktop ? 36.0 : 40.0;
    final sortedCompanies = [...companies]
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

    Widget companyDropdown() => _DropdownShell(
      height: filterHeight,
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String?>(
          value: selectedCompanyId,
          isExpanded: true,
          isDense: true,
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(fontSize: isDesktop ? 13 : null),
          hint: const Text('Select company'),
          items: [
            for (final company in sortedCompanies)
              DropdownMenuItem<String?>(
                value: company.id,
                child: Text(company.name, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: onCompanyChanged,
        ),
      ),
    );

    Widget periodDropdown() => _DropdownShell(
      height: filterHeight,
      child: DropdownButtonHideUnderline(
        child: DropdownButton<TimeCardPeriodFilter>(
          value: periodFilter,
          isExpanded: true,
          isDense: true,
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(fontSize: isDesktop ? 13 : null),
          items: [
            for (final option in TimeCardPeriodFilter.values)
              DropdownMenuItem(value: option, child: Text(option.label)),
          ],
          onChanged: (value) {
            if (value != null) onPeriodChanged(value);
          },
        ),
      ),
    );

    Widget employeeDropdown() => _DropdownShell(
      height: filterHeight,
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String?>(
          value: employeeFilterId,
          isExpanded: true,
          isDense: true,
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(fontSize: isDesktop ? 13 : null),
          hint: const Text('All employees'),
          items: [
            const DropdownMenuItem<String?>(
              value: null,
              child: Text('All employees'),
            ),
            for (final member in staff)
              DropdownMenuItem<String?>(
                value: member.userId,
                child: Text(member.username, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: onEmployeeChanged,
        ),
      ),
    );

    Widget statusDropdown() => _DropdownShell(
      height: filterHeight,
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: statusFilter,
          isExpanded: true,
          isDense: true,
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(fontSize: isDesktop ? 13 : null),
          items: const [
            DropdownMenuItem(value: 'All', child: Text('All status')),
            DropdownMenuItem(value: 'Present', child: Text('Present')),
            DropdownMenuItem(value: 'Late', child: Text('Late')),
            DropdownMenuItem(value: 'Early Out', child: Text('Early Out')),
            DropdownMenuItem(
              value: 'Late & Early Out',
              child: Text('Late & Early Out'),
            ),
            DropdownMenuItem(value: 'Absent', child: Text('Absent')),
            DropdownMenuItem(value: 'On Leave', child: Text('On Leave')),
            DropdownMenuItem(value: 'Emergency', child: Text('Emergency')),
            DropdownMenuItem(
              value: 'Pioneering Leave',
              child: Text('Pioneering Leave'),
            ),
            DropdownMenuItem(value: 'Off', child: Text('Off')),
          ],
          onChanged: (value) {
            if (value != null) onStatusChanged(value);
          },
        ),
      ),
    );

    final viewButton = FilledButton.icon(
      onPressed: onViewPressed,
      icon: Icon(Icons.image_outlined, size: isDesktop ? 14 : 16),
      label: const Text('View'),
      style: FilledButton.styleFrom(
        minimumSize: Size(0, filterHeight),
        padding: EdgeInsets.symmetric(horizontal: isDesktop ? 10 : 12),
        backgroundColor: AppColors.primaryDark,
        foregroundColor: AppColors.onPrimary,
        textStyle: Theme.of(context).textTheme.labelMedium
            ?.copyWith(fontSize: isDesktop ? 13 : null),
      ),
    );

    final viewAllButton = OutlinedButton.icon(
      onPressed: onViewAllPressed,
      icon: Icon(Icons.groups_2_outlined, size: isDesktop ? 14 : 16),
      label: const Text('View all'),
      style: OutlinedButton.styleFrom(
        minimumSize: Size(0, filterHeight),
        padding: EdgeInsets.symmetric(horizontal: isDesktop ? 10 : 12),
        foregroundColor: AppColors.primaryDark,
        side: BorderSide(color: AppColors.primaryDark.withValues(alpha: 0.55)),
        textStyle: Theme.of(context).textTheme.labelMedium
            ?.copyWith(fontSize: isDesktop ? 13 : null),
      ),
    );

    final refreshButton = IconButton(
      tooltip: 'Refresh',
      onPressed: onRefresh,
      icon: Icon(Icons.refresh_rounded, size: isDesktop ? 18 : 20),
      color: AppColors.primaryDark,
      visualDensity: VisualDensity.compact,
      padding: isDesktop ? EdgeInsets.zero : null,
      constraints: isDesktop
          ? const BoxConstraints(minWidth: 32, minHeight: 32)
          : null,
    );

    final searchField = isDesktop
        ? SizedBox(
            height: filterHeight,
            child: CompactSearchField(
              controller: searchController,
              onChanged: onSearchChanged,
              hintText: 'Search name or email',
              dense: true,
            ),
          )
        : CompactSearchField(
            controller: searchController,
            onChanged: onSearchChanged,
            hintText: 'Search name or email',
            dense: true,
          );

    if (isDesktop) {
      return Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
        decoration: BoxDecoration(
          color: colors.header,
          borderRadius: BorderRadius.circular(density.radius),
          border: Border.all(color: colors.border),
        ),
        child: Column(
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                SizedBox(
                  width: 220,
                  child: TimeCardMonthFilter(
                    compact: true,
                    viewDate: viewDate,
                    onViewDateChanged: onViewDateChanged,
                  ),
                ),
                if (isSuperAdmin) ...[
                  SizedBox(width: gap),
                  Expanded(flex: 3, child: companyDropdown()),
                ],
                SizedBox(width: gap),
                SizedBox(width: 128, child: periodDropdown()),
                const Spacer(),
                viewButton,
                SizedBox(width: gap),
                viewAllButton,
                refreshButton,
              ],
            ),
            SizedBox(height: gap),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(flex: 3, child: employeeDropdown()),
                SizedBox(width: gap),
                SizedBox(width: 128, child: statusDropdown()),
                SizedBox(width: gap),
                Expanded(flex: 4, child: searchField),
              ],
            ),
            const SizedBox(height: 8),
            Divider(height: 1, color: colors.border),
            const SizedBox(height: 6),
            _SummaryStrip(
              staffCount: staffCount,
              rowCount: rowCount,
              present: present,
              late: late,
              absent: absent,
              onLeave: onLeave,
              compact: true,
              embedded: true,
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: colors.header,
        borderRadius: BorderRadius.circular(density.radius),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        children: [
          TimeCardMonthFilter(
            compact: true,
            viewDate: viewDate,
            onViewDateChanged: onViewDateChanged,
          ),
          SizedBox(height: gap),
          Row(
            children: [
              if (isSuperAdmin) ...[
                Expanded(child: companyDropdown()),
                SizedBox(width: gap),
              ],
              Expanded(child: periodDropdown()),
            ],
          ),
          SizedBox(height: gap),
          Row(
            children: [
              Expanded(child: employeeDropdown()),
              SizedBox(width: gap),
              Expanded(child: statusDropdown()),
            ],
          ),
          SizedBox(height: gap),
          Row(
            children: [
              Expanded(child: searchField),
              SizedBox(width: gap),
              viewButton,
              SizedBox(width: gap),
              viewAllButton,
              refreshButton,
            ],
          ),
          const SizedBox(height: 6),
          Divider(height: 1, color: colors.border),
          const SizedBox(height: 6),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: _SummaryStrip(
              staffCount: staffCount,
              rowCount: rowCount,
              present: present,
              late: late,
              absent: absent,
              onLeave: onLeave,
              compact: true,
              embedded: true,
            ),
          ),
        ],
      ),
    );
  }
}

class _DropdownShell extends StatelessWidget {
  const _DropdownShell({required this.child, this.height});

  final Widget child;
  final double? height;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Container(
      height: height ?? CompactPageStyle.of(context).filterHeight,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: colors.card,
        borderRadius: BorderRadius.circular(
          CompactPageStyle.of(context).radius,
        ),
        border: Border.all(color: colors.border),
      ),
      child: child,
    );
  }
}

class _SummaryStrip extends StatelessWidget {
  const _SummaryStrip({
    required this.staffCount,
    required this.rowCount,
    required this.present,
    required this.late,
    required this.absent,
    required this.onLeave,
    this.compact = false,
    this.embedded = false,
  });

  final int staffCount;
  final int rowCount;
  final int present;
  final int late;
  final int absent;
  final int onLeave;
  final bool compact;
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final items = [
      ('Staff', '$staffCount', colors.textPrimary),
      ('Rows', '$rowCount', colors.textPrimary),
      ('Present', '$present', AppColors.success),
      ('Late', '$late', const Color(0xFFD97706)),
      ('Absent', '$absent', AppColors.error),
      ('Leave', '$onLeave', AppColors.primaryDark),
    ];

    if (compact) {
      return Row(
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) const SizedBox(width: 12),
            Text(
              items[i].$1,
              style: Theme.of(context).textTheme.labelSmall
                  ?.copyWith(color: colors.textSecondary, fontSize: 11),
            ),
            const SizedBox(width: 4),
            Text(
              items[i].$2,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w800,
                color: items[i].$3,
                fontSize: 12,
              ),
            ),
          ],
        ],
      );
    }

    return Container(
      padding: CompactPageStyle.of(context).summaryPadding,
      decoration: embedded
          ? null
          : BoxDecoration(
              color: colors.inputFill,
              borderRadius: BorderRadius.circular(
                CompactPageStyle.of(context).radius,
              ),
              border: Border.all(color: colors.border),
            ),
      child: Row(
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) Container(width: 1, height: 24, color: colors.border),
            Expanded(
              child: Column(
                children: [
                  Text(
                    items[i].$2,
                    style: Theme.of(context).textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: items[i].$3,
                    ),
                  ),
                  Text(
                    items[i].$1,
                    style: Theme.of(context).textTheme.labelSmall
                        ?.copyWith(color: colors.textSecondary, fontSize: 10),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _MessageCard extends StatelessWidget {
  const _MessageCard({required this.icon, required this.message});

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Container(
      width: double.infinity,
      padding: CompactPageStyle.of(context).cardPadding,
      decoration: BoxDecoration(
        color: colors.header,
        borderRadius: BorderRadius.circular(
          CompactPageStyle.of(context).radius,
        ),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        children: [
          Icon(icon, color: colors.textHint, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: colors.textSecondary),
            ),
          ),
        ],
      ),
    );
  }
}
