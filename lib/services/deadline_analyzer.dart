import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:html/parser.dart' as html;
import 'package:html/dom.dart' as dom;

import 'canvas_client.dart';

class AnalysisConfigurationException extends LmsException {
  const AnalysisConfigurationException()
    : super('본문 AI 분석이 설정되지 않았습니다. 서버의 OpenAI API 키를 등록한 뒤 다시 동기화해주세요.');
}

String plainText(String source) {
  final document = html.parse(source);
  for (final element in document.querySelectorAll('script,style')) {
    element.remove();
  }
  for (final element in document.querySelectorAll('p,div,li,br,tr,h1,h2,h3')) {
    element.nodes.add(dom.Text('\n'));
  }
  return (document.body?.text ?? '')
      .replaceAll(RegExp(r'[ \t]+'), ' ')
      .replaceAll(RegExp(r'\n\s*\n+'), '\n')
      .trim();
}

/// Broad gate, never a date parser: dates without an actionable deadline use no AI.
bool mayContainDeadline(String text) {
  final date = RegExp(
    r'\d{1,4}\s*[-/.월:]\s*\d{1,2}|\d{1,2}\s*일|오늘|내일|모레|이번\s*주|다음\s*주|[월화수목금토일]요일|자정|today|tomorrow|next\s+week|monday|tuesday|wednesday|thursday|friday|saturday|sunday|january|february|march|april|may|june|july|august|september|october|november|december',
    caseSensitive: false,
  );
  final action = RegExp(
    r'마감|기한|까지|제출|완료|수강|시청|응시|풀어|과제|보고서|deadline|due|submit|complete|watch|by\b',
    caseSensitive: false,
  );
  return date.hasMatch(text) && action.hasMatch(text);
}

bool hasAbsoluteDate(String text) =>
    RegExp(r'\d{4}\s*(?:년\s*|[-/.])\s*\d{1,2}\s*(?:월\s*|[-/.])\s*\d{1,2}')
        .hasMatch(text);

class DeadlineAnalyzer {
  DeadlineAnalyzer({http.Client? client, String? baseUrl})
    : _client = client ?? http.Client(),
      baseUrl =
          baseUrl ??
          (kIsWeb
              ? const String.fromEnvironment(
                  'ANALYSIS_BASE_URL',
                  defaultValue: kDebugMode ? 'http://127.0.0.1:8000' : '',
                )
              : const String.fromEnvironment('ANALYSIS_BASE_URL'));
  final http.Client _client;
  final String baseUrl;

  Future<List<Map<String, dynamic>>> analyze({
    required String id,
    required String title,
    required String body,
    required DateTime? postedAt,
    required String courseId,
  }) async {
    if (!mayContainDeadline(body)) return [];
    final base = Uri.tryParse(
      kIsWeb && baseUrl.isEmpty ? Uri.base.origin : baseUrl,
    );
    if (base == null || !base.hasAuthority) {
      throw const LmsException('본문 기한 분석 서버가 설정되지 않았습니다. 공식 기한은 가져왔습니다.');
    }
    if (base.scheme != 'https' &&
        !(base.scheme == 'http' &&
            ['localhost', '127.0.0.1', '10.0.2.2'].contains(base.host))) {
      throw const LmsException('분석 서버에는 HTTPS 주소를 사용해주세요.');
    }
    try {
      final response = await _client
          .post(
            base.resolve('/api/v1/analysis/deadlines'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'activity_id': id,
              'course_id': courseId,
              'title': title,
              'body_html': body,
              'posted_at': postedAt?.toUtc().toIso8601String(),
              'timezone': 'Asia/Seoul',
            }),
          )
          .timeout(const Duration(seconds: 50));
      if (response.statusCode == 503) {
        throw const AnalysisConfigurationException();
      }
      if (response.statusCode != 200) {
        throw const LmsException('본문 기한 분석에 실패했습니다. 기존 일정은 유지됩니다.');
      }
      final result =
          jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
      if (result['activity_id'] != id ||
          !['completed', 'no_deadline'].contains(result['analysis_status'])) {
        throw const FormatException();
      }
      return (result['events'] as List).cast<Map<String, dynamic>>();
    } on TimeoutException {
      throw const LmsException('본문 기한 분석 시간이 초과되었습니다.');
    } on http.ClientException {
      throw const LmsException('본문 기한 분석 서버에 연결할 수 없습니다.');
    } on FormatException {
      throw const LmsException('본문 기한 분석 결과가 올바르지 않습니다.');
    }
  }

  void close() => _client.close();
}
