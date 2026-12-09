import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:http/http.dart' as http;

import '../domain/models/food_analysis_result.dart';

String get _geminiApiKey => dotenv.env['GEMINI_API_KEY'] ?? '';

const String _geminiModel = 'gemini-3.5-flash-lite';

const String _systemPrompt = '''
Sen bir yemek analiz asistanısın. Fotoğraftaki yemekleri tespit et ve tahmini makro besin değerlerini JSON olarak döndür.

Kurallar:
- Porsiyonları gram cinsinden ARALIK olarak tahmin et (örn "150-200g").
- Makroları da ARALIK olarak ver.
- Emin olamadığın durumlarda "confidence" alanını "low" yap.
- Tıbbi/beslenme tavsiyesi verme; sadece tahmin sun.
- Kullanıcının verdiği notu dikkate al (ör. "az yağlı", "yarım porsiyon").
''';

const Map<String, dynamic> _macroSchema = {
  'type': 'OBJECT',
  'properties': {
    'min': {'type': 'NUMBER'},
    'max': {'type': 'NUMBER'},
    'unit': {'type': 'STRING'},
  },
  'required': ['min', 'max', 'unit'],
};

const Map<String, dynamic> _responseSchema = {
  'type': 'OBJECT',
  'properties': {
    'foods': {
      'type': 'ARRAY',
      'items': {
        'type': 'OBJECT',
        'properties': {
          'name': {'type': 'STRING'},
          'portion_estimate': {'type': 'STRING'},
        },
        'required': ['name', 'portion_estimate'],
      },
    },
    'protein': _macroSchema,
    'carbs': _macroSchema,
    'fat': _macroSchema,
    'calories': {
      'type': 'OBJECT',
      'properties': {
        'min': {'type': 'NUMBER'},
        'max': {'type': 'NUMBER'},
        'unit': {'type': 'STRING'},
      },
      'required': ['min', 'max', 'unit'],
    },
    'confidence': {
      'type': 'STRING',
      'enum': ['high', 'medium', 'low'],
    },
    'notes': {'type': 'STRING'},
  },
  'required': ['foods', 'protein', 'carbs', 'fat', 'calories', 'confidence'],
};

class FoodAnalysisException implements Exception {
  FoodAnalysisException(this.message);
  final String message;
  @override
  String toString() => message;
}

class GeminiFoodAnalyzer {
  GeminiFoodAnalyzer({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  bool get isConfigured => _geminiApiKey.isNotEmpty;

  Future<FoodAnalysisResult> analyze({
    required Uint8List imageBytes,
    required String mimeType,
    String? prompt,
  }) async {
    if (!isConfigured) {
      throw FoodAnalysisException(
        'Gemini API anahtarı eksik. .env dosyasında GEMINI_API_KEY tanımla.',
      );
    }

    final userPrompt = (prompt?.trim().isNotEmpty ?? false)
        ? '\n\nKullanıcı notu: ${prompt!.trim()}'
        : '';

    final body = {
      'contents': [
        {
          'role': 'user',
          'parts': [
            {'text': '$_systemPrompt$userPrompt'},
            {
              'inline_data': {
                'mime_type': mimeType,
                'data': base64Encode(imageBytes),
              },
            },
          ],
        },
      ],
      'generationConfig': {
        'responseMimeType': 'application/json',
        'responseSchema': _responseSchema,
        'maxOutputTokens': 2048,
        'temperature': 0.2,
      },
    };

    final uri = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/'
      '$_geminiModel:generateContent?key=$_geminiApiKey',
    );

    final response = await _client.post(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(body),
    );

    if (response.statusCode != 200) {
      throw FoodAnalysisException(
        'Gemini API hatası (${response.statusCode}): ${response.body}',
      );
    }

    final json = jsonDecode(response.body) as Map<String, dynamic>;
    final candidates = json['candidates'] as List<dynamic>?;
    if (candidates == null || candidates.isEmpty) {
      throw FoodAnalysisException('Model yanıt vermedi.');
    }
    final content =
        (candidates.first as Map<String, dynamic>)['content']
            as Map<String, dynamic>?;
    final parts = content?['parts'] as List<dynamic>?;
    if (parts == null || parts.isEmpty) {
      throw FoodAnalysisException('Model içerik döndürmedi.');
    }
    final text = (parts.first as Map<String, dynamic>)['text'] as String?;
    if (text == null || text.isEmpty) {
      throw FoodAnalysisException('Model metni boş.');
    }

    final parsed = jsonDecode(text) as Map<String, dynamic>;
    return FoodAnalysisResult.fromJson(parsed);
  }
}
