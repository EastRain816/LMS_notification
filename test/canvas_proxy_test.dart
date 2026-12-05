import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lms_notification/services/canvas_client.dart';

void main() {
  test('Gateway routes school URLs with the token in the header and preserves next-page traversal', () async {
    var calls = 0;
    final canvas = CanvasClient(
      'synthetic-token',
      proxyBaseUrl: 'http://127.0.0.1:8000',
      client: MockClient((request) async {
        calls++;
        expect(request.url.origin, 'http://127.0.0.1:8000');
        expect(request.url.path, '/api/v1/lms/proxy');
        expect(request.headers['Authorization'], 'Bearer synthetic-token');
        expect(request.url.toString(), isNot(contains('synthetic-token')));
        expect(request.followRedirects, isFalse);
        final school = Uri.parse(request.url.queryParameters['url']!);
        expect(school.host, 'lms.handong.edu');
        return http.Response(
          jsonEncode([
            {'id': calls},
          ]),
          200,
          headers: calls == 1
              ? {
                  'link': '<https://lms.handong.edu/api/v1/users/self/enrollments?page=2>; rel="next"',
                }
              : {},
        );
      }),
    );
    expect(await canvas.list('/api/v1/users/self/enrollments'), [
      {'id': 1},
      {'id': 2},
    ]);
    expect(calls, 2);
  });

  test('Unavailable gateway does not accuse the student token or internet connection', () async {
    final canvas = CanvasClient(
      'synthetic-token',
      proxyBaseUrl: 'http://127.0.0.1:8000',
      client: MockClient(
        (request) async => throw http.ClientException('Failed to fetch'),
      ),
    );
    await expectLater(
      canvas.object('/api/v1/users/self/profile'),
      throwsA(
        isA<LmsException>().having(
          (e) => e.message,
          'message',
          contains('서버가 실행 중인지'),
        ),
      ),
    );
  });

  test('Native clients keep direct LMS routing', () async {
    final canvas = CanvasClient(
      'synthetic-token',
      client: MockClient((request) async {
        expect(request.url.host, 'lms.handong.edu');
        return http.Response('{"id":1}', 200);
      }),
    );
    expect(await canvas.object('/api/v1/users/self/profile'), {'id': 1});
  });
}
