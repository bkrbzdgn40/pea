import 'dart:io';

import 'package:pose_estimation_app/features/challenges/domain/challenge_catalog.dart';
import 'package:pose_estimation_app/features/challenges/domain/models/challenge_definition.dart';
import 'package:pose_estimation_app/features/challenges/domain/models/challenge_period.dart';
import 'package:pose_estimation_app/features/challenges/domain/models/challenge_period_thresholds.dart';
import 'package:pose_estimation_app/features/challenges/domain/models/challenge_volume_profile.dart';

const String beginRewardThresholdsMarker =
    '    // BEGIN GENERATED REWARD THRESHOLDS (tool/gen_reward_rules_table.dart)';
const String endRewardThresholdsMarker =
    '    // END GENERATED REWARD THRESHOLDS';
const String defaultFirestoreRulesPath = 'firestore.rules';

/// Builds the static Firestore Security Rules reward threshold block from
/// [ChallengeCatalog].
String generateRewardThresholdsRulesBlock({
  ChallengeCatalog catalog = const ChallengeCatalog(),
}) {
  final definitions = List<ChallengeDefinition>.from(catalog.definitions)
    ..sort((a, b) => a.id.compareTo(b.id));

  final profileThresholds =
      <ChallengeVolumeProfile, ChallengePeriodThresholds>{};
  for (final definition in definitions) {
    final existing = profileThresholds[definition.profile];
    if (existing != null &&
        !_samePeriodThresholds(existing, definition.thresholds)) {
      throw StateError(
        'Conflicting thresholds for profile ${definition.profile.storageValue}.',
      );
    }
    profileThresholds[definition.profile] = definition.thresholds;
  }

  final sortedProfiles = profileThresholds.keys.toList(growable: false)
    ..sort((a, b) => a.storageValue.compareTo(b.storageValue));

  final lines = <String>[
    beginRewardThresholdsMarker,
    '    function rewardCatalogVersion() {',
    '      return ${ChallengeCatalog.version};',
    '    }',
    '',
    '    function rewardChallengeProfile(challengeId) {',
    '      return {',
    for (final definition in definitions)
      "        '${definition.id}': '${definition.profile.storageValue}',",
    "      }.get(challengeId, '');",
    '    }',
    '',
    '    function rewardProfileThresholds(profilePeriodKey) {',
    '      return {',
    for (final profile in sortedProfiles)
      for (final period in const <ChallengePeriod>[
        ChallengePeriod.daily,
        ChallengePeriod.weekly,
        ChallengePeriod.monthly,
      ])
        _formatProfilePeriodEntry(
          profile: profile,
          period: period,
          thresholds: profileThresholds[profile]!,
        ),
    '      }.get(profilePeriodKey, null);',
    '    }',
    '',
    '    function rewardThresholdsFor(id) {',
    "      let parts = id is string ? id.split(':') : [];",
    "      return parts.size() == 4 && parts[0] == 'medal' && parts[3].size() > 0",
    '        ? rewardProfileThresholds(',
    "          rewardChallengeProfile(parts[1]) + ':' + parts[2]",
    '        )',
    '        : null;',
    '    }',
    endRewardThresholdsMarker,
  ];

  return lines.join('\n');
}

/// Extracts the normalized (`\n`) generated threshold block from
/// [rulesContent], or returns `null` if markers are missing or malformed.
String? extractRewardThresholdsRulesBlock(String rulesContent) {
  final normalized = rulesContent.replaceAll('\r\n', '\n');
  final beginIndex = normalized.indexOf(beginRewardThresholdsMarker);
  if (beginIndex == -1) {
    return null;
  }
  final endIndex = normalized.indexOf(endRewardThresholdsMarker, beginIndex);
  if (endIndex == -1) {
    return null;
  }
  return normalized.substring(
    beginIndex,
    endIndex + endRewardThresholdsMarker.length,
  );
}

Future<void> main(List<String> args) async {
  final writeMode = args.contains('--write');
  final checkMode = args.contains('--check');
  final stdoutMode = args.contains('--stdout');
  final rulesPath =
      _readOptionValue(args, '--rules') ?? defaultFirestoreRulesPath;

  final modeCount =
      (writeMode ? 1 : 0) + (checkMode ? 1 : 0) + (stdoutMode ? 1 : 0);
  if (modeCount > 1) {
    stderr.writeln('Choose at most one of --stdout, --check, or --write.');
    exitCode = 64;
    return;
  }

  final generatedBlock = generateRewardThresholdsRulesBlock();

  if (stdoutMode) {
    stdout.writeln(generatedBlock);
    return;
  }

  final rulesFile = File(rulesPath);
  if (!rulesFile.existsSync()) {
    stderr.writeln('Rules file not found: $rulesPath');
    exitCode = 66;
    return;
  }

  final existingRaw = rulesFile.readAsStringSync();
  final existingBlock = extractRewardThresholdsRulesBlock(existingRaw);

  if (checkMode || !writeMode) {
    if (existingBlock == generatedBlock) {
      stdout.writeln(
        'firestore.rules reward threshold table matches ChallengeCatalog.',
      );
      return;
    }
    stderr.writeln(
      existingBlock == null
          ? 'Missing generated reward threshold markers in $rulesPath.'
          : 'firestore.rules reward threshold table is out of sync with ChallengeCatalog.',
    );
    exitCode = 1;
    return;
  }

  if (existingBlock == null) {
    stderr.writeln(
      'Cannot update $rulesPath: missing begin/end reward threshold markers.',
    );
    exitCode = 1;
    return;
  }

  final lineEnding = existingRaw.contains('\r\n') ? '\r\n' : '\n';
  final normalizedRaw = existingRaw.replaceAll('\r\n', '\n');
  final updatedNormalized = normalizedRaw.replaceRange(
    normalizedRaw.indexOf(beginRewardThresholdsMarker),
    normalizedRaw.indexOf(endRewardThresholdsMarker) +
        endRewardThresholdsMarker.length,
    generatedBlock,
  );
  final updatedRaw = lineEnding == '\r\n'
      ? updatedNormalized.replaceAll('\n', '\r\n')
      : updatedNormalized;
  rulesFile.writeAsStringSync(updatedRaw);
  stdout.writeln('Updated reward threshold table in $rulesPath.');
}

String _formatProfilePeriodEntry({
  required ChallengeVolumeProfile profile,
  required ChallengePeriod period,
  required ChallengePeriodThresholds thresholds,
}) {
  final medalThresholds = thresholds.forPeriod(period);
  return "        '${profile.storageValue}:${period.storageValue}': "
      "{'bronze': ${medalThresholds.bronze}, "
      "'silver': ${medalThresholds.silver}, "
      "'gold': ${medalThresholds.gold}},";
}

bool _samePeriodThresholds(
  ChallengePeriodThresholds left,
  ChallengePeriodThresholds right,
) {
  return left.daily.bronze == right.daily.bronze &&
      left.daily.silver == right.daily.silver &&
      left.daily.gold == right.daily.gold &&
      left.weekly.bronze == right.weekly.bronze &&
      left.weekly.silver == right.weekly.silver &&
      left.weekly.gold == right.weekly.gold &&
      left.monthly.bronze == right.monthly.bronze &&
      left.monthly.silver == right.monthly.silver &&
      left.monthly.gold == right.monthly.gold;
}

String? _readOptionValue(List<String> args, String flag) {
  for (var i = 0; i < args.length - 1; i++) {
    if (args[i] == flag) {
      return args[i + 1];
    }
  }
  return null;
}
