import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../auth/presentation/providers/auth_providers.dart';
import '../../domain/models/food_analysis_result.dart';
import '../../infrastructure/food_analyzer.dart';

class FoodAnalysisState {
  const FoodAnalysisState({this.entries = const [], this.isAnalyzing = false});
  final List<FoodAnalysisEntry> entries;
  final bool isAnalyzing;

  FoodAnalysisState copyWith({
    List<FoodAnalysisEntry>? entries,
    bool? isAnalyzing,
  }) {
    return FoodAnalysisState(
      entries: entries ?? this.entries,
      isAnalyzing: isAnalyzing ?? this.isAnalyzing,
    );
  }
}

class FoodAnalysisNotifier extends StateNotifier<FoodAnalysisState> {
  FoodAnalysisNotifier({required FoodAnalyzer analyzer})
    : _analyzer = analyzer,
      super(const FoodAnalysisState());

  final FoodAnalyzer _analyzer;

  Future<void> analyze({
    required Uint8List imageBytes,
    required String mimeType,
    String? prompt,
  }) async {
    if (state.isAnalyzing) return;

    final id = DateTime.now().microsecondsSinceEpoch.toString();
    final placeholder = FoodAnalysisEntry(
      id: id,
      createdAt: DateTime.now(),
      status: FoodAnalysisStatus.analyzing,
      prompt: prompt,
      imageBytes: imageBytes,
    );

    state = state.copyWith(
      entries: [placeholder, ...state.entries],
      isAnalyzing: true,
    );

    try {
      final result = await _analyzer.analyze(
        imageBytes: imageBytes,
        mimeType: mimeType,
        prompt: prompt,
      );
      _replace(
        id,
        placeholder.copyWith(
          status: FoodAnalysisStatus.success,
          result: result,
        ),
      );
    } on FoodAnalysisException catch (e) {
      _replace(
        id,
        placeholder.copyWith(
          status: FoodAnalysisStatus.failed,
          failure: e.failure,
        ),
      );
    } catch (_) {
      _replace(
        id,
        placeholder.copyWith(
          status: FoodAnalysisStatus.failed,
          failure: FoodAnalysisFailure.unavailable,
        ),
      );
    } finally {
      if (mounted) state = state.copyWith(isAnalyzing: false);
    }
  }

  Future<void> retry(FoodAnalysisEntry entry) async {
    if (entry.imageBytes == null || state.isAnalyzing) return;
    state = state.copyWith(
      entries: state.entries.where((e) => e.id != entry.id).toList(),
    );
    await analyze(
      imageBytes: entry.imageBytes!,
      mimeType: _mimeFromBytes(entry.imageBytes!),
      prompt: entry.prompt,
    );
  }

  void _replace(String id, FoodAnalysisEntry updated) {
    if (!mounted) return;
    state = state.copyWith(
      entries: [for (final e in state.entries) e.id == id ? updated : e],
    );
  }

  void deleteEntry(String id) {
    state = state.copyWith(
      entries: state.entries.where((e) => e.id != id).toList(),
    );
  }

  String _mimeFromBytes(Uint8List bytes) {
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return 'image/jpeg';
    }
    if (bytes.length >= 4 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'image/png';
    }
    return 'image/jpeg';
  }
}

final foodAnalysisProvider =
    StateNotifierProvider<FoodAnalysisNotifier, FoodAnalysisState>((ref) {
      ref.watch(currentUserIdProvider);
      final authRepository = ref.watch(authRepositoryProvider);
      return FoodAnalysisNotifier(
        analyzer: FoodAnalyzer(
          endpoint: parseAnalyzeFoodUrl(
            const String.fromEnvironment('ANALYZE_FOOD_URL'),
          ),
          loadIdToken: ({required bool forceRefresh}) =>
              authRepository.getIdToken(forceRefresh: forceRefresh),
        ),
      );
    });
