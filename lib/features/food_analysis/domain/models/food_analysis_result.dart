import 'dart:typed_data';

enum FoodAnalysisStatus { analyzing, success, failed }

enum FoodAnalysisFailure { notConfigured, limitReached, timeout, unavailable }

class MacroRange {
  const MacroRange({required this.min, required this.max, required this.unit});
  final double min;
  final double max;
  final String unit;

  factory MacroRange.fromJson(Map<String, dynamic> json) => MacroRange(
    min: (json['min'] as num).toDouble(),
    max: (json['max'] as num).toDouble(),
    unit: (json['unit'] as String?) ?? 'g',
  );

  Map<String, dynamic> toJson() => {'min': min, 'max': max, 'unit': unit};
}

class DetectedFood {
  const DetectedFood({required this.name, required this.portionEstimate});
  final String name;
  final String portionEstimate;

  factory DetectedFood.fromJson(Map<String, dynamic> json) => DetectedFood(
    name: json['name'] as String,
    portionEstimate: json['portion_estimate'] as String,
  );

  Map<String, dynamic> toJson() => {
    'name': name,
    'portion_estimate': portionEstimate,
  };
}

class FoodAnalysisResult {
  const FoodAnalysisResult({
    required this.foods,
    required this.protein,
    required this.carbs,
    required this.fat,
    required this.calories,
    required this.confidence,
    this.notes,
  });

  final List<DetectedFood> foods;
  final MacroRange protein;
  final MacroRange carbs;
  final MacroRange fat;
  final MacroRange calories;
  final String confidence; // 'high' | 'medium' | 'low'
  final String? notes;

  factory FoodAnalysisResult.fromJson(Map<String, dynamic> json) {
    return FoodAnalysisResult(
      foods: (json['foods'] as List<dynamic>)
          .map((e) => DetectedFood.fromJson(e as Map<String, dynamic>))
          .toList(growable: false),
      protein: MacroRange.fromJson(json['protein'] as Map<String, dynamic>),
      carbs: MacroRange.fromJson(json['carbs'] as Map<String, dynamic>),
      fat: MacroRange.fromJson(json['fat'] as Map<String, dynamic>),
      calories: MacroRange.fromJson(json['calories'] as Map<String, dynamic>),
      confidence: json['confidence'] as String? ?? 'low',
      notes: json['notes'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
    'foods': foods.map((e) => e.toJson()).toList(),
    'protein': protein.toJson(),
    'carbs': carbs.toJson(),
    'fat': fat.toJson(),
    'calories': calories.toJson(),
    'confidence': confidence,
    'notes': notes,
  };
}

class FoodAnalysisEntry {
  const FoodAnalysisEntry({
    required this.id,
    required this.createdAt,
    required this.status,
    this.prompt,
    this.imageBytes,
    this.result,
    this.failure,
  });

  final String id;
  final DateTime createdAt;
  final FoodAnalysisStatus status;
  final String? prompt;
  final Uint8List? imageBytes;
  final FoodAnalysisResult? result;
  final FoodAnalysisFailure? failure;

  FoodAnalysisEntry copyWith({
    FoodAnalysisStatus? status,
    FoodAnalysisResult? result,
    FoodAnalysisFailure? failure,
  }) {
    return FoodAnalysisEntry(
      id: id,
      createdAt: createdAt,
      status: status ?? this.status,
      prompt: prompt,
      imageBytes: imageBytes,
      result: result ?? this.result,
      failure: failure ?? this.failure,
    );
  }
}
