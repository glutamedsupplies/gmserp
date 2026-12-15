import 'package:flutter_test/flutter_test.dart';
import 'package:new_gmserp/models/company_model.dart';
import 'package:new_gmserp/models/time_in_qr.dart';

CompanyModel _company({String doc = 'doc-1', String token = 'TOKEN1234567890abcdef'}) =>
    CompanyModel(
      id: 'ACME',
      documentId: doc,
      name: 'Acme',
      passwordHash: '',
      createdBy: 'owner',
      timeInQrToken: token,
    );

void main() {
  test('accepts the payload generated for the same company', () {
    final company = _company();
    expect(TimeInQr.rejectionFor(TimeInQr.payloadFor(company), company), isNull);
    expect(
      TimeInQr.rejectionFor('  ${TimeInQr.payloadFor(company)}\n', company),
      isNull,
    );
  });

  test('rejects codes that are not GMSERP time-in codes', () {
    final company = _company();
    for (final raw in ['', 'https://example.com', 'gmserp-timein:v2:doc-1:x', 'a:b:c:d']) {
      expect(TimeInQr.rejectionFor(raw, company), contains('not a GMSERP'));
    }
  });

  test('rejects another company\'s code', () {
    final other = _company(doc: 'doc-2');
    expect(
      TimeInQr.rejectionFor(TimeInQr.payloadFor(other), _company()),
      contains('different company'),
    );
  });

  test('rejects a code after the token is regenerated or cleared', () {
    final old = TimeInQr.payloadFor(_company());
    expect(
      TimeInQr.rejectionFor(old, _company(token: 'NEWTOKEN1234567890abcd')),
      contains('no longer valid'),
    );
    expect(
      TimeInQr.rejectionFor('gmserp-timein:v1:doc-1:', _company(token: '')),
      contains('no longer valid'),
    );
  });

  test('new tokens are 24 URL-safe characters and unique', () {
    final tokens = List.generate(50, (_) => TimeInQr.newToken());
    expect(tokens.toSet(), hasLength(50));
    for (final token in tokens) {
      expect(token, matches(RegExp(r'^[A-Za-z0-9]{24}$')));
    }
  });
}
