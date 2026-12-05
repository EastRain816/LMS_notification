import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

class LmsException implements Exception {
  const LmsException(this.message, {this.statusCode});
  final String message;

  /// HTTP status from the LMS when the failure came from a response.
  final int? statusCode;
  @override
  String toString() => message;
}

/// Native apps read Canvas directly; browsers use our stateless Canvas gateway.
/// Original URLs are validated before either route; redirects are never followed.
class CanvasClient {
  CanvasClient(
    this.token, {
    http.Client? client,
    String? proxyBaseUrl,
    this.learningxBaseUrl,
  }) : _client = client ?? http.Client(),
       proxyBaseUrl =
           proxyBaseUrl ??
           (kIsWeb
               ? const String.fromEnvironment(
                   'LMS_PROXY_BASE_URL',
                   defaultValue: kDebugMode ? 'http://127.0.0.1:8000' : '',
                 )
               : null);
  final String token;
  final http.Client _client;
  final String? proxyBaseUrl;
  final String? learningxBaseUrl;
  static final origin = Uri.parse('https://lms.handong.edu');

  /// LTI login needs a persistent cookie jar across several upstream requests.
  /// Keep that exchange on our server for both browser and native clients.
  Future<Map<String, dynamic>> weeklyItems(
    String courseId, {
    String? backendBaseUrl,
  }) async {
    const configured = String.fromEnvironment('LEARNINGX_BASE_URL');
    final address =
        learningxBaseUrl ??
        (configured.isNotEmpty ? configured : null) ??
        proxyBaseUrl ??
        backendBaseUrl ??
        '';
    final base = Uri.tryParse(
      kIsWeb && address.isEmpty ? Uri.base.origin : address,
    );
    if (base == null ||
        !base.hasAuthority ||
        base.userInfo.isNotEmpty ||
        (base.scheme != 'https' &&
            !(base.scheme == 'http' &&
                ['localhost', '127.0.0.1', '10.0.2.2'].contains(base.host)))) {
      throw const LmsException('주차학습 연결 서버가 설정되지 않았습니다. 서버 주소를 확인해주세요.');
    }
    if (!RegExp(r'^[1-9]\d*$').hasMatch(courseId)) {
      throw const LmsException('주차학습 과목 정보가 올바르지 않습니다.');
    }
    try {
      final request =
          http.Request(
              'GET',
              base.resolve('/api/v1/lms/courses/$courseId/weekly-items'),
            )
            ..followRedirects = false
            ..headers.addAll({
              'Authorization': 'Bearer $token',
              'Accept': 'application/json',
            });
      final response = await _client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 120));
      if (response.statusCode != 200) {
        throw LmsException(
          '주차학습 인증·조회에 실패했습니다 (${response.statusCode}). 기존 일정은 유지됩니다.',
        );
      }
      final data = jsonDecode(utf8.decode(response.bodyBytes));
      if (data is! Map<String, dynamic> ||
          data['course_id'].toString() != courseId ||
          data['items'] is! List ||
          data['failed_item_ids'] is! List ||
          data['failed_module_ids'] is! List) {
        throw const FormatException();
      }
      for (final item in data['items'] as List) {
        if (item is! Map<String, dynamic> ||
            item['module_item_id'] is! int ||
            item['title'] is! String ||
            item['description'] is! String ||
            (item['due_at'] != null && item['due_at'] is! String) ||
            (item['completed'] != null && item['completed'] is! bool)) {
          throw const FormatException();
        }
      }
      return data;
    } on TimeoutException {
      throw const LmsException('주차학습 조회 시간이 초과되었습니다. 기존 일정은 유지됩니다.');
    } on http.ClientException {
      throw const LmsException('주차학습 연결 서버에 접속할 수 없습니다. 기존 일정은 유지됩니다.');
    } on FormatException {
      throw const LmsException('주차학습 응답 형식이 올바르지 않습니다. 기존 일정은 유지됩니다.');
    }
  }

  Future<dynamic> _get(Uri uri) async {
    if (uri.scheme != 'https' ||
        uri.host != origin.host ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty) {
      throw const LmsException('허용되지 않은 LMS 주소입니다.');
    }
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        var target = uri;
        if (proxyBaseUrl != null) {
          final base = Uri.tryParse(
            proxyBaseUrl!.isEmpty ? Uri.base.origin : proxyBaseUrl!,
          );
          if (base == null ||
              !base.hasAuthority ||
              base.userInfo.isNotEmpty ||
              (base.scheme != 'https' &&
                  !(base.scheme == 'http' &&
                      ['localhost', '127.0.0.1'].contains(base.host)))) {
            throw const LmsException('LMS 연결 서버 주소를 확인해주세요.');
          }
          target = base
              .resolve('/api/v1/lms/proxy')
              .replace(queryParameters: {'url': uri.toString()});
        }
        final request = http.Request('GET', target)..followRedirects = false;
        request.headers.addAll({
          'Authorization': 'Bearer $token',
          'Accept': 'application/json',
        });
        final streamed = await _client
            .send(request)
            .timeout(const Duration(seconds: 25));
        final response = await http.Response.fromStream(streamed)
            .timeout(const Duration(seconds: 25));
        if ((response.statusCode == 429 || response.statusCode >= 500) &&
            attempt < 2) {
          final seconds =
              int.tryParse(response.headers['retry-after'] ?? '') ??
              (attempt + 1);
          await Future<void>.delayed(Duration(seconds: seconds.clamp(1, 5)));
          continue;
        }
        if (response.statusCode == 401 || response.statusCode == 403) {
          throw const LmsException(
            'LMS 접근 권한을 확인해주세요. 토큰 만료 또는 과목 접근 제한일 수 있습니다.',
          );
        }
        if (response.statusCode != 200) {
          if (proxyBaseUrl != null &&
              [502, 504].contains(response.statusCode)) {
            throw const LmsException(
              '연결 서버가 학교 LMS에 접속하지 못했습니다. 잠시 후 다시 시도해주세요.',
            );
          }
          throw LmsException(
            'LMS 조회에 실패했습니다 (${response.statusCode}).',
            statusCode: response.statusCode,
          );
        }
        final body = jsonDecode(utf8.decode(response.bodyBytes));
        return (body: body, link: response.headers['link']);
      } on TimeoutException {
        throw const LmsException('LMS 응답 시간이 초과되었습니다. 다시 시도해주세요.');
      } on http.ClientException {
        if (proxyBaseUrl != null) {
          throw const LmsException('LMS 연결 서버에 접속할 수 없습니다. 서버가 실행 중인지 확인해주세요.');
        }
        throw const LmsException('LMS에 연결할 수 없습니다. 네트워크를 확인해주세요.');
      } on FormatException {
        throw const LmsException('LMS 응답 형식이 올바르지 않습니다.');
      }
    }
    throw const LmsException('LMS가 일시적으로 응답하지 않습니다.');
  }

  Future<Map<String, dynamic>> object(
    String path, [
    Map<String, String>? query,
  ]) async {
    final result = await _get(
      origin.resolve(path).replace(queryParameters: query),
    );
    if (result.body is! Map<String, dynamic>) {
      throw const LmsException('LMS 상세 응답이 올바르지 않습니다.');
    }
    return result.body as Map<String, dynamic>;
  }

  Future<List<Map<String, dynamic>>> list(
    String path, [
    Map<String, String>? query,
  ]) async {
    Uri? next = origin
        .resolve(path)
        .replace(queryParameters: {'per_page': '100', ...?query});
    final seen = <String>{};
    final items = <Map<String, dynamic>>[];
    while (next != null) {
      if (!seen.add(next.toString()) || seen.length > 500) {
        throw const LmsException('LMS 페이지 목록을 확인할 수 없습니다.');
      }
      final result = await _get(next);
      if (result.body is! List) {
        throw const LmsException('LMS 목록 응답이 올바르지 않습니다.');
      }
      for (final item in result.body as List) {
        if (item is! Map<String, dynamic>) {
          throw const LmsException('LMS 항목 응답이 올바르지 않습니다.');
        }
        items.add(item);
      }
      final link = result.link as String?;
      final match = link == null
          ? null
          : RegExp(r'<([^>]+)>;\s*rel="next"').firstMatch(link);
      next = match == null ? null : next.resolve(match.group(1)!);
    }
    return items;
  }

  void close() => _client.close();
}
