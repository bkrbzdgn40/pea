import 'package:flutter/material.dart';

import '../../../../app/localization/app_localizations.dart';
import '../../../../app/theme/app_design_tokens.dart';
import '../../domain/models/food_analysis_result.dart';

class FoodAnalysisCard extends StatefulWidget {
  const FoodAnalysisCard({
    super.key,
    required this.entry,
    required this.onRetry,
    required this.onDelete,
  });

  final FoodAnalysisEntry entry;
  final VoidCallback onRetry;
  final VoidCallback onDelete;

  @override
  State<FoodAnalysisCard> createState() => _FoodAnalysisCardState();
}

class _FoodAnalysisCardState extends State<FoodAnalysisCard> {
  bool _isExpanded = false;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final entry = widget.entry;

    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      decoration: BoxDecoration(
        color: AppColors.primarySurface,
        borderRadius: BorderRadius.circular(AppRadii.surface),
        border: Border.all(color: AppColors.surfaceBorder),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadii.surface),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () => setState(() => _isExpanded = !_isExpanded),
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.sm),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildHeader(context, l10n, theme, entry),

                  // Animasyonlu Detay Alanı
                  AnimatedSize(
                    duration: AppMotionDurations.standard,
                    curve: AppMotionCurves.standard,
                    alignment: Alignment.topCenter,
                    child: _isExpanded
                        ? Padding(
                            padding: const EdgeInsets.only(top: AppSpacing.md),
                            child: _buildExpandedContent(
                              context,
                              l10n,
                              theme,
                              entry,
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context,
    AppLocalizations l10n,
    ThemeData theme,
    FoodAnalysisEntry entry,
  ) {
    // Küçük kutuda gösterilecek özet metin
    String summaryText = 'Analiz yapılıyor...';
    if (entry.status == FoodAnalysisStatus.success && entry.result != null) {
      final calorieStr = _formatMacro(entry.result!.calories);
      summaryText = '${entry.result!.foods.length} yemek · $calorieStr';
    } else if (entry.status == FoodAnalysisStatus.failed) {
      summaryText = l10n.foodAnalysisError;
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (entry.imageBytes != null)
          ClipRRect(
            borderRadius: BorderRadius.circular(AppRadii.small),
            child: Image.memory(
              entry.imageBytes!,
              width: 64,
              height: 64,
              fit: BoxFit.cover,
            ),
          ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                entry.prompt?.isNotEmpty == true
                    ? entry.prompt!
                    : 'Yemek Analizi',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: AppFontWeights.semibold,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: AppSpacing.xxs),
              Text(
                entry.status == FoodAnalysisStatus.success ? summaryText : '',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: AppColors.secondaryForeground,
                ),
              ),
              const SizedBox(height: AppSpacing.xxs),
              Text(
                _formatTime(entry.createdAt),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: AppColors.mutedForeground,
                  fontSize: 11,
                ),
              ),
            ],
          ),
        ),

        // Sağ Taraf: İkonlar (Sil, Aç/Kapat)
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: const Icon(Icons.delete_outline_rounded),
              color: AppColors.danger,
              iconSize: 20,
              visualDensity: VisualDensity.compact,
              tooltip: l10n.delete,
              onPressed: widget.onDelete,
            ),
            Icon(
              _isExpanded
                  ? Icons.keyboard_arrow_up_rounded
                  : Icons.keyboard_arrow_down_rounded,
              color: AppColors.secondaryForeground,
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildExpandedContent(
    BuildContext context,
    AppLocalizations l10n,
    ThemeData theme,
    FoodAnalysisEntry entry,
  ) {
    if (entry.status == FoodAnalysisStatus.analyzing) {
      return const Center(child: CircularProgressIndicator());
    }

    if (entry.status == FoodAnalysisStatus.failed) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _failureMessage(l10n, entry.failure),
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: AppSpacing.sm),
          OutlinedButton.icon(
            onPressed: widget.onRetry,
            icon: const Icon(Icons.refresh),
            label: Text(l10n.foodAnalysisRetry),
          ),
        ],
      );
    }

    final result = entry.result!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l10n.foodAnalysisDetectedFoods, style: theme.textTheme.titleSmall),
        const SizedBox(height: AppSpacing.xxs),
        ...result.foods.map(
          (f) => Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Text('• ${f.name} (${f.portionEstimate})'),
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        Text(l10n.foodAnalysisMacros, style: theme.textTheme.titleSmall),
        const SizedBox(height: AppSpacing.xs),
        _MacroTable(result: result, l10n: l10n),
        const SizedBox(height: AppSpacing.sm),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              '${l10n.foodAnalysisConfidence}: ${_confidenceLabel(result.confidence)}',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
        if (result.notes?.isNotEmpty == true) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(result.notes!, style: theme.textTheme.bodySmall),
        ],
        const SizedBox(height: AppSpacing.sm),
        Text(
          l10n.foodAnalysisDisclaimer,
          style: theme.textTheme.bodySmall?.copyWith(
            color: AppColors.mutedForeground,
            fontStyle: FontStyle.italic,
          ),
        ),
      ],
    );
  }

  String _failureMessage(AppLocalizations l10n, FoodAnalysisFailure? failure) =>
      switch (failure) {
        FoodAnalysisFailure.notConfigured => l10n.foodAnalysisNotConfigured,
        FoodAnalysisFailure.limitReached => l10n.foodAnalysisLimitReached,
        FoodAnalysisFailure.timeout => l10n.foodAnalysisTimeout,
        _ => l10n.foodAnalysisUnavailable,
      };

  String _confidenceLabel(String c) => switch (c) {
    'high' => 'Yüksek',
    'medium' => 'Orta',
    _ => 'Düşük',
  };
}

class _MacroTable extends StatelessWidget {
  const _MacroTable({required this.result, required this.l10n});
  final FoodAnalysisResult result;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final rows = <(String, String)>[
      (l10n.foodAnalysisProtein, _formatMacro(result.protein)),
      (l10n.foodAnalysisCarbs, _formatMacro(result.carbs)),
      (l10n.foodAnalysisFat, _formatMacro(result.fat)),
      (l10n.foodAnalysisCalories, _formatMacro(result.calories)),
    ];

    return Container(
      decoration: BoxDecoration(
        color: AppColors.secondarySurface,
        borderRadius: BorderRadius.circular(AppRadii.small),
        border: Border.all(color: AppColors.subtleBorder),
      ),
      child: Column(
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) Divider(height: 1, color: AppColors.subtleBorder),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: AppSpacing.xs,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(rows[i].$1, style: theme.textTheme.bodyMedium),
                  Text(
                    rows[i].$2,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: AppFontWeights.semibold,
                      color: AppColors.primaryForeground,
                    ),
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

String _formatMacro(MacroRange r) {
  String num(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);
  return '${num(r.min)}–${num(r.max)} ${r.unit}';
}

String _formatTime(DateTime dt) {
  final now = DateTime.now();
  final diff = now.difference(dt);
  if (diff.inMinutes < 1) return 'Az önce';
  if (diff.inHours < 1) return '${diff.inMinutes} dk önce';
  if (diff.inDays < 1) return '${diff.inHours} sa önce';
  return '${dt.day}.${dt.month}.${dt.year} ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
}
