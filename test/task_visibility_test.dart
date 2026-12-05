import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lms_notification/models/activity.dart';
import 'package:lms_notification/state/demo_store.dart';
import 'package:lms_notification/services/lms_sync.dart';
import 'package:lms_notification/ui/shell.dart';
import 'package:lms_notification/ui/design.dart';

const course = Course('1', '테스트 과목', 'T1', 0xFF7762D8);
Activity task(
  String id,
  DateTime? due, {
  LmsStatus status = LmsStatus.unknown,
  bool done = false,
  bool dateOnly = false,
}) => Activity(
  id: id,
  course: course,
  title: id,
  type: ActivityType.assignment,
  body: '',
  postedAt: DateTime(2026, 10, 20),
  dueAt: due,
  lmsStatus: status,
  completed: done,
  dateOnly: dateOnly,
);

void main() {
  test('Remaining count excludes overdue and all completed tasks, but includes today without a known time', () {
    final now = DateTime(2026, 10, 20, 15);
    final store = DemoStore(now: now);
    store.activities = [
      task('기한 지남', now.subtract(const Duration(seconds: 1))),
      task('바로 지금 마감', now),
      task('내일 마감', DateTime(2026, 10, 21)),
      task('오늘 날짜만 있음', DateTime(2026, 10, 20), dateOnly: true),
      task('어제 날짜만 있음', DateTime(2026, 10, 19), dateOnly: true),
      task('기한 없음', null),
      task('앱 완료', DateTime(2026, 10, 21), done: true),
      for (final status in [
        LmsStatus.submitted,
        LmsStatus.completed,
        LmsStatus.graded,
      ])
        task(status.name, DateTime(2026, 10, 21), status: status),
    ];
    expect(store.pendingCount, 3);
    store.dispose();
  });

  test('Completion reads only current user submission and explicit module completion signals', () {
    expect(
      readLmsStatus({
        'submission': {'workflow_state': 'graded', 'score': 0},
      }),
      LmsStatus.graded,
    );
    expect(
      readLmsStatus({
        'submission': {'workflow_state': 'submitted'},
      }),
      LmsStatus.submitted,
    );
    expect(
      readLmsStatus({
        'submission': {'workflow_state': 'pending_review'},
      }),
      LmsStatus.submitted,
    );
    expect(
      readLmsStatus({
        'submission': {'workflow_state': 'graded', 'redo_request': true},
      }),
      LmsStatus.incomplete,
    );
    expect(
      readLmsStatus({
        'submission': {'workflow_state': 'unsubmitted', 'excused': true},
      }),
      LmsStatus.completed,
    );
    expect(
      readLmsStatus({
        'has_submitted_submissions': true,
        'needs_grading_count': 0,
      }),
      LmsStatus.unknown,
    );
    expect(readLmsStatus({'read_state': 'read'}), LmsStatus.unknown);
    expect(
      readLmsStatus({
        'completion_requirement': {'type': 'must_view', 'completed': true},
      }),
      LmsStatus.completed,
    );
    expect(
      readLmsStatus({
        'completion_requirement': {'type': 'must_view'},
      }),
      LmsStatus.unknown,
    );
    expect(
      readLmsStatus({
        'submission': {'workflow_state': 'unsubmitted'},
      }),
      LmsStatus.incomplete,
    );
  });

  test('LMS state is persisted separately and cannot be undone by the app completion button', () {
    final activity = task(
      '채점 완료',
      DateTime(2026, 10, 21),
      status: LmsStatus.graded,
    );
    final restored = Activity.fromJson(activity.toJson());
    expect(restored.lmsStatus, LmsStatus.graded);
    expect(restored.completed, isFalse);
    expect(restored.isCompleted, isTrue);
    final store = DemoStore();
    store.toggleCompleted(restored);
    expect(restored.completed, isFalse);
    store.dispose();
  });

  testWidgets(
    'LMS completed and graded tasks are calendar-only regardless of the app completion filter',
    (tester) async {
      tester.view.physicalSize = const Size(430, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = DemoStore(now: DateTime(2026, 10, 20, 10));
      store.activities = [
        task('진행할 과제', DateTime(2026, 10, 20, 18)),
        task(
          'LMS 제출된 과제',
          DateTime(2026, 10, 20, 18),
          status: LmsStatus.submitted,
        ),
        task(
          'LMS 채점된 과제',
          DateTime(2026, 10, 20, 18),
          status: LmsStatus.graded,
        ),
        task(
          'LMS 완료된 주차학습',
          DateTime(2026, 10, 20, 18),
          status: LmsStatus.completed,
        ),
      ];
      store.setShowCompleted(true);
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme(),
          home: AppShell(store: store, onLogout: () {}),
        ),
      );
      expect(find.text('진행할 과제'), findsOneWidget);
      expect(find.text('LMS 제출된 과제'), findsNothing);
      expect(find.text('LMS 채점된 과제'), findsNothing);
      expect(find.text('LMS 완료된 주차학습'), findsNothing);
      expect(find.text('1개'), findsOneWidget);
      store.setShowCompleted(false);
      await tester.tap(find.byIcon(Icons.calendar_month_outlined));
      await tester.pumpAndSettle();
      for (final title in [
        '진행할 과제',
        'LMS 제출된 과제',
        'LMS 채점된 과제',
        'LMS 완료된 주차학습',
      ]) {
        await tester.scrollUntilVisible(
          find.text(title),
          150,
          scrollable: find.byType(Scrollable).last,
        );
        expect(find.text(title), findsOneWidget);
      }
      await tester.ensureVisible(find.text('LMS 채점된 과제'));
      await tester.tap(find.text('LMS 채점된 과제'));
      await tester.pumpAndSettle();
      expect(find.text('LMS 채점 완료'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('toggle-completion')))
            .onPressed,
        isNull,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      store.dispose();
    },
  );

  testWidgets(
    'Home lists upcoming tasks by due date first and folds overdue tasks at the bottom',
    (tester) async {
      tester.view.physicalSize = const Size(430, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = DemoStore(now: DateTime(2026, 10, 20, 10));
      store.activities = [
        task('지난 과제', DateTime(2026, 9, 13, 18)),
        task('다음 주 과제', DateTime(2026, 10, 28, 18)),
        task('오늘 과제', DateTime(2026, 10, 20, 18)),
        task('내일 과제', DateTime(2026, 10, 21, 9)),
        task(
          'LMS 제출한 지난 과제',
          DateTime(2026, 9, 1),
          status: LmsStatus.submitted,
        ),
      ];
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme(),
          home: AppShell(store: store, onLogout: () {}),
        ),
      );
      double top(String text) => tester.getTopLeft(find.text(text)).dy;
      expect(top('오늘 과제'), lessThan(top('내일 과제')));
      expect(top('내일 과제'), lessThan(top('다음 주 과제')));
      expect(find.text('기한 지남 1'), findsOneWidget);
      expect(top('다음 주 과제'), lessThan(top('기한 지남 1')));
      expect(find.text('지난 과제'), findsNothing);
      expect(find.text('LMS 제출한 지난 과제'), findsNothing);
      await tester.tap(find.byKey(const Key('overdue-toggle')));
      await tester.pumpAndSettle();
      expect(find.text('지난 과제'), findsOneWidget);
      expect(top('기한 지남 1'), lessThan(top('지난 과제')));
      expect(find.text('LMS 제출한 지난 과제'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      store.dispose();
    },
  );
}
