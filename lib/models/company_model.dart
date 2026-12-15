import '../core/utils/firebase_data.dart';

class CompanyModel {
  final String id;
  final String? documentId;
  final String name;
  final String logoUrl;
  final String passwordHash;
  final String staffPasswordHash;
  final String createdBy;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  /// Secret embedded in the company's time-in QR code; empty until an admin
  /// opens the QR page for the first time.
  final String timeInQrToken;

  const CompanyModel({
    required this.id,
    this.documentId,
    required this.name,
    this.logoUrl = '',
    required this.passwordHash,
    this.staffPasswordHash = '',
    required this.createdBy,
    this.createdAt,
    this.updatedAt,
    this.timeInQrToken = '',
  });

  String get companyId => id;

  /// Firestore document id. Falls back to [id] when missing (hot reload / older data).
  String get firestoreId {
    try {
      final doc = documentId;
      if (doc != null && doc.isNotEmpty) return doc;
    } catch (_) {}
    return id;
  }

  DateTime? get lastUpdatedAt => updatedAt ?? createdAt;

  factory CompanyModel.fromFirestore({
    required String id,
    required Map<String, dynamic> data,
  }) {
    final storedId = _stringField(data['companyId']);
    return CompanyModel(
      id: storedId.isNotEmpty ? storedId : id,
      documentId: id,
      name: _stringField(data['name']),
      logoUrl: _stringField(data['logoUrl']),
      passwordHash: _stringField(data['passwordHash']),
      staffPasswordHash: _stringField(data['staffPasswordHash']),
      createdBy: _stringField(data['createdBy']),
      createdAt: parseFirebaseDate(data['createdAt']),
      updatedAt: parseFirebaseDate(data['updatedAt']),
      timeInQrToken: _stringField(data['timeInQrToken']),
    );
  }

  static String _stringField(dynamic value) {
    if (value == null) return '';
    return value.toString().trim();
  }
}
