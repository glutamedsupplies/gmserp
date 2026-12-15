import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/constants/app_routes.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/png_export.dart';
import '../../core/utils/snackbar_helper.dart';
import '../../models/company_model.dart';
import '../../models/time_in_qr.dart';
import '../../models/user_role.dart';
import '../../providers/auth_provider.dart';
import '../../providers/company_provider.dart';
import '../../services/company_repository.dart';
import '../../widgets/app_loading_card.dart';
import '../../widgets/compact_page.dart';
import '../../widgets/dashboard_scaffold.dart';

/// Shows a company's time-in QR code for printing or display at the entrance.
class TimeInQrScreen extends StatefulWidget {
  const TimeInQrScreen({super.key});

  @override
  State<TimeInQrScreen> createState() => _TimeInQrScreenState();
}

class _TimeInQrScreenState extends State<TimeInQrScreen> {
  final _repository = CompanyRepository();
  final _qrKey = GlobalKey();
  String? _companyId;
  CompanyModel? _company;
  String? _error;
  bool _loading = false;
  bool _busy = false;

  bool get _isSuperAdmin =>
      context.read<AuthProvider>().user?.role == UserRole.superAdmin;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _bootstrap());
  }

  Future<void> _bootstrap() async {
    final companies = context.read<CompanyProvider>();
    if (_isSuperAdmin) {
      await companies.loadCompanies();
      if (!mounted) return;
    }
    final initial =
        companies.selectedCompany?.id ??
        (_isSuperAdmin && companies.companies.isNotEmpty
            ? companies.companies.first.id
            : null);
    if (initial != null) await _load(initial);
  }

  Future<void> _load(String companyId, {bool regenerate = false}) async {
    setState(() {
      _companyId = companyId;
      _loading = !regenerate;
      _busy = regenerate;
      _error = null;
    });
    try {
      final company = await _repository.ensureTimeInQrToken(
        companyId,
        regenerate: regenerate,
      );
      if (!mounted || _companyId != companyId) return;
      setState(() => _company = company);
      if (regenerate) {
        SnackBarHelper.showSuccess(
          context,
          'New QR code created. Print it again — the old one no longer works.',
        );
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = 'Could not load the QR code. Try again.');
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
          _busy = false;
        });
      }
    }
  }

  Future<void> _regenerate() async {
    final company = _company;
    if (company == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Create a new QR code?'),
        content: Text(
          'Every printed or saved copy of the current ${company.name} QR code '
          'will stop working. Employees will need the new one to time in.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Create new code'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await _load(company.id, regenerate: true);
    }
  }

  Future<void> _savePng() async {
    final company = _company;
    final boundary =
        _qrKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if (company == null || boundary == null) return;
    setState(() => _busy = true);
    try {
      final image = await boundary.toImage(pixelRatio: 3);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) throw StateError('No image data');
      final name = company.name
          .trim()
          .replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_')
          .replaceAll(RegExp(r'^_+|_+$'), '');
      final path = await savePngBytes(
        data.buffer.asUint8List(),
        'time_in_qr_${name.isEmpty ? company.firestoreId : name}.png',
      );
      if (!mounted) return;
      SnackBarHelper.showSuccess(
        context,
        path == null ? 'QR code downloaded.' : 'Saved to your device: $path',
      );
    } catch (_) {
      if (mounted) SnackBarHelper.showError(context, 'Could not save the QR code.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final companies = context.watch<CompanyProvider>();
    final density = CompactPageStyle.of(context);
    final isSuperAdmin =
        context.watch<AuthProvider>().user?.role == UserRole.superAdmin;
    final company = _company;

    return DashboardScaffold(
      title: 'Time-in QR code',
      currentRoute: AppRoutes.timeInQr,
      child: ListView(
        padding: density.pagePadding,
        children: [
          const CompactPageHeader(
            title: 'Time-in QR code',
            subtitle:
                'Print or display this code where employees start their shift. '
                'Scanning it with the GMSERP phone app records time in '
                'immediately.',
          ),
          SizedBox(height: density.sectionGap),
          if (isSuperAdmin && companies.companies.isNotEmpty) ...[
            DropdownButtonFormField<String>(
              initialValue: _companyId,
              decoration: const InputDecoration(
                labelText: 'Company',
                border: OutlineInputBorder(),
              ),
              items: [
                for (final item in companies.companies)
                  DropdownMenuItem(value: item.id, child: Text(item.name)),
              ],
              onChanged: (id) {
                if (id != null && id != _companyId) _load(id);
              },
            ),
            SizedBox(height: density.sectionGap),
          ],
          if (_companyId == null && !_loading)
            Text(
              isSuperAdmin
                  ? 'No companies yet. Create a company first.'
                  : 'Open a company from Switch company to see its QR code.',
              textAlign: TextAlign.center,
            )
          else if (_loading)
            const AppLoadingView(
              title: 'Loading QR code',
              message: 'Fetching the company time-in code…',
            )
          else if (_error != null)
            Text(
              _error!,
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.error),
            )
          else if (company != null) ...[
            Center(
              child: RepaintBoundary(
                key: _qrKey,
                child: Container(
                  color: Colors.white,
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        company.name,
                        style: const TextStyle(
                          color: Colors.black,
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'Scan with GMSERP to time in',
                        style: TextStyle(color: Colors.black54, fontSize: 14),
                      ),
                      const SizedBox(height: 16),
                      QrImageView(
                        data: TimeInQr.payloadFor(company),
                        size: 260,
                        backgroundColor: Colors.white,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            SizedBox(height: density.sectionGap),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 12,
              runSpacing: 12,
              children: [
                FilledButton.icon(
                  onPressed: _busy ? null : _savePng,
                  icon: const Icon(Icons.download_rounded),
                  label: const Text('Save as PNG'),
                ),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _regenerate,
                  icon: const Icon(Icons.autorenew_rounded),
                  label: const Text('Create new code'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
