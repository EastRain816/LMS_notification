import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lms_notification/main.dart';
import 'package:lms_notification/models/activity.dart';
import 'package:lms_notification/services/canvas_client.dart';
import 'package:lms_notification/services/deadline_analyzer.dart';
import 'package:lms_notification/services/lms_sync.dart';
import 'package:lms_notification/services/local_session.dart';
import 'package:lms_notification/state/demo_store.dart';

http.Response jsonResponse(
  Object data, {
  int status = 200,
  Map<String, String> headers = const {},
}) => http.Response(
  jsonEncode(data),
  status,
  headers: {'content-type': 'application/json; charset=utf-8', ...headers},
);

class Fixture {
  int analyses = 0;
  int assignmentFetches = 0;
  bool failAssignments = false;
  bool failAnalysis = false;
  bool failEnrollments = false;
  bool emptyEnrollments = false;
  bool changedBody = false;
  String officialDue = '2026-10-25T09:00:00Z';
  final requested = <Uri>[];
  CanvasClient canvas(String token) => CanvasClient(
    token,
    client: MockClient((request) async {
      expect(request.headers['Authorization'], 'Bearer $token');
      expect(request.followRedirects, isFalse);
      requested.add(request.url);
      final path = request.url.path;
      if (path == '/api/v1/users/self/profile') {
        return jsonResponse({'id': token == 'token-two' ? 2 : 1});
      }
      if (path == '/api/v1/users/self/enrollments') {
        if (emptyEnrollments) return jsonResponse([]);
        if (failEnrollments) return jsonResponse({}, status: 401);
        expect(request.url.queryParameters['type[]'], 'StudentEnrollment');
        expect(request.url.queryParameters['state[]'], 'current_and_invited');
        if (request.url.queryParameters['page'] == '2') {
          return jsonResponse([
            {
              'course_id': 7,
              'type': 'StudentEnrollment',
              'enrollment_state': 'active',
            },
            {
              'course_id': 8,
              'type': 'StudentEnrollment',
              'enrollment_state': 'active',
            },
            {
              'course_id': 9,
              'type': 'StudentEnrollment',
              'enrollment_state': 'invited',
            },
          ]);
        }
        return jsonResponse(
          [
            {
              'course_id': 7,
              'type': 'StudentEnrollment',
              'enrollment_state': 'active',
            },
          ],
          headers: {
            'link': '<https://lms.handong.edu/api/v1/users/self/enrollments?type%5B%5D=StudentEnrollment&state%5B%5D=current_and_invited&page=2>; rel="next"',
          },
        );
      }
      if (path == '/api/v1/courses/8') {
        return jsonResponse({
          'id': 8,
          'term': {
            'start_at': '2026-03-01T00:00:00Z',
            'end_at': '2026-08-31T00:00:00Z',
          },
        });
      }
      if (path == '/api/v1/courses/7') {
        return jsonResponse({
          'id': 7,
          'name': '테스트 과목',
          'course_code': 'TEST',
          'term': {
            'start_at': '2026-09-01T00:00:00+09:00',
            'end_at': '2027-03-01T00:00:00+09:00',
          },
        });
      }
      if (path == '/api/v1/courses/7/assignments') {
        assignmentFetches++;
        if (failAssignments) return jsonResponse({}, status: 403);
        return jsonResponse([
          {
            'id': 11,
            'name': '공식 과제',
            'description': '10월 24일까지 제출 (본문보다 공식 기한 우선)',
            'due_at': officialDue,
            'created_at': '2026-10-20T00:00:00Z',
          },
          {
            'id': 12,
            'name': '기한 없는 참고자료',
            'description': '<p>읽을거리</p>',
            'due_at': null,
          },
        ]);
      }
      if (path == '/api/v1/courses/7/assignments/11' && failAssignments) {
        return jsonResponse({}, status: 403);
      }
      if (path == '/api/v1/announcements') {
        expect(
          request.url.queryParameters['start_date'],
          '2026-08-31T15:00:00.000Z',
        );
        expect(
          request.url.queryParameters['end_date'],
          '2027-02-28T15:00:00.000Z',
        );
        return jsonResponse([
          {
            'id': 21,
            'title': '발표 안내',
            'message': changedBody
                ? '발표 준비는 10월 27일까지 완료하세요.'
                : '<p>발표 준비는 10월 26일까지 완료하세요.</p>',
            'posted_at': '2026-10-20T00:00:00Z',
          },
          {
            'id': 22,
            'title': '참고 공지',
            'message': '성실하게 공부하세요.',
            'posted_at': '2026-10-20T00:00:00Z',
          },
        ]);
      }
      if (path == '/api/v1/courses/7/modules') {
        return jsonResponse([
          {'id': 31, 'name': '8주차', 'items_count': 3},
        ]);
      }
      if (path == '/api/v1/courses/7/modules/31/items') {
        return jsonResponse([
          {'id': 41, 'type': 'Assignment', 'content_id': 11},
          {'id': 42, 'type': 'Page', 'page_url': 'week-8'},
          {
            'id': 43,
            'type': 'ExternalTool',
            'title': '영상',
            'html_url': 'https://lms.handong.edu/courses/7/modules/items/43',
          },
        ]);
      }
      if (path == '/api/v1/courses/7/pages/week-8') {
        return jsonResponse({
          'page_id': 51,
          'title': '실습',
          'body': '<p>실습 보고서는 10월 28일 오후 6시까지 제출하세요.</p><p>예제도 10월 29일까지 제출하세요.</p>',
          'created_at': '2026-10-20T00:00:00Z',
        });
      }
      fail('Unexpected LMS request: $path');
    }),
  );

  DeadlineAnalyzer analyzer() => DeadlineAnalyzer(
    baseUrl: 'https://analysis.example',
    client: MockClient((request) async {
      analyses++;
      expect(request.headers.containsKey('Authorization'), isFalse);
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body.containsKey('token'), isFalse);
      expect(body['activity_id'], isNot('assignment:7:11'));
      if (failAnalysis) return jsonResponse({}, status: 502);
      final content = body['body_html'] as String;
      final page = body['activity_id'] == 'page:7:51';
      return jsonResponse({
        'activity_id': body['activity_id'],
        'analysis_status': 'completed',
        'events': [
          {
            'title': page ? '실습 보고서 제출' : '발표 준비',
            'due_at': page ? '2026-10-28T18:00:00+09:00' : null,
            'due_date': page
                ? '2026-10-28'
                : changedBody
                ? '2026-10-27'
                : '2026-10-26',
            'timezone': 'Asia/Seoul',
            'time_precision': page ? 'minute' : 'date',
            'source': 'ai',
            'evidence': page
                ? '실습 보고서는 10월 28일 오후 6시까지 제출하세요.'
                : content.trim(),
          },
          if (page)
            {
              'title': '예제 제출',
              'due_at': null,
              'due_date': '2026-10-29',
              'timezone': 'Asia/Seoul',
              'time_precision': 'date',
              'source': 'ai',
              'evidence': '예제도 10월 29일까지 제출하세요.',
            },
        ],
      });
    }),
  );
}

class MemorySession implements SessionPersistence {
  Map<String, String>? session;
  final caches = <String, Map<String, dynamic>>{};
  @override
  Future<void> clear(String? id) async {
    session = null;
    caches.remove(id);
  }

  @override
  Future<Map<String, dynamic>?> readCache(String id) async => caches[id];
  @override
  Future<Map<String, String>?> readSession() async => session;
  @override
  Future<void> saveCache(String id, Map<String, dynamic> data) async {
    caches[id] = jsonDecode(jsonEncode(data)) as Map<String, dynamic>;
  }

  @override
  Future<void> saveSession(String token, String id) async {
    session = {'token': token, 'userId': id};
  }
}

void main() {
  test('Live sync follows pagination, filters terms, bypasses AI for official dates and deduplicates module assignments', () async {
    final fixture = Fixture();
    final result = await LmsSyncService(
      canvas: fixture.canvas('token'),
      analyzer: fixture.analyzer(),
      now: DateTime.utc(2026, 10, 20),
    ).fetch();
    expect(result.courses.map((c) => c.id), ['7']);
    expect(result.activities.length, 4);
    expect(
      result.activities.where((a) => a.source == DeadlineSource.lms).length,
      1,
    );
    expect(
      result.activities.singleWhere((a) => a.id == 'assignment:7:11').dueAt,
      DateTime(2026, 10, 25, 18),
    );
    expect(result.activities.where((a) => a.dateOnly).length, 2);
    expect(fixture.analyses, 2);
    expect(fixture.assignmentFetches, 1);
    expect(
      fixture.requested.any((u) => u.path.endsWith('/assignments/11')),
      isFalse,
    );
    expect(
      fixture.requested.any((u) => u.path == '/api/v1/courses/9'),
      isFalse,
    );
    await LmsSyncService(
      canvas: fixture.canvas('token'),
      analyzer: fixture.analyzer(),
      now: DateTime.utc(2026, 10, 20),
    ).fetch(memo: result.memo);
    expect(fixture.analyses, 2); // Unchanged content is not billed again.
  });

  test('Store preserves edits/completion through refresh, app restore and analysis failure', () async {
    final fixture = Fixture();
    final persistence = MemorySession();
    final store = DemoStore.live(
      persistence: persistence,
      analyzer: fixture.analyzer(),
      canvasFactory: fixture.canvas,
    );
    await store.connect('token');
    final official = store.activities.singleWhere(
      (a) => a.id == 'assignment:7:11',
    );
    final notice = store.activities.singleWhere(
      (a) => a.sourceId == 'announcement:7:21',
    );
    store.toggleCompleted(official);
    store.updateDeadline(official, DateTime(2026, 10, 30, 9));
    store.setActivityReminderMinutes(official, 60);
    fixture.officialDue = '2026-10-27T09:00:00Z';
    fixture.changedBody = true;
    fixture.failAnalysis = true;
    await store.synchronize();
    final refreshed = store.activities.singleWhere((a) => a.id == official.id);
    expect(refreshed.completed, isTrue);
    expect(refreshed.deadlineEdited, isTrue);
    expect(refreshed.dueAt, DateTime(2026, 10, 30, 9));
    expect(refreshed.reminderMinutes, 60);
    expect(store.activities.any((a) => a.id == notice.id), isTrue);
    expect(store.syncMessage, contains('분석'));
    final restored = DemoStore.live(
      persistence: persistence,
      analyzer: fixture.analyzer(),
      canvasFactory: fixture.canvas,
    );
    expect(await restored.restore(), isTrue);
    expect(
      restored.activities.singleWhere((a) => a.id == official.id).completed,
      isTrue,
    );
    expect(
      restored.activities.singleWhere((a) => a.id == official.id).dueAt,
      DateTime(2026, 10, 30, 9),
    );
    await restored.logout();
    expect(persistence.session, isNull);
    expect(persistence.caches.containsKey('1'), isFalse);
    store.dispose();
    restored.dispose();
  });

  test('Account changes isolate user state; failed refresh does not delete tasks or credentials', () async {
    final fixture = Fixture();
    final persistence = MemorySession();
    final store = DemoStore.live(
      persistence: persistence,
      analyzer: fixture.analyzer(),
      canvasFactory: fixture.canvas,
    );
    await store.connect('token');
    store.toggleCompleted(store.activities.first);
    await store.connect('token-two');
    expect(store.userId, '2');
    expect(store.activities.every((a) => !a.completed), isTrue);
    fixture.failEnrollments = true;
    final count = store.activities.length;
    await store.synchronize();
    expect(store.activities.length, count);
    expect(persistence.session?['token'], 'token-two');
    expect(store.syncMessage, contains('접근'));
    store.dispose();
  });

  test('Missing analysis server still registers official tasks and reports incomplete analysis', () async {
    final fixture = Fixture();
    final result = await LmsSyncService(
      canvas: fixture.canvas('token'),
      analyzer: DeadlineAnalyzer(baseUrl: ''),
      now: DateTime.utc(2026, 10, 20),
    ).fetch();
    expect(result.activities.length, 1);
    expect(result.activities.single.source, DeadlineSource.lms);
    expect(result.failedSources, contains('announcement:7:21'));
    expect(result.warnings, isNotEmpty);
  });

  test('Partial LMS failure retains previous tasks', () async {
    final fixture = Fixture();
    final store = DemoStore.live(
      persistence: MemorySession(),
      analyzer: fixture.analyzer(),
      canvasFactory: fixture.canvas,
    );
    await store.connect('token');
    fixture.failAssignments = true;
    // Module assignment fallback also fails, so its scope must remain incomplete.
    await store.synchronize();
    expect(store.activities.any((a) => a.id == 'assignment:7:11'), isTrue);
    expect(store.syncMessage, isNotNull);
    store.dispose();
  });

  test(
    'Credentials cannot follow redirects or cross-origin next links',
    () async {
      var calls = 0;
      final canvas = CanvasClient(
        'private-token',
        client: MockClient((request) async {
          calls++;
          return jsonResponse(
            [],
            headers: {'link': '<https://evil.example/steal>; rel="next"'},
          );
        }),
      );
      await expectLater(
        canvas.list('/api/v1/users/self/enrollments'),
        throwsA(isA<LmsException>()),
      );
      expect(calls, 1);
      final redirect = CanvasClient(
        'private-token',
        client: MockClient(
          (request) async => http.Response(
            '',
            302,
            headers: {'location': 'https://evil.example'},
          ),
        ),
      );
      await expectLater(
        redirect.object('/api/v1/users/self/profile'),
        throwsA(isA<LmsException>()),
      );
    },
  );

  test(
    'No dates are inferred from unlock/lock dates and non-deadline contents',
    () {
      expect(mayContainDeadline('자료입니다.'), isFalse);
      expect(mayContainDeadline('제출해주세요.'), isFalse);
      expect(mayContainDeadline('10월 25일 강의 공개'), isFalse);
      expect(mayContainDeadline('내일까지 제출해주세요.'), isTrue);
      expect(plainText('<style>x</style><p>본문</p><script>비밀</script>'), '본문');
      expect(lmsDate('2026-10-25T10:00:00'), isNull);
      expect(lmsDate('2026-02-30T10:00:00Z'), isNull);
      expect(lmsDate('2026-10-25T25:00:00Z'), isNull);
      expect(lmsDate('2026-10-25T10:00:00+09:99'), isNull);
    },
  );

  test('Confirmed inactive enrollments remove old semester tasks', () async {
    final fixture = Fixture();
    final store = DemoStore.live(
      persistence: MemorySession(),
      analyzer: fixture.analyzer(),
      canvasFactory: fixture.canvas,
    );
    await store.connect('token');
    store.toggleCompleted(store.activities.first);
    fixture.emptyEnrollments = true;
    await store.synchronize();
    expect(store.activities, isEmpty);
    expect(store.courses, isEmpty);
    store.dispose();
  });

  test('Official and AI deadline transitions preserve local changes without duplicates', () async {
    String? official;
    var calls = 0;
    final store = DemoStore.live(
      persistence: MemorySession(),
      canvasFactory: (token) => CanvasClient(
        token,
        client: MockClient((request) async {
          final path = request.url.path;
          if (path.endsWith('/profile')) return jsonResponse({'id': 1});
          if (path.endsWith('/enrollments')) {
            return jsonResponse([
              {
                'course_id': 7,
                'type': 'StudentEnrollment',
                'enrollment_state': 'active',
              },
            ]);
          }
          if (path == '/api/v1/courses/7') {
            return jsonResponse({'id': 7, 'name': '과목'});
          }
          if (path.endsWith('/assignments')) {
            return jsonResponse([
              {
                'id': 99,
                'name': '보고서',
                'description': '보고서는 10월 25일까지 제출하세요.',
                'created_at': '2026-10-20T00:00:00Z',
                'due_at': official,
              },
            ]);
          }
          return jsonResponse([]);
        }),
      ),
      analyzer: DeadlineAnalyzer(
        baseUrl: 'https://analysis.example',
        client: MockClient((request) async {
          calls++;
          return jsonResponse({
            'activity_id': 'assignment:7:99',
            'analysis_status': 'completed',
            'events': [
              {
                'title': '보고서 제출',
                'due_at': null,
                'due_date': '2026-10-25',
                'timezone': 'Asia/Seoul',
                'time_precision': 'date',
                'source': 'ai',
                'evidence': '보고서는 10월 25일까지 제출하세요.',
              },
            ],
          });
        }),
      ),
    );
    await store.connect('token');
    expect(store.activities.single.source, DeadlineSource.ai);
    store.toggleCompleted(store.activities.single);
    store.updateDeadline(store.activities.single, DateTime(2026, 10, 31, 12));
    official = '2026-10-26T09:00:00Z';
    await store.synchronize();
    expect(store.activities.single.source, DeadlineSource.lms);
    expect(store.activities.single.completed, isTrue);
    expect(store.activities.single.dueAt, DateTime(2026, 10, 31, 12));
    expect(calls, 1);
    official = null;
    await store.synchronize();
    expect(store.activities.single.source, DeadlineSource.ai);
    expect(store.activities.single.completed, isTrue);
    expect(store.activities.single.dueAt, DateTime(2026, 10, 31, 12));
    expect(calls, 1);
    store.dispose();
  });

  testWidgets(
    'A valid token loads actual synchronized tasks into the home UI',
    (tester) async {
      final fixture = Fixture();
      await tester.pumpWidget(
        MyApp(
          createStore: () => DemoStore.live(
            persistence: MemorySession(),
            analyzer: fixture.analyzer(),
            canvasFactory: fixture.canvas,
            clock: () => DateTime(2026, 10, 20, 10),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('LMS로 시작하기'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('lms-token-input')), 'token');
      await tester.ensureVisible(find.byKey(const Key('confirm-token')));
      await tester.tap(find.byKey(const Key('confirm-token')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('home-title')), findsOneWidget);
      expect(find.text('4개'), findsOneWidget);
      expect(find.text('공식 과제'), findsOneWidget);
      expect(find.text('기한 없는 참고자료'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Default app uses live connection and rejects an empty token', (
    tester,
  ) async {
    await tester.pumpWidget(
      MyApp(createStore: () => DemoStore.live(persistence: MemorySession())),
    );
    await tester.pumpAndSettle();
    expect(find.text('LMS로 시작하기'), findsOneWidget);
    await tester.tap(find.text('LMS로 시작하기'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('confirm-token')));
    await tester.tap(find.byKey(const Key('confirm-token')));
    await tester.pumpAndSettle();
    expect(find.text('LMS 액세스 토큰을 입력해주세요.'), findsOneWidget);
    expect(find.byKey(const Key('home-title')), findsNothing);
  });
}
