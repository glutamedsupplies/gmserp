class AppRoutes {
  AppRoutes._();

  static const String login = '/login';
  static const String register = '/register';
  static const String forgotPassword = '/forgot-password';
  static const String home = '/home';
  static const String dashboard = '/dashboard';
  static const String announcements = '/announcements';
  static const String userDashboard = '/user';
  static const String selectCompany = '/select-company';
  static const String employeeDashboard = '/employee';
  static const String employeeTimeInOut = '/employee/time-card/time-in-out';
  static const String employeeTimeCardDetails = '/employee/time-card/details';
  static const String employeeRequestLeave =
      '/employee/time-card/request-leave';
  static const String employeeRequests = '/employee/requests';
  static const String timeCardCalendar = '/time-card/calendar';
  static const String timeInQr = '/time-card/time-in-qr';
  static const String notifications = '/notifications';
  static const String adminDashboard = '/admin';
  static const String adminSubmittedRequests =
      '/admin/time-card/submitted-requests';
  static const String superAdmin = '/super-admin';
  static const String superAdminCreate = '/super-admin/create';
  static const String superAdminList = '/super-admin/list';
  static const String superAdminCompanyUsers = '/super-admin/list/users';
  static const String superAdminEmployees = '/super-admin/employees';
  static const String superAdminRoles = '/super-admin/roles';
  static const String superAdminRoleDetails = '/super-admin/roles/details';
  static const String superAdminTasks = '/super-admin/tasks';
  static const String superAdminTaskDetails = '/super-admin/tasks/details';
  static const String superAdminUsers = '/super-admin/users';
  static const String superAdminRequests = '/super-admin/requests';
  static const String superAdminLogs = '/super-admin/logs';
  static const String superAdminAnnouncements = '/super-admin/announcements';
  static const String superAdminTimeCardDetails =
      '/super-admin/time-card/details';
  static const String superAdminTimeCardSettings =
      '/super-admin/time-card/settings';
  static const String profile = '/profile';
  static const String settings = '/settings';
}
