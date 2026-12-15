import 'dart:math';

import 'company_model.dart';

/// Payload of a company's time-in QR code: `gmserp-timein:v1:{docId}:{token}`.
abstract final class TimeInQr {
  static const _prefix = 'gmserp-timein:v1';

  static String payloadFor(CompanyModel company) =>
      '$_prefix:${company.firestoreId}:${company.timeInQrToken}';

  static String newToken() {
    const chars =
        'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789';
    final random = Random.secure();
    return String.fromCharCodes(
      List.generate(24, (_) => chars.codeUnitAt(random.nextInt(chars.length))),
    );
  }

  /// Why [raw] cannot time the user in at [company], or null when it can.
  static String? rejectionFor(String raw, CompanyModel company) {
    final parts = raw.trim().split(':');
    if (parts.length != 4 || '${parts[0]}:${parts[1]}' != _prefix) {
      return 'This is not a GMSERP time-in QR code.';
    }
    if (parts[2] != company.firestoreId) {
      return 'This QR code belongs to a different company.';
    }
    if (company.timeInQrToken.isEmpty || parts[3] != company.timeInQrToken) {
      return 'This QR code is no longer valid. Ask an admin for the current one.';
    }
    return null;
  }
}
