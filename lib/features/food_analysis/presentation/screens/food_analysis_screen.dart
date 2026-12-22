import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../../../app/localization/app_localizations.dart';
import '../../../../app/theme/app_design_tokens.dart';
import '../providers/food_analysis_provider.dart';
import '../widgets/food_analysis_card.dart';

class FoodAnalysisScreen extends ConsumerStatefulWidget {
  const FoodAnalysisScreen({super.key});

  @override
  ConsumerState<FoodAnalysisScreen> createState() => _FoodAnalysisScreenState();
}

class _FoodAnalysisScreenState extends ConsumerState<FoodAnalysisScreen> {
  bool _showForm = false;
  Uint8List? _imageBytes;
  String? _mimeType;
  final _promptController = TextEditingController();
  final _picker = ImagePicker();

  @override
  void dispose() {
    _promptController.dispose();
    super.dispose();
  }

  Future<void> _pickPhoto(ImageSource source) async {
    try {
      final file = await _picker.pickImage(
        source: source,
        imageQuality: 80,
        maxWidth: 1280,
      );
      if (file == null) return;
      final bytes = await file.readAsBytes();
      setState(() {
        _imageBytes = bytes;
        _mimeType = file.mimeType ?? _mimeFromPath(file.path);
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Fotoğraf seçilemedi: $e')));
    }
  }

  String _mimeFromPath(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.webp')) return 'image/webp';
    return 'image/jpeg';
  }

  Future<void> _send() async {
    final l10n = AppLocalizations.of(context);
    if (_imageBytes == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.foodAnalysisPhotoRequired)));
      return;
    }
    final prompt = _promptController.text.trim();
    final bytes = _imageBytes!;
    final mime = _mimeType ?? 'image/jpeg';

    setState(() {
      _imageBytes = null;
      _mimeType = null;
      _promptController.clear();
      _showForm = false;
    });

    await ref
        .read(foodAnalysisProvider.notifier)
        .analyze(
          imageBytes: bytes,
          mimeType: mime,
          prompt: prompt.isEmpty ? null : prompt,
        );
  }

  Future<void> _showDeleteDialog(
    BuildContext context,
    AppLocalizations l10n,
    String id,
  ) async {
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.primarySurface,
        title: Text(l10n.foodAnalysisDeleteTitle),
        content: Text(l10n.foodAnalysisDeleteMessage),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () {
              Navigator.pop(ctx);
              ref.read(foodAnalysisProvider.notifier).deleteEntry(id);
            },
            child: Text(l10n.delete),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final state = ref.watch(foodAnalysisProvider);
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.foodAnalysis)),
      body: SafeArea(
        child: _showForm
            ? SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () => setState(() {
                        _showForm = false;
                        _imageBytes = null;
                        _mimeType = null;
                        _promptController.clear();
                      }),
                      icon: const Icon(Icons.close),
                      label: Text(l10n.cancel),
                    ),
                    const SizedBox(height: 8),
                    _buildForm(context, l10n, theme),
                  ],
                ),
              )
            : Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                    child: SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: () => setState(() => _showForm = true),
                        icon: const Icon(Icons.add_a_photo_outlined),
                        label: Text(l10n.foodAnalysisNew),
                      ),
                    ),
                  ),
                  Expanded(
                    child: state.entries.isEmpty
                        ? _buildEmptyState(l10n, theme)
                        : ListView.builder(
                            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                            itemCount: state.entries.length,
                            itemBuilder: (context, index) {
                              final entry = state.entries[index];
                              return FoodAnalysisCard(
                                entry: entry,
                                onRetry: () => ref
                                    .read(foodAnalysisProvider.notifier)
                                    .retry(entry),
                                // SİLME İŞLEMİ BURADA BAĞLANIYOR:
                                onDelete: () =>
                                    _showDeleteDialog(context, l10n, entry.id),
                              );
                            },
                          ),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _buildForm(
    BuildContext context,
    AppLocalizations l10n,
    ThemeData theme,
  ) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: AppColors.primarySurface,
        borderRadius: BorderRadius.circular(AppRadii.surface),
        border: Border.all(color: AppColors.surfaceBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_imageBytes != null)
            Stack(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadii.small),
                  child: Image.memory(
                    _imageBytes!,
                    height: 160,
                    width: double.infinity,
                    fit: BoxFit.cover,
                  ),
                ),
                Positioned(
                  top: 4,
                  right: 4,
                  child: IconButton.filledTonal(
                    iconSize: 18,
                    onPressed: () => setState(() {
                      _imageBytes = null;
                      _mimeType = null;
                    }),
                    icon: const Icon(Icons.close),
                  ),
                ),
              ],
            )
          else
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _pickPhoto(ImageSource.camera),
                    icon: const Icon(Icons.camera_alt_outlined),
                    label: Text(l10n.foodAnalysisPickCamera),
                  ),
                ),
                const SizedBox(width: AppSpacing.xs),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _pickPhoto(ImageSource.gallery),
                    icon: const Icon(Icons.photo_library_outlined),
                    label: Text(l10n.foodAnalysisPickGallery),
                  ),
                ),
              ],
            ),
          const SizedBox(height: AppSpacing.xs),
          TextField(
            controller: _promptController,
            minLines: 1,
            maxLines: 3,
            maxLength: 300,
            textInputAction: TextInputAction.send,
            onSubmitted: (_) => _send(),
            decoration: InputDecoration(
              hintText: l10n.foodAnalysisPromptHint,
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            l10n.foodAnalysisPrivacyNotice,
            style: theme.textTheme.bodySmall?.copyWith(
              color: AppColors.mutedForeground,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          FilledButton.icon(
            onPressed: _imageBytes == null ? null : _send,
            icon: const Icon(Icons.send),
            label: Text(l10n.foodAnalysisSend),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(AppLocalizations l10n, ThemeData theme) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xxl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.restaurant_menu_rounded,
              size: 56,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              l10n.foodAnalysisEmptyTitle,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: AppSpacing.xxs),
            Text(
              l10n.foodAnalysisEmptyMessage,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
