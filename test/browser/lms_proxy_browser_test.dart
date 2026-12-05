import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:lms_notification/services/canvas_client.dart';

void main() {
  test('Chrome can read local gateway health with CORS enabled', () async {
    final result = await http.get(
      Uri.parse('http://127.0.0.1:8000/health'),
      headers: {'Authorization': 'Bearer synthetic-token'},
    );
    expect(result.statusCode, 200);
    expect(result.body, contains('"status":"ok"'));
  }, skip: !kIsWeb);

  test('Chrome default Canvas client reaches the school through gateway instead of a CORS failure', () async {
    final canvas = CanvasClient('synthetic-token');
    try {
      // An intentionally invalid token must produce a readable 401, not Failed to fetch.
      await expectLater(
        canvas.object('/api/v1/users/self/profile'),
        throwsA(
          isA<LmsException>().having(
            (e) => e.message,
            'message',
            contains('접근 권한'),
          ),
        ),
      );
    } finally {
      canvas.close();
    }
  }, skip: !kIsWeb);
}
