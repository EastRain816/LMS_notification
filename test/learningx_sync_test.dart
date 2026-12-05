import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lms_notification/models/activity.dart';
import 'package:lms_notification/services/canvas_client.dart';
import 'package:lms_notification/services/deadline_analyzer.dart';
import 'package:lms_notification/services/lms_sync.dart';
import 'package:lms_notification/state/demo_store.dart';

import 'lms_sync_test.dart' show MemorySession;

http.Response jsonResponse(Object data, {int status = 200}) => http.Response(
  jsonEncode(data),
  status,
  headers: {'content-type': 'application/json'},
);

class WeeklyFixture {
  int weeklyRequests = 0;
  bool completed = false;
  bool failAll = false;
  bool failFirst = false;
  bool noDeadline = false;
  bool unknownStatus = false;

  CanvasClient canvas(String token) => CanvasClient(
    token,
    learningxBaseUrl: 'https://backend.example',
    client: MockClient((request) async {
      final path = request.url.path;
      if (path == '/api/v1/lms/courses/7/weekly-items') {
        weeklyRequests++;
        expect(request.url.host, 'backend.example');
        expect(request.headers['Authorization'], 'Bearer $token');
        expect(request.followRedirects, isFalse);
        expect(request.url.toString(), isNot(contains(token)));
        if (failAll) return jsonResponse({}, status: 502);
        return jsonResponse({
          'course_id': 7,
          'items': [
            for (final id in [1, 2])
              if (!(failFirst && id == 1))
                {
                  'module_item_id': id,
                  'module_id': 8,
                  'attendance_item_id': 100 + id,
                  'title': '영상 $id',
                  'description': '',
                  'due_at': noDeadline ? null : '2099-10-29T14:59:59Z',
                  'created_at': '2099-10-22T00:00:00Z',
                  'completed': unknownStatus
                      ? null
                      : (id == 1 ? completed : true),
                  'week': 8,
                },
          ],
          'failed_item_ids': failFirst ? [1] : [],
          'failed_module_ids': [],
        });
      }
      expect(request.url.host, 'lms.handong.edu');
      if (path.endsWith('/profile')) return jsonResponse({'id': 10});
      if (path.endsWith('/enrollments')) {
        return jsonResponse([
          {
            'course_id': 7,
            'type': 'StudentEnrollment',
            'enrollment_state': 'active',
          },
        ]);
      }
      if (path == '/api/v1/courses/7')
        return jsonResponse({'id': 7, 'name': '과목'});
      if (path.endsWith('/modules'))
        return jsonResponse([
          {'id': 8, 'name': '8주차'},
        ]);
      if (path.endsWith('/modules/8/items')) {
        return jsonResponse([
          for (final id in [1, 2])
            {
              'id': id,
              'type': 'ExternalTool',
              'title': '교수님 제목 10월 30일까지 시청 완료',
              'content_id': 45,
              'external_url':
                  'https://lms.handong.edu/learningx/lti/lecture_attendance/items/view/${100 + id}',
              'html_url': 'https://lms.handong.edu/courses/7/modules/items/$id',
              // Opening a video page is not completion of the video itself.
              'completion_requirement': {
                'type': 'must_view',
                'completed': true,
              },
            },
        ]);
      }
      return jsonResponse([]);
    }),
  );

  DeadlineAnalyzer analyzer() => DeadlineAnalyzer(
    client: MockClient(
      (_) async => throw StateError('Official weekly dates must never call AI'),
    ),
  );
}

void main() {
  test('Weekly structured due_at bypasses AI; completion overrides Canvas must_view', () async {
    final fixture = WeeklyFixture();
    final result = await LmsSyncService(
      canvas: fixture.canvas('synthetic-token'),
      analyzer: fixture.analyzer(),
      now: DateTime.utc(2099, 10, 23),
    ).fetch();
    expect(fixture.weeklyRequests, 1);
    expect(result.warnings, isEmpty);
    expect(result.activities.length, 2);
    final video = result.activities.first;
    expect(video.source, DeadlineSource.lms);
    expect(video.sourceId, 'module_item:7:1');
    expect(video.originScope, 'module:7');
    expect(video.dueAt, DateTime(2099, 10, 29, 23, 59, 59));
    expect(video.week, 8);
    expect(video.lmsStatus, LmsStatus.incomplete);
    expect(
      video.videoUrl.toString(),
      'https://lms.handong.edu/courses/7/modules/items/1',
    );
    expect(result.activities.last.lmsCompleted, isTrue);
  });

  test('Re-sync updates completion without duplication; failures retain local tasks and edits', () async {
    final fixture = WeeklyFixture();
    final store = DemoStore.live(
      canvasFactory: fixture.canvas,
      persistence: MemorySession(),
      analyzer: fixture.analyzer(),
    );
    await store.connect('synthetic-token');
    expect(store.activities.length, 2);
    expect(store.pendingCount, 1);
    final video = store.activities.firstWhere(
      (x) => x.sourceId == 'module_item:7:1',
    );
    store.updateDeadline(video, DateTime(2099, 11, 1));
    fixture.completed = true;
    await store.synchronize();
    expect(store.activities.length, 2);
    expect(store.activities.every((x) => x.lmsCompleted), isTrue);
    expect(store.pendingCount, 0);
    expect(
      store.activities.firstWhere((x) => x.id == video.id).dueAt,
      DateTime(2099, 11, 1),
    );
    fixture.completed = false;
    await store.synchronize();
    expect(store.pendingCount, 1);
    fixture.failAll = true;
    await store.synchronize();
    expect(store.activities.length, 2);
    expect(store.syncMessage, contains('기존 일정은 유지'));
    expect(fixture.weeklyRequests, 4);
    store.dispose();
  });

  test(
    'One failed weekly item does not remove it or stop successful siblings',
    () async {
      final fixture = WeeklyFixture()..failFirst = true;
      final result = await LmsSyncService(
        canvas: fixture.canvas('synthetic-token'),
        analyzer: fixture.analyzer(),
      ).fetch();
      expect(result.activities.single.sourceId, 'module_item:7:2');
      expect(result.failedSources, contains('module_item:7:1'));
      expect(result.scopes, contains('module:7'));
      expect(result.warnings, isNotEmpty);
    },
  );

  test('Missing LearningX deadline produces no task and unknown completion stays unknown', () async {
    final fixture = WeeklyFixture()..noDeadline = true;
    var result = await LmsSyncService(
      canvas: fixture.canvas('synthetic-token'),
      analyzer: fixture.analyzer(),
    ).fetch();
    expect(result.activities, isEmpty);
    fixture.noDeadline = false;
    fixture.unknownStatus = true;
    result = await LmsSyncService(
      canvas: fixture.canvas('synthetic-token'),
      analyzer: fixture.analyzer(),
    ).fetch();
    expect(
      result.activities.every((x) => x.lmsStatus == LmsStatus.unknown),
      isTrue,
    );
  });

  test('LearningX failures are explicit and unsupported server URLs never get tokens', () async {
    var calls = 0;
    final canvas = CanvasClient(
      'synthetic-token',
      learningxBaseUrl: 'http://evil.example',
      client: MockClient((_) async {
        calls++;
        return jsonResponse({});
      }),
    );
    await expectLater(canvas.weeklyItems('7'), throwsA(isA<LmsException>()));
    expect(calls, 0);
  });
}
