import 'dart:async';
import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../app/presentation/widgets/app_button.dart';
import '../../../app/presentation/widgets/app_scaffold_shell.dart';
import '../../../app/presentation/widgets/app_section.dart';
import '../../../app/presentation/widgets/app_state_views.dart';
import '../../../app/presentation/widgets/app_surface_card.dart';
import '../../../app/presentation/widgets/async_state_view.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_semantic_colors.dart';
import '../../../core/platform/daily_activity_channel.dart';
import '../domain/daily_activity_report.dart';
import 'daily_activity_providers.dart';

class DailyActivityScreen extends ConsumerStatefulWidget {
  const DailyActivityScreen({super.key});

  @override
  ConsumerState<DailyActivityScreen> createState() =>
      _DailyActivityScreenState();
}

class _DailyActivityScreenState extends ConsumerState<DailyActivityScreen>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_resume());
  }

  void _refresh() => ref.invalidate(dailyActivityReportProvider);

  Future<void> _resume() async {
    final report = ref.read(dailyActivityReportProvider).valueOrNull;
    if (report?.isEnabled ?? false) {
      await DailyActivityChannel.setEnabled(enabled: true);
    }
    if (mounted) _refresh();
  }

  Future<bool> _confirmChange() async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.dailyActivityTimeUp),
        content: Text(l10n.dailyActivityChangeQuestion),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(l10n.dailyActivityChange),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }

  Future<void> _toggleTracking(DailyActivityReport report, bool enabled) async {
    if (!enabled && report.hasAppWithTimeUp && !await _confirmChange()) return;
    await _setEnabled(enabled);
  }

  Future<void> _setEnabled(bool enabled) async {
    await DailyActivityChannel.setEnabled(enabled: enabled);
    if (!mounted) return;
    _refresh();
    if (!enabled) return;
    try {
      await <Permission>[
        Permission.activityRecognition,
        Permission.notification,
      ].request();
    } on PlatformException {
      return;
    }
  }

  Future<void> _setLimit(
    DailyActivityReport report,
    DailyActivityApp app,
    int? minutes,
  ) async {
    final isLoosened = minutes == null || minutes > (app.limitMinutes ?? 0);
    if (app.isTimeUp && isLoosened && !await _confirmChange()) return;
    await DailyActivityChannel.setLimit(app.packageName, minutes);
    if (minutes != null && !report.isEnabled) {
      await _setEnabled(true);
    }
    if (mounted) _refresh();
  }

  Future<void> _editWeight(double? current) async {
    final weight = await showDialog<double>(
      context: context,
      builder: (_) => _WeightDialog(initialWeight: current),
    );
    if (weight == null) return;
    await saveDailyActivityWeight(weight);
    if (mounted) ref.invalidate(dailyActivityWeightProvider);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final weight = ref.watch(dailyActivityWeightProvider).valueOrNull;

    return AppScaffoldShell(
      title: l10n.dailyActivity,
      currentPage: AppDestination.dailyActivity,
      padding: EdgeInsets.zero,
      actions: [
        IconButton(
          onPressed: _refresh,
          tooltip: l10n.dailyActivityRefresh,
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
      body: AsyncStateView<DailyActivityReport>(
        value: ref.watch(dailyActivityReportProvider),
        errorBuilder: (context, error, stackTrace) => AppErrorView(
          message: l10n.dataLoadFailed,
          actionLabel: l10n.retry,
          onAction: _refresh,
        ),
        dataBuilder: (context, report) => ListView(
          padding: AppSpacing.pagePadding,
          children: [
            _TrackingCard(
              report: report,
              onChanged: (enabled) =>
                  unawaited(_toggleTracking(report, enabled)),
            ),
            const SizedBox(height: AppSpacing.xl),
            _StepsSection(
              report: report,
              weightKg: weight,
              onEditWeight: () => unawaited(_editWeight(weight)),
            ),
            const SizedBox(height: AppSpacing.xl),
            _ScreenTimeSection(report: report),
            if (report.hasUsageAccess) ...[
              const SizedBox(height: AppSpacing.xl),
              _LimitsSection(
                report: report,
                onChanged: (app, minutes) =>
                    unawaited(_setLimit(report, app, minutes)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _TrackingCard extends StatelessWidget {
  const _TrackingCard({required this.report, required this.onChanged});

  final DailyActivityReport report;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return AppSurfaceCard(
      padding: EdgeInsets.zero,
      child: Material(
        color: Colors.transparent,
        child: SwitchListTile(
          value: report.isEnabled,
          onChanged: onChanged,
          title: Text(l10n.dailyActivityTracking),
          subtitle: Text(l10n.dailyActivityTrackingDescription),
        ),
      ),
    );
  }
}

class _StepsSection extends StatelessWidget {
  const _StepsSection({
    required this.report,
    required this.weightKg,
    required this.onEditWeight,
  });

  final DailyActivityReport report;
  final double? weightKg;
  final VoidCallback onEditWeight;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;
    final weight = weightKg;

    return AppSection(
      title: l10n.dailyActivityStepsTitle,
      description: l10n.dailyActivityStepsSource,
      child: AppSurfaceCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l10n.dailyActivitySteps(report.steps, dailyStepTarget),
              style: textTheme.headlineSmall,
            ),
            const SizedBox(height: AppSpacing.xs),
            LinearProgressIndicator(
              value: (report.steps / dailyStepTarget).clamp(0, 1).toDouble(),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              weight == null
                  ? l10n.dailyActivityWeightNeeded
                  : l10n.dailyActivityCalories(
                      walkingCalories(steps: report.steps, weightKg: weight),
                    ),
            ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                onPressed: onEditWeight,
                child: Text(
                  weight == null
                      ? l10n.dailyActivityEnterWeight
                      : l10n.dailyActivityChangeWeight,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ScreenTimeSection extends ConsumerWidget {
  const _ScreenTimeSection({required this.report});

  final DailyActivityReport report;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);

    if (!report.hasUsageAccess) {
      return AppSection(
        title: l10n.dailyActivityScreenTime,
        child: _PermissionCard(
          message: l10n.dailyActivityUsageAccessMessage,
          onOpen: DailyActivityChannel.openUsageAccess,
        ),
      );
    }

    return AppSection(
      title: l10n.dailyActivityScreenTime,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SegmentedButton<int>(
            segments: [
              for (final days in const [2, 7])
                ButtonSegment<int>(
                  value: days,
                  label: Text(l10n.dailyActivityLastDays(days)),
                ),
            ],
            selected: {ref.watch(dailyActivityPeriodProvider)},
            onSelectionChanged: (selection) =>
                ref.read(dailyActivityPeriodProvider.notifier).state =
                    selection.single,
          ),
          const SizedBox(height: AppSpacing.md),
          AppSurfaceCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(height: 180, child: _ScreenTimeChart(report: report)),
                const SizedBox(height: AppSpacing.md),
                Text(
                  l10n.dailyActivityToday(
                    l10n.dailyActivityDuration(report.todayScreenMinutes),
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  report.measuredDayCount == 0
                      ? l10n.dailyActivityNoCompletedDay
                      : l10n.dailyActivityAverage(
                          report.measuredDayCount,
                          l10n.dailyActivityDuration(
                            report.averageScreenMinutes,
                          ),
                          l10n.dailyActivityDuration(
                            report.targetScreenMinutes,
                          ),
                        ),
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  l10n.dailyActivityStandardNote,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: context.semanticColors.foregroundMuted,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ScreenTimeChart extends StatelessWidget {
  const _ScreenTimeChart({required this.report});

  final DailyActivityReport report;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.semanticColors;
    final days = report.days;
    final maxHours = days.fold<double>(
      0,
      (longest, day) => math.max(longest, day.totalMinutes / 60),
    );
    const hiddenTitles = AxisTitles(sideTitles: SideTitles(showTitles: false));

    return Semantics(
      label: l10n.dailyActivityChartLabel,
      child: BarChart(
        BarChartData(
          minY: 0,
          maxY: maxHours < 1 ? 1 : maxHours.ceilToDouble(),
          gridData: const FlGridData(show: false),
          borderData: FlBorderData(show: false),
          barTouchData: BarTouchData(enabled: false),
          extraLinesData: ExtraLinesData(
            horizontalLines: [
              if (report.targetScreenMinutes > 0)
                HorizontalLine(
                  y: report.targetScreenMinutes / 60,
                  color: colors.caution,
                  strokeWidth: 1.5,
                  dashArray: const [6, 4],
                ),
            ],
          ),
          titlesData: FlTitlesData(
            topTitles: hiddenTitles,
            rightTitles: hiddenTitles,
            leftTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 40,
                getTitlesWidget: (value, meta) => value == value.roundToDouble()
                    ? Text(l10n.dailyActivityHours(value.toInt()))
                    : const SizedBox.shrink(),
              ),
            ),
            bottomTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 28,
                getTitlesWidget: (value, meta) => Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.xs),
                  child: Text(
                    l10n.weekdayShort(days[value.toInt()].date.weekday),
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                ),
              ),
            ),
          ),
          barGroups: [
            for (var index = 0; index < days.length; index += 1)
              BarChartGroupData(
                x: index,
                barRods: [
                  BarChartRodData(
                    toY: days[index].totalMinutes / 60,
                    width: 18,
                    color: index == days.length - 1
                        ? colors.foregroundSubtle
                        : colors.accent,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _LimitsSection extends StatelessWidget {
  const _LimitsSection({required this.report, required this.onChanged});

  final DailyActivityReport report;
  final void Function(DailyActivityApp app, int? minutes) onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final apps = report.limitCandidates;

    return AppSection(
      title: l10n.dailyActivityLimits,
      description: l10n.dailyActivityLimitsDescription,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!report.hasOverlayAccess) ...[
            _PermissionCard(
              message: l10n.dailyActivityOverlayAccessMessage,
              onOpen: DailyActivityChannel.openOverlayAccess,
            ),
            const SizedBox(height: AppSpacing.sm),
          ],
          AppSurfaceCard(
            variant: AppSurfaceVariant.accent,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  l10n.dailyActivityExtraTime(
                    report.remainingExtraMinutes,
                    report.extraMinutes,
                  ),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: AppSpacing.xxs),
                Text(l10n.dailyActivityPushUps(report.pushUps)),
                const SizedBox(height: AppSpacing.xs),
                Text(l10n.dailyActivityEarnRules),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          if (apps.isEmpty)
            Text(l10n.dailyActivityNoApps)
          else
            for (final app in apps)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                child: _AppLimitCard(
                  app: app,
                  onChanged: (minutes) => onChanged(app, minutes),
                ),
              ),
        ],
      ),
    );
  }
}

class _AppLimitCard extends StatelessWidget {
  const _AppLimitCard({required this.app, required this.onChanged});

  final DailyActivityApp app;
  final ValueChanged<int?> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final limit = app.limitMinutes;

    return AppSurfaceCard(
      padding: EdgeInsets.zero,
      child: Material(
        color: Colors.transparent,
        child: Column(
          children: [
            SwitchListTile(
              value: limit != null,
              onChanged: (selected) =>
                  onChanged(selected ? app.suggestedLimitMinutes : null),
              title: Text(
                app.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                l10n.dailyActivityAppUsage(
                  l10n.dailyActivityDuration(app.averageMinutes),
                  l10n.dailyActivityDuration(app.todayMinutes),
                ),
              ),
            ),
            if (limit != null)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      onPressed: limit > 5 ? () => onChanged(limit - 5) : null,
                      tooltip: l10n.dailyActivityDecreaseLimit,
                      icon: const Icon(Icons.remove_rounded),
                    ),
                    Flexible(
                      child: Text(
                        l10n.dailyActivityLimit(
                          l10n.dailyActivityDuration(limit),
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                    IconButton(
                      onPressed: () => onChanged(limit + 5),
                      tooltip: l10n.dailyActivityIncreaseLimit,
                      icon: const Icon(Icons.add_rounded),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _PermissionCard extends StatelessWidget {
  const _PermissionCard({required this.message, required this.onOpen});

  final String message;
  final Future<void> Function() onOpen;

  @override
  Widget build(BuildContext context) {
    return AppSurfaceCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(message),
          const SizedBox(height: AppSpacing.sm),
          AppButton(
            label: AppLocalizations.of(context).dailyActivityGrantAccess,
            onPressed: () => unawaited(onOpen()),
          ),
        ],
      ),
    );
  }
}

class _WeightDialog extends StatefulWidget {
  const _WeightDialog({required this.initialWeight});

  final double? initialWeight;

  @override
  State<_WeightDialog> createState() => _WeightDialogState();
}

class _WeightDialogState extends State<_WeightDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialWeight?.toStringAsFixed(1),
  );
  bool _isInvalid = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() {
    final weight = double.tryParse(
      _controller.text.trim().replaceAll(',', '.'),
    );
    if (weight == null || weight < 30 || weight > 300) {
      setState(() => _isInvalid = true);
      return;
    }
    Navigator.pop(context, weight);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return AlertDialog(
      title: Text(l10n.dailyActivityEnterWeight),
      content: TextField(
        controller: _controller,
        autofocus: true,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        onSubmitted: (_) => _save(),
        decoration: InputDecoration(
          suffixText: 'kg',
          helperText: l10n.dailyActivityWeightPrivacy,
          helperMaxLines: 2,
          errorText: _isInvalid ? l10n.dailyActivityWeightInvalid : null,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(onPressed: _save, child: Text(l10n.dailyActivitySave)),
      ],
    );
  }
}
