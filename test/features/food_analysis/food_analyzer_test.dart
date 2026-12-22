import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pose_estimation_app/features/food_analysis/domain/models/food_analysis_result.dart';
import 'package:pose_estimation_app/features/food_analysis/infrastructure/food_analyzer.dart';
import 'package:pose_estimation_app/features/food_analysis/presentation/providers/food_analysis_provider.dart';

final _endpoint = Uri.parse('https://example.com/analyzeFood');
final _image = Uint8List.fromList([0xFF, 0xD8, 0xFF]);

http.Response _success() {
  const range = {'min': 10, 'max': 20, 'unit': 'g'};
  return http.Response.bytes(
    utf8.encode(
      jsonEncode({
        'result': {
          'foods': [
            {'name': 'Şehriyeli pilav', 'portion_estimate': '150-200g'},
          ],
          'protein': range,
          'carbs': range,
          'fat': range,
          'calories': {'min': 200, 'max': 260, 'unit': 'kcal'},
          'confidence': 'medium',
        },
      }),
    ),
    200,
  );
}

FoodAnalyzer _analyzer(
  Future<http.Response> Function(http.Request request) handler, {
  List<bool>? refreshCalls,
  Duration requestTimeout = const Duration(seconds: 5),
}) {
  return FoodAnalyzer(
    endpoint: _endpoint,
    loadIdToken: ({required forceRefresh}) async {
      refreshCalls?.add(forceRefresh);
      return forceRefresh ? 'fresh' : 'stale';
    },
    client: MockClient(handler),
    requestTimeout: requestTimeout,
  );
}

Matcher _throwsFailure(FoodAnalysisFailure failure) {
  return throwsA(
    isA<FoodAnalysisException>().having((e) => e.failure, 'failure', failure),
  );
}

void main() {
  test('sends the photo with the user token and parses the result', () async {
    late http.Request request;
    final analyzer = _analyzer((received) async {
      request = received;
      return _success();
    });

    final result = await analyzer.analyze(
      imageBytes: _image,
      mimeType: 'image/jpeg',
      prompt: ' az yağlı ',
    );

    expect(request.url, _endpoint);
    expect(request.headers['authorization'], 'Bearer stale');
    expect(jsonDecode(request.body), {
      'data': {
        'imageBase64': base64Encode(_image),
        'mimeType': 'image/jpeg',
        'note': 'az yağlı',
      },
    });
    expect(result.foods.single.name, 'Şehriyeli pilav');
    expect(result.calories.max, 260);
  });

  test('refreshes the token once after 401', () async {
    final refreshCalls = <bool>[];
    final analyzer = _analyzer(
      (request) async => request.headers['authorization'] == 'Bearer fresh'
          ? _success()
          : http.Response('{}', 401),
      refreshCalls: refreshCalls,
    );

    await analyzer.analyze(imageBytes: _image, mimeType: 'image/jpeg');

    expect(refreshCalls, [false, true]);
  });

  test('maps limit, server, timeout and missing URL failures', () async {
    Future<FoodAnalysisResult> run(FoodAnalyzer analyzer) =>
        analyzer.analyze(imageBytes: _image, mimeType: 'image/jpeg');

    await expectLater(
      run(_analyzer((_) async => http.Response('{}', 429))),
      _throwsFailure(FoodAnalysisFailure.limitReached),
    );
    await expectLater(
      run(_analyzer((_) async => http.Response('{}', 503))),
      _throwsFailure(FoodAnalysisFailure.unavailable),
    );
    await expectLater(
      run(
        _analyzer(
          (_) => Completer<http.Response>().future,
          requestTimeout: const Duration(milliseconds: 10),
        ),
      ),
      _throwsFailure(FoodAnalysisFailure.timeout),
    );
    await expectLater(
      run(FoodAnalyzer(endpoint: null, loadIdToken: _noToken)),
      _throwsFailure(FoodAnalysisFailure.notConfigured),
    );
  });

  test('accepts only https or local function URLs', () {
    expect(parseAnalyzeFoodUrl(''), isNull);
    expect(parseAnalyzeFoodUrl('http://example.com/analyzeFood'), isNull);
    expect(parseAnalyzeFoodUrl(_endpoint.toString()), _endpoint);
    expect(parseAnalyzeFoodUrl('http://10.0.2.2:5001/analyzeFood'), isNotNull);
  });

  test('keeps a failed entry and replaces it on retry', () async {
    var calls = 0;
    final notifier = FoodAnalysisNotifier(
      analyzer: _analyzer((_) async {
        calls += 1;
        return calls == 1 ? http.Response('{}', 429) : _success();
      }),
    );
    addTearDown(notifier.dispose);

    await notifier.analyze(imageBytes: _image, mimeType: 'image/jpeg');
    final failed = notifier.state.entries.single;
    expect(failed.status, FoodAnalysisStatus.failed);
    expect(failed.failure, FoodAnalysisFailure.limitReached);

    await notifier.retry(failed);
    expect(notifier.state.entries.single.status, FoodAnalysisStatus.success);
    expect(notifier.state.isAnalyzing, isFalse);
  });
}

Future<String> _noToken({required bool forceRefresh}) async => '';
