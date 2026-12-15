/// Top-level Realtime Database paths (mirrors former Firestore collections).
abstract final class RtdbPaths {
  static const users = 'users';
  static const companies = 'companies';

  /// `{collection}/{companyDocId}/{id}`, split out of `companies/{docId}` so
  /// company lists do not download every company's staff, roles and tasks.
  static const companyStaff = 'companyStaff';
  static const companyRoles = 'companyRoles';
  static const companyTasks = 'companyTasks';

  static const timeEntries = 'timeEntries';
  static const timeCardSettings = 'timeCardSettings';
  static const leaveRequests = 'leaveRequests';
  static const clockRequests = 'clockRequests';
  static const timeCardChangeRequests = 'timeCardChangeRequests';
  static const appConfig = 'appConfig';
  static const salaryRateChanges = 'salaryRateChanges';
  static const timeCardProfileChanges = 'timeCardProfileChanges';
  static const timeCardDayOverrides = 'timeCardDayOverrides';
  static const announcements = 'announcements';
  static const announcementReads = 'announcementReads';

  /// Write stamps (`changes/{collection}` or `changes/{collection}/{id}`) that
  /// screens watch instead of downloading whole collections.
  static const changes = 'changes';

  /// Bumped with every stamp so desktop polling can read one number.
  static const changesAny = '_any';

  /// Collections stamped per record, so e.g. one user's write does not wake
  /// every other signed-in session.
  static const _perRecordStamps = {
    users,
    companies,
    announcementReads,
    ..._companyChildren,
  };

  /// Screens watching `companies` also cover the split-out company children.
  static const _companyChildren = {companyStaff, companyRoles, companyTasks};

  static List<String> segments(String path) =>
      path.split('/').where((part) => part.isNotEmpty).toList();

  static String collectionOf(String path) {
    final parts = segments(path);
    return parts.isEmpty ? '' : parts.first;
  }

  /// Stamp key for a written path, or null when the path is not stamped.
  static String? stampKeyFor(String path) {
    final parts = segments(path);
    if (parts.isEmpty || parts.first == changes) return null;
    if (_perRecordStamps.contains(parts.first) && parts.length > 1) {
      return '${parts[0]}/${parts[1]}';
    }
    return parts.first;
  }

  /// Whether a change to [stampKey] affects a screen watching [watchedPath].
  static bool stampAffects(String stampKey, String watchedPath) {
    final watched = segments(watchedPath).join('/');
    if (watched.isEmpty) return false;
    final parts = segments(stampKey);
    if (parts.length > 1 &&
        _companyChildren.contains(parts.first) &&
        _overlaps('$companies/${parts[1]}', watched)) {
      return true;
    }
    return _overlaps(stampKey, watched);
  }

  static bool _overlaps(String stampKey, String watched) =>
      stampKey == watched ||
      stampKey.startsWith('$watched/') ||
      watched.startsWith('$stampKey/');
}
