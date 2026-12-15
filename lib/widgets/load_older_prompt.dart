import 'package:flutter/material.dart';

import '../core/theme/app_colors.dart';
import 'compact_page.dart';

/// Footer under history lists that download a limited window; pressing the
/// button fetches the next older slice.
class LoadOlderFooter extends StatelessWidget {
  const LoadOlderFooter({
    super.key,
    required this.message,
    required this.loading,
    required this.onLoadOlder,
    this.buttonLabel = 'Load older',
  });

  final String message;
  final String buttonLabel;
  final bool loading;
  final VoidCallback onLoadOlder;

  @override
  Widget build(BuildContext context) {
    final density = CompactPageStyle.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(vertical: density.compact ? 10 : 14),
      child: Column(
        children: [
          Text(
            message,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: AppColors.of(context).textSecondary,
            ),
          ),
          const SizedBox(height: 4),
          TextButton.icon(
            onPressed: loading ? null : onLoadOlder,
            icon: loading
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.history_rounded, size: 18),
            label: Text(loading ? 'Loading…' : buttonLabel),
          ),
        ],
      ),
    );
  }
}

/// Shown in place of data that is older than what screens download by
/// default; the records are fetched only when the user presses the button.
class LoadOlderPrompt extends StatelessWidget {
  const LoadOlderPrompt({
    super.key,
    required this.message,
    required this.buttonLabel,
    required this.loading,
    required this.onLoad,
  });

  final String message;
  final String buttonLabel;
  final bool loading;
  final VoidCallback onLoad;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      decoration: BoxDecoration(
        color: colors.header,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.history_rounded, size: 22, color: colors.textHint),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  message,
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: colors.textSecondary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.tonalIcon(
              onPressed: loading ? null : onLoad,
              icon: loading
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.download_rounded, size: 18),
              label: Text(loading ? 'Loading…' : buttonLabel),
            ),
          ),
        ],
      ),
    );
  }
}
