import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lms_notification/models/activity.dart';
import 'package:lms_notification/services/canvas_client.dart';
import 'package:lms_notification/services/deadline_analyzer.dart';
import 'package:lms_notification/services/lms_sync.dart';

http.Response response(Object data, {int status = 200}) => http.Response(
  jsonEncode(data),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  test('Collection analyzes announcement title/body, module pages/discussions/internal links and continues after individual failures', () async {
    final analyzed = <String>[];
    var announcementFallbacks = 0;
    final canvas = CanvasClient(
      'synthetic-token',
      client: MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('/enrollments')) {
          return response([
            {
              'course_id': 7,
              'type': 'StudentEnrollment',
              'enrollment_state': 'active',
            },
          ]);
        }
        if (path == '/api/v1/courses/7') {
          return response({'id': 7, 'name': '테스트 과목'});
        }
        if (path.endsWith('/assignments')) {
          expect(request.url.queryParameters['include[]'], 'submission');
          return response([
            for (var id = 1; id <= 3; id++)
              {
                'id': id,
                'name': '공식 과제 $id',
                'due_at': '2026-10-25T09:00:00Z',
                'submission': {
                  'workflow_state': [
                    'graded',
                    'submitted',
                    'unsubmitted',
                  ][id - 1],
                },
              },
          ]);
        }
        if (path == '/api/v1/announcements') return response([]);
        if (path == '/api/v1/courses/7/discussion_topics') {
          announcementFallbacks++;
          expect(request.url.queryParameters['only_announcements'], 'true');
          return response([
            {
              'id': 10,
              'title': '프로젝트 제출 안내',
              'message': '10/26 18:00',
              'posted_at': '2026-10-20T00:00:00Z',
              'read_state': 'read',
            },
          ]);
        }
        if (path.endsWith('/modules')) {
          return response([
            for (var id = 1; id <= 3; id++) {'id': id, 'name': '${id + 7}주차'},
          ]);
        }
        if (path.endsWith('/modules/1/items')) {
          return response([
            {'id': 40, 'type': 'Page', 'page_url': 'restricted-page'},
            {
              'id': 41,
              'type': 'Page',
              'page_url': 'good-page',
              'completion_requirement': {
                'type': 'must_view',
                'completed': true,
              },
            },
            {'id': 42, 'type': 'Discussion', 'content_id': 30},
            {
              'id': 43,
              'type': 'ExternalUrl',
              'external_url':
                  'https://lms.handong.edu/courses/7/pages/linked-page',
            },
            {'id': 44, 'type': 'Page', 'page_url': 'good-page'},
            {
              'id': 45,
              'type': 'ExternalTool',
              'title': '2026년 10월 30일까지 시청 완료',
              'html_url': 'https://lms.handong.edu/courses/7/modules/items/45',
            },
            {'id': 46, 'type': 'ExternalTool', 'title': '본문이 노출되지 않는 영상'},
            {
              'id': 47,
              'type': 'Assignment',
              'content_id': 3,
              'completion_requirement': {
                'type': 'must_view',
                'completed': true,
              },
            },
          ]);
        }
        if (path.endsWith('/modules/2/items') ||
            path.endsWith('/pages/restricted-page')) {
          return response({}, status: 403);
        }
        if (path.endsWith('/modules/3/items')) {
          return response([
            {'id': 48, 'type': 'Page', 'page_url': 'last-page'},
          ]);
        }
        if (path.endsWith('/pages/good-page')) {
          return response({
            'page_id': 20,
            'title': '실습 과제',
            'body': '10/27 18:00',
            'created_at': '2026-10-20T00:00:00Z',
          });
        }
        if (path.endsWith('/pages/linked-page')) {
          return response({
            'page_id': 21,
            'title': '보고서 제출',
            'body': '10/29 18:00',
            'created_at': '2026-10-20T00:00:00Z',
          });
        }
        if (path.endsWith('/pages/last-page')) {
          return response({
            'page_id': 22,
            'title': '보고서 제출',
            'body': '10/31 18:00',
            'created_at': '2026-10-20T00:00:00Z',
          });
        }
        if (path.endsWith('/discussion_topics/30')) {
          return response({
            'id': 30,
            'title': '토론',
            'message': '10월 28일까지 보고서를 제출하세요.',
            'posted_at': '2026-10-20T00:00:00Z',
          });
        }
        fail('Unexpected path: $path');
      }),
    );
    final analyzer = DeadlineAnalyzer(
      baseUrl: 'https://analysis.example',
      client: MockClient((request) async {
        final data = jsonDecode(request.body) as Map<String, dynamic>;
        final id = data['activity_id'] as String;
        analyzed.add(id);
        final day = {
          'announcement:7:10': '26',
          'page:7:20': '27',
          'discussion:7:30': '28',
          'page:7:21': '29',
          'module_item:7:45': '30',
          'page:7:22': '31',
        }[id];
        expect(day, isNotNull);
        if (id == 'module_item:7:45') expect(data['posted_at'], isNull);
        return response({
          'activity_id': id,
          'analysis_status': 'completed',
          'events': [
            {
              'title': data['title'],
              'due_at': null,
              'due_date': '2026-10-$day',
              'time_precision': 'date',
              'timezone': 'Asia/Seoul',
              'source': 'ai',
              'evidence': data['body_html'],
            },
          ],
        });
      }),
    );
    final result = await LmsSyncService(
      canvas: canvas,
      analyzer: analyzer,
      now: DateTime.utc(2026, 10, 20),
    ).fetch();
    expect(announcementFallbacks, 1);
    expect(result.activities.length, 9);
    expect(analyzed.length, 6);
    expect(analyzed.toSet().length, 6);
    expect(
      result.activities.singleWhere((a) => a.id == 'assignment:7:1').lmsStatus,
      LmsStatus.graded,
    );
    expect(
      result.activities.singleWhere((a) => a.id == 'assignment:7:2').lmsStatus,
      LmsStatus.submitted,
    );
    // Merely viewing a module must not complete the underlying unsubmitted assignment.
    expect(
      result.activities.singleWhere((a) => a.id == 'assignment:7:3').lmsStatus,
      LmsStatus.incomplete,
    );
    expect(
      result.activities.singleWhere((a) => a.sourceId == 'page:7:20').lmsStatus,
      LmsStatus.completed,
    );
    expect(
      result.activities
          .singleWhere((a) => a.sourceId == 'announcement:7:10')
          .lmsStatus,
      LmsStatus.unknown,
    );
    expect(result.scopes, isNot(contains('module:7')));
    expect(result.warnings.any((w) => w.contains('본문·기한')), isTrue);
    canvas.close();
    analyzer.close();
  });

  test('Empty Canvas modules fall back to published page bodies for weekly content', () async {
    var calls = 0;
    final canvas = CanvasClient(
      'synthetic-token',
      client: MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('/enrollments')) {
          return response([
            {
              'course_id': 7,
              'type': 'StudentEnrollment',
              'enrollment_state': 'active',
            },
          ]);
        }
        if (path == '/api/v1/courses/7') return response({'id': 7});
        if (path.endsWith('/pages')) {
          expect(request.url.queryParameters['include[]'], 'body');
          expect(request.url.queryParameters['published'], 'true');
          return response([
            {
              'page_id': 20,
              'title': '8주차 실습 과제',
              'body': '보고서는 10월 25일까지 제출하세요.',
              'created_at': '2026-10-20T00:00:00Z',
            },
          ]);
        }
        return response([]);
      }),
    );
    final analyzer = DeadlineAnalyzer(
      baseUrl: 'https://analysis.example',
      client: MockClient((request) async {
        calls++;
        final data = jsonDecode(request.body) as Map<String, dynamic>;
        return response({
          'activity_id': data['activity_id'],
          'analysis_status': 'completed',
          'events': [
            {
              'title': '실습 과제 제출',
              'due_at': null,
              'due_date': '2026-10-25',
              'time_precision': 'date',
              'timezone': 'Asia/Seoul',
              'source': 'ai',
              'evidence': '보고서는 10월 25일까지 제출하세요.',
            },
          ],
        });
      }),
    );
    final result = await LmsSyncService(
      canvas: canvas,
      analyzer: analyzer,
      now: DateTime.utc(2026, 10, 20),
    ).fetch();
    expect(result.activities.single.sourceId, 'page:7:20');
    expect(result.activities.single.source, DeadlineSource.ai);
    expect(calls, 1);
    canvas.close();
    analyzer.close();
  });

  test('A course without modules whose Pages menu is disabled (404) syncs without warnings', () async {
    final canvas = CanvasClient(
      'synthetic-token',
      client: MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('/enrollments')) {
          return response([
            {
              'course_id': 7,
              'type': 'StudentEnrollment',
              'enrollment_state': 'active',
            },
          ]);
        }
        if (path == '/api/v1/courses/7') return response({'id': 7});
        if (path.endsWith('/pages')) {
          return response({
            'errors': [
              {'message': 'The specified resource does not exist.'},
            ],
          }, status: 404);
        }
        return response([]);
      }),
    );
    final analyzer = DeadlineAnalyzer(
      baseUrl: 'https://analysis.example',
      client: MockClient((request) async => response({}, status: 500)),
    );
    final result = await LmsSyncService(
      canvas: canvas,
      analyzer: analyzer,
      now: DateTime.utc(2026, 10, 20),
    ).fetch();
    expect(result.warnings, isEmpty);
    expect(result.scopes, contains('module:7'));
    canvas.close();
    analyzer.close();
  });

  test('Missing model key is reported once and failed analysis is never cached as an empty result', () async {
    var calls = 0;
    final canvas = CanvasClient(
      'synthetic-token',
      client: MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('/enrollments')) {
          return response([
            {
              'course_id': 7,
              'type': 'StudentEnrollment',
              'enrollment_state': 'active',
            },
          ]);
        }
        if (path == '/api/v1/courses/7') return response({'id': 7});
        if (path.endsWith('/assignments')) {
          return response([
            {'id': 1, 'name': '공식 과제', 'due_at': '2026-10-25T09:00:00Z'},
          ]);
        }
        if (path == '/api/v1/announcements') {
          return response([
            for (var id = 1; id <= 3; id++)
              {
                'id': id,
                'title': '보고서 제출',
                'message': '10/25 18:00',
                'posted_at': '2026-10-20T00:00:00Z',
              },
          ]);
        }
        return response([]);
      }),
    );
    final analyzer = DeadlineAnalyzer(
      baseUrl: 'https://analysis.example',
      client: MockClient((request) async {
        calls++;
        return response({}, status: 503);
      }),
    );
    final result = await LmsSyncService(
      canvas: canvas,
      analyzer: analyzer,
      now: DateTime.utc(2026, 10, 20),
    ).fetch();
    expect(result.activities.single.source, DeadlineSource.lms);
    expect(result.failedSources.length, 3);
    expect(result.memo, isEmpty);
    expect(result.warnings.where((w) => w.contains('OpenAI API 키')).length, 1);
    expect(calls, 1);
    canvas.close();
    analyzer.close();
  });
}
