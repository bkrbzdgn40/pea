import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../domain/models/food_analysis_result.dart';

class FoodAnalysisException implements Exception {
  const FoodAnalysisException(this.failure);
  final FoodAnalysisFailure failure;
}

Uri? parseAnalyzeFoodUrl(String rawUrl) {
  final uri = Uri.tryParse(rawUrl.trim());
  if (uri == null || uri.host.isEmpty) return null;
  const localHosts = {'localhost', '127.0.0.1', '10.0.2.2'};
  final isAllowed =
      uri.scheme == 'https' ||
      (uri.scheme == 'http' && localHosts.contains(uri.host));
  return isAllowed ? uri : null;
}

class FoodAnalyzer {
  FoodAnalyzer({
    required this.endpoint,
    required this.loadIdToken,
    http.Client? client,
    this.requestTimeout = const Duration(seconds: 45),
  }) : _client = client ?? http.Client();

  final Uri? endpoint;
  final Future<String> Function({required bool forceRefresh}) loadIdToken;
  final Duration requestTimeout;
  final http.Client _client;

  Future<FoodAnalysisResult> analyze({
    required Uint8List imageBytes,
    required String mimeType,
    String? prompt,
  }) async {
    final url = endpoint;
    if (url == null) {
      throw const FoodAnalysisException(FoodAnalysisFailure.notConfigured);
    }

    final body = jsonEncode({
      'data': {
        'imageBase64': base64Encode(imageBytes),
        'mimeType': mimeType,
        'note': prompt?.trim() ?? '',
      },
    });

    try {
      var response = await _post(url, body, forceRefresh: false);
      if (response.statusCode == 401) {
        response = await _post(url, body, forceRefresh: true);
      }
      if (response.statusCode == 429) {
        throw const FoodAnalysisException(FoodAnalysisFailure.limitReached);
      }
      if (response.statusCode != 200) {
        throw const FoodAnalysisException(FoodAnalysisFailure.unavailable);
      }
      final decoded =
          jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
      return FoodAnalysisResult.fromJson(
        decoded['result'] as Map<String, dynamic>,
      );
    } on TimeoutException {
      throw const FoodAnalysisException(FoodAnalysisFailure.timeout);
    }
  }

  Future<http.Response> _post(
    Uri url,
    String body, {
    required bool forceRefresh,
  }) async {
    final token = await loadIdToken(forceRefresh: forceRefresh);
    return _client
        .post(
          url,
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: body,
        )
        .timeout(requestTimeout);
  }
}
