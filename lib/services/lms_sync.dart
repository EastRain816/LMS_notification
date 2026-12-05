import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../models/activity.dart';
import 'canvas_client.dart';
import 'deadline_analyzer.dart';

DateTime? lmsDate(dynamic value) {
  if (value is! String || value.isEmpty) return null;
  // Canvas dates must include their offset; never silently use the device zone.
  final match = RegExp(
    r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.\d+)?(Z|[+-]\d{2}:\d{2})$',
  ).firstMatch(value);
  if (match == null) return null;
  final parts = [for (var i = 1; i <= 6; i++) int.parse(match.group(i)!)];
  if (parts[1] < 1 ||
      parts[1] > 12 ||
      parts[2] < 1 ||
      parts[2] > DateTime.utc(parts[0], parts[1] + 1, 0).day ||
      parts[3] > 23 ||
      parts[4] > 59 ||
      parts[5] > 59) {
    return null;
  }
  final offset = match.group(7)!;
  if (offset != 'Z' &&
      (int.parse(offset.substring(1, 3)) > 14 ||
          int.parse(offset.substring(4, 6)) > 59)) {
    return null;
  }
  return DateTime.tryParse(value)?.toUtc();
}

// The school and analysis use Asia/Seoul even when the device is in another zone.
DateTime seoulDate(DateTime value) {
  final kst = value.toUtc().add(const Duration(hours: 9));
  return DateTime(
    kst.year,
    kst.month,
    kst.day,
    kst.hour,
    kst.minute,
    kst.second,
  );
}

DateTime seoulNow() => seoulDate(DateTime.now());

bool isLearningXItem(Map<String, dynamic> item) {
  for (final value in [item['external_url'], item['url']]) {
    if (value is! String) continue;
    final uri = Uri.tryParse(value);
    if (uri == null) continue;
    final external = Uri.tryParse(uri.queryParameters['url'] ?? value);
    if (external?.scheme == 'https' &&
        external?.host == CanvasClient.origin.host &&
        external?.port == 443 &&
        external!.userInfo.isEmpty &&
        RegExp(r'^/learningx/lti/lecture_attendance/items/view/[1-9]\d*$')
            .hasMatch(external.path)) {
      return true;
    }
  }
  return false;
}

LmsStatus readLmsStatus(Map<String, dynamic> item) {
  final submission = item['submission'];
  if (submission is Map) {
    if (submission['redo_request'] == true) return LmsStatus.incomplete;
    if (submission['workflow_state'] == 'graded' ||
        submission['graded_at'] != null) {
      return LmsStatus.graded;
    }
    if (const [
          'submitted',
          'pending_review',
        ].contains(submission['workflow_state']) ||
        submission['submitted_at'] != null) {
      return LmsStatus.submitted;
    }
    if (submission['excused'] == true) return LmsStatus.completed;
    if (submission['workflow_state'] == 'unsubmitted') {
      return LmsStatus.incomplete;
    }
  } else if (item.containsKey('submission') && submission == null) {
    return LmsStatus.incomplete;
  }
  if (item['completed'] is bool) {
    return item['completed'] == true
        ? LmsStatus.completed
        : LmsStatus.incomplete;
  }
  final requirement = item['completion_requirement'];
  if (requirement is Map && requirement['completed'] is bool) {
    return requirement['completed'] == true
        ? LmsStatus.completed
        : LmsStatus.incomplete;
  }
  return LmsStatus.unknown;
}

class SyncResult {
  SyncResult(
    this.courses,
    this.activities,
    this.memo,
    this.scopes,
    this.failedSources,
    this.warnings,
    this.activeCourseIds,
    this.sourceStatuses,
  );
  final List<Course> courses;
  final List<Activity> activities;
  final Map<String, dynamic> memo;
  final Set<String> scopes;
  final Set<String> failedSources;
  final Set<String> warnings;
  final Set<String> activeCourseIds;
  final Map<String, LmsStatus> sourceStatuses;
}

class LmsSyncService {
  LmsSyncService({required this.canvas, required this.analyzer, DateTime? now})
    : now = now ?? DateTime.now();
  final CanvasClient canvas;
  final DeadlineAnalyzer analyzer;
  final DateTime now;

  Future<SyncResult> fetch({Map<String, dynamic> memo = const {}}) async {
    final enrollments = await canvas.list('/api/v1/users/self/enrollments', {
      'type[]': 'StudentEnrollment',
      'state[]': 'current_and_invited',
    });
    final courses = <Course>[];
    final activities = <String, Activity>{};
    final nextMemo = Map<String, dynamic>.from(memo);
    final scopes = <String>{};
    final failures = <String>{};
    final warnings = <String>{};
    final visited = <String>{};
    final statuses = <String, LmsStatus>{};
    String? analysisBlocked;
    var unexposedModuleItems = 0;
    final activeCourseIds = enrollments
        .where(
          (e) =>
              e['enrollment_state'] == 'active' &&
              e['type'] == 'StudentEnrollment',
        )
        .map((e) => e['course_id'].toString())
        .toSet();
    const colors = [0xFF7762D8, 0xFF378E86, 0xFFD58C47, 0xFF658AC4];
    final current = seoulDate(now);
    // School semesters: spring (Mar-Aug), autumn (Sep-Feb). Prefer term dates when supplied.
    final semesterStart = DateTime(
      current.month < 3 ? current.year - 1 : current.year,
      current.month < 3 || current.month >= 9 ? 9 : 3,
    );
    final semesterEnd = DateTime(semesterStart.year, semesterStart.month + 6);
    for (final courseId in activeCourseIds.toList()) {
      Map<String, dynamic> raw;
      try {
        raw = await canvas.object('/api/v1/courses/$courseId', {
          'include[]': 'term',
        });
      } on LmsException {
        warnings.add('일부 과목에 접근할 수 없어 기존 일정을 유지했습니다.');
        continue;
      }
      if (raw['workflow_state'] == 'completed' ||
          raw['workflow_state'] == 'deleted') {
        activeCourseIds.remove(courseId);
        continue;
      }
      final term = raw['term'] as Map<String, dynamic>?;
      final start = lmsDate(term?['start_at']);
      final end = lmsDate(term?['end_at']);
      if ((start != null && now.isBefore(start)) ||
          (end != null && !now.isBefore(end))) {
        activeCourseIds.remove(courseId);
        continue;
      }
      final course = Course(
        courseId,
        (raw['name'] ?? raw['course_code'] ?? '과목 $courseId').toString(),
        (raw['course_code'] ?? '').toString(),
        colors[courses.length % colors.length],
      );
      courses.add(course);
      final rangeStart =
          start ??
          DateTime.utc(
            semesterStart.year,
            semesterStart.month,
          ).subtract(const Duration(hours: 9));
      final rangeEnd =
          end ??
          DateTime.utc(
            semesterEnd.year,
            semesterEnd.month,
          ).subtract(const Duration(hours: 9));

      Future<void> register(
        Map<String, dynamic> item,
        String kind,
        String scope, {
        int? week,
        String? videoLink,
      }) async {
        final itemId = item['id'];
        if (itemId == null) return;
        final id = '$kind:$courseId:$itemId';
        final status = readLmsStatus(item);
        if (status != LmsStatus.unknown) statuses[id] = status;
        if (!visited.add(id)) return;
        final title = (item['name'] ?? item['title'] ?? '제목 없음').toString();
        final body = plainText(
          (item['description'] ?? item['message'] ?? item['body'] ?? '')
              .toString(),
        );
        final content = '$title\n$body'.trim();
        final posted =
            lmsDate(item['posted_at'] ?? item['created_at']) ??
            lmsDate(item['updated_at']);
        final official = lmsDate(item['due_at']);
        if (item['due_at'] != null && official == null) {
          failures.add(id);
          warnings.add('날짜 형식을 확인할 수 없는 항목을 보류했습니다.');
          return;
        }
        final type = kind == 'assignment'
            ? ActivityType.assignment
            : kind == 'announcement'
            ? ActivityType.announcement
            : ActivityType.lecture;
        final url = Uri.tryParse(
          (item['html_url'] ?? videoLink ?? '').toString(),
        );
        Activity activity(
          String eventId,
          String eventTitle,
          DateTime due,
          DeadlineSource source, {
          String? evidence,
          bool dateOnly = false,
        }) => Activity(
          id: eventId,
          sourceId: id,
          originScope: scope,
          course: course,
          title: eventTitle,
          type: type,
          body: body,
          postedAt: seoulDate(posted ?? now),
          dueAt: due,
          source: source,
          evidence: evidence,
          dateOnly: dateOnly,
          week: week,
          sourceUrl: url?.hasAuthority == true ? url : null,
          videoUrl: type == ActivityType.lecture && url?.hasAuthority == true
              ? url
              : null,
          lmsStatus: statuses[id] ?? LmsStatus.unknown,
        );
        if (official != null) {
          activities[id] = activity(
            id,
            title,
            seoulDate(official),
            DeadlineSource.lms,
          );
          return; // Official due_at bypasses the analyzer, regardless of the body.
        }
        if (content.isEmpty || !mayContainDeadline(content)) return;
        if (posted == null && !hasAbsoluteDate(content)) {
          failures.add(id);
          warnings.add('게시일이 없는 본문은 상대 날짜 오해를 막기 위해 분석하지 않았습니다.');
          return;
        }
        final hash = sha256
            .convert(
              utf8.encode(
                jsonEncode([
                  'v2',
                  analyzer.baseUrl,
                  title,
                  content,
                  posted?.toIso8601String(),
                ]),
              ),
            )
            .toString();
        List<Map<String, dynamic>> events;
        try {
          final cached = memo[id] as Map<String, dynamic>?;
          if (cached?['hash'] != hash && analysisBlocked != null) {
            throw LmsException(analysisBlocked!);
          }
          events = cached?['hash'] == hash
              ? (cached!['events'] as List).cast<Map<String, dynamic>>()
              : await analyzer.analyze(
                  id: id,
                  title: title,
                  body: content,
                  postedAt: posted,
                  courseId: courseId,
                );
          final occurrence = <String, int>{};
          final parsed = <Activity>[];
          for (final event in events) {
            final name = event['title'] as String;
            final evidence = event['evidence'] as String;
            if (name.trim().isEmpty ||
                evidence.trim().isEmpty ||
                !content
                    .replaceAll(RegExp(r'\s+'), ' ')
                    .contains(evidence.replaceAll(RegExp(r'\s+'), ' ')) ||
                event['source'] != 'ai') {
              throw const FormatException();
            }
            final dateOnly = event['time_precision'] == 'date';
            if (!['date', 'minute'].contains(event['time_precision']) ||
                event['timezone'] != 'Asia/Seoul') {
              throw const FormatException();
            }
            final dateValue = event['due_date'] as String;
            final parsedDate = DateTime.tryParse(dateValue);
            if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(dateValue) ||
                parsedDate == null ||
                parsedDate.toIso8601String().substring(0, 10) != dateValue ||
                (dateOnly && event['due_at'] != null)) {
              throw const FormatException();
            }
            final due = dateOnly
                ? parsedDate
                : seoulDate(
                    lmsDate(event['due_at']) ?? (throw const FormatException()),
                  );
            if (!sameDay(due, parsedDate)) throw const FormatException();
            final key = sha256
                .convert(utf8.encode(name.trim()))
                .toString()
                .substring(0, 20);
            final ordinal = occurrence.update(
              key,
              (n) => n + 1,
              ifAbsent: () => 0,
            );
            parsed.add(
              activity(
                '$id:ai:$key:$ordinal',
                name,
                due,
                DeadlineSource.ai,
                evidence: evidence,
                dateOnly: dateOnly,
              ),
            );
          }
          for (final item in parsed) {
            activities[item.id] = item;
          }
          nextMemo[id] = {'hash': hash, 'events': events};
        } on Exception catch (error) {
          failures.add(id);
          if (error is AnalysisConfigurationException) {
            analysisBlocked = error.message;
          }
          warnings.add(
            error is LmsException
                ? error.message
                : '일부 본문 기한을 분석하지 못했습니다. 기존 일정은 유지됩니다.',
          );
        }
      }

      Future<void> section(String scope, Future<void> Function() load) async {
        try {
          await load();
          scopes.add(scope);
        } on Exception {
          warnings.add('${course.name}: 일부 LMS 자료를 가져오지 못했습니다. 기존 일정은 유지됩니다.');
        }
      }

      await section('assignment:$courseId', () async {
        for (final item in await canvas.list(
          '/api/v1/courses/$courseId/assignments',
          {'include[]': 'submission', 'override_assignment_dates': 'true'},
        )) {
          await register(item, 'assignment', 'assignment:$courseId');
        }
      });
      await section('announcement:$courseId', () async {
        List<Map<String, dynamic>> announcements;
        try {
          announcements = await canvas.list('/api/v1/announcements', {
            'context_codes[]': 'course_$courseId',
            'start_date': rangeStart.toUtc().toIso8601String(),
            'end_date': rangeEnd.toUtc().toIso8601String(),
          });
        } on LmsException {
          announcements = await canvas.list(
            '/api/v1/courses/$courseId/discussion_topics',
            {'only_announcements': 'true'},
          );
        }
        if (announcements.isEmpty) {
          announcements = await canvas.list(
            '/api/v1/courses/$courseId/discussion_topics',
            {'only_announcements': 'true'},
          );
        }
        for (final item in announcements) {
          final posted = lmsDate(item['posted_at'] ?? item['created_at']);
          if (posted != null &&
              (posted.isBefore(rangeStart) || !posted.isBefore(rangeEnd))) {
            continue;
          }
          await register(item, 'announcement', 'announcement:$courseId');
        }
      });
      void mergeModuleStatus(
        String id,
        Map<String, dynamic> item, {
        bool assignment = false,
      }) {
        final requirement = item['completion_requirement'];
        if (assignment &&
            (requirement is! Map ||
                !const [
                  'must_submit',
                  'min_score',
                  'must_mark_done',
                ].contains(requirement['type']))) {
          return;
        }
        if ((statuses[id] ?? LmsStatus.unknown) == LmsStatus.unknown) {
          final status = readLmsStatus(item);
          if (status != LmsStatus.unknown) statuses[id] = status;
        }
      }

      Future<void> loadAssignment(dynamic id, {int? week}) async {
        if (id == null) return;
        if (!visited.contains('assignment:$courseId:$id')) {
          final detail = await canvas.object(
            '/api/v1/courses/$courseId/assignments/$id',
            {'include[]': 'submission', 'override_assignment_dates': 'true'},
          );
          await register(
            detail,
            'assignment',
            'assignment:$courseId',
            week: week,
          );
        }
      }

      Future<void> loadPage(
        String slug,
        Map<String, dynamic> item,
        int? week,
      ) async {
        final detail = await canvas.object(
          '/api/v1/courses/$courseId/pages/${Uri.encodeComponent(slug)}',
        );
        final id = detail['page_id'] ?? slug;
        mergeModuleStatus('page:$courseId:$id', item);
        await register(
          {...item, ...detail, 'id': id},
          'page',
          'module:$courseId',
          week: week,
        );
      }

      Future<void> loadDiscussion(
        dynamic id,
        Map<String, dynamic> item,
        int? week,
      ) async {
        if (id == null) return;
        final detail = await canvas.object(
          '/api/v1/courses/$courseId/discussion_topics/$id',
        );
        if (detail['assignment_id'] != null) {
          await loadAssignment(detail['assignment_id'], week: week);
          mergeModuleStatus(
            'assignment:$courseId:${detail['assignment_id']}',
            item,
            assignment: true,
          );
          return;
        }
        final announcement = detail['is_announcement'] == true;
        final kind = announcement ? 'announcement' : 'discussion';
        mergeModuleStatus('$kind:$courseId:${detail['id']}', item);
        await register(
          {...item, ...detail},
          kind,
          announcement ? 'announcement:$courseId' : 'module:$courseId',
          week: week,
        );
      }

      Future<bool> loadInternalLink(
        Map<String, dynamic> item,
        int? week,
      ) async {
        final value = item['external_url'];
        if (value is! String || value.isEmpty) return false;
        final url = CanvasClient.origin.resolve(value);
        if (url.scheme != 'https' ||
            url.host != CanvasClient.origin.host ||
            url.port != 443 ||
            url.userInfo.isNotEmpty) {
          return false;
        }
        final match = RegExp(
          '^/courses/$courseId/(pages|assignments|discussion_topics)/([^/]+)'
          r'$',
        ).firstMatch(url.path);
        if (match == null) return false;
        final id = Uri.decodeComponent(match.group(2)!);
        switch (match.group(1)) {
          case 'pages':
            await loadPage(id, item, week);
          case 'assignments':
            if (int.tryParse(id) == null) return false;
            await loadAssignment(id, week: week);
            mergeModuleStatus(
              'assignment:$courseId:$id',
              item,
              assignment: true,
            );
          case 'discussion_topics':
            if (int.tryParse(id) == null) return false;
            await loadDiscussion(id, item, week);
        }
        return true;
      }

      Future<Map<String, dynamic>>? weeklyRequest;
      Future<void> loadLearningX(Map<String, dynamic> item, int? week) async {
        final sourceId = 'module_item:$courseId:${item['id']}';
        try {
          // One server-side login/collection per course in this sync. A failed
          // future is also reused, so failure never starts one login per video.
          final data = await (weeklyRequest ??= canvas.weeklyItems(
            courseId,
            backendBaseUrl: analyzer.baseUrl,
          ));
          final detail = (data['items'] as List)
              .cast<Map<String, dynamic>>()
              .where(
                (x) => x['module_item_id'].toString() == item['id'].toString(),
              )
              .firstOrNull;
          if ((data['failed_item_ids'] as List).any(
                (x) => x.toString() == item['id'].toString(),
              ) ||
              detail == null) {
            throw const LmsException(
              '일부 주차학습의 마감일·완료 여부를 가져오지 못했습니다. 기존 일정은 유지됩니다.',
            );
          }
          if (detail['completed'] != null && detail['completed'] is! bool) {
            throw const FormatException();
          }
          // LearningX attendance is authoritative. Canvas "must_view" must not
          // turn an unwatched video into completed just because it was opened.
          final normalized = <String, dynamic>{
            'id': item['id'],
            'title': detail['title'],
            'description': detail['description'],
            'due_at': detail['due_at'],
            'created_at': detail['created_at'],
            'updated_at': detail['updated_at'],
            'completed': detail['completed'],
            'html_url': item['html_url'],
          };
          await register(
            normalized,
            'module_item',
            'module:$courseId',
            week: detail['week'] is int ? detail['week'] as int : week,
            videoLink: item['html_url'] as String?,
          );
        } on Exception catch (error) {
          failures.add(sourceId);
          warnings.add(
            error is LmsException
                ? error.message
                : '일부 주차학습의 마감일·완료 여부를 가져오지 못했습니다. 기존 일정은 유지됩니다.',
          );
        }
      }

      await section('module:$courseId', () async {
        var incomplete = false;
        var foundItems = false;
        for (final module in await canvas.list(
          '/api/v1/courses/$courseId/modules',
        )) {
          List<Map<String, dynamic>> items;
          try {
            items = await canvas.list(
              '/api/v1/courses/$courseId/modules/${module['id']}/items',
            );
            if (items.isNotEmpty) foundItems = true;
          } on Exception {
            incomplete = true;
            continue;
          }
          final week = int.tryParse(
            RegExp(r'(\d+)\s*주')
                    .firstMatch((module['name'] ?? '').toString())
                    ?.group(1) ??
                '',
          );
          for (final item in items) {
            try {
              switch (item['type']) {
                case 'Assignment':
                  await loadAssignment(item['content_id'], week: week);
                  mergeModuleStatus(
                    'assignment:$courseId:${item['content_id']}',
                    item,
                    assignment: true,
                  );
                case 'Page':
                  if (item['page_url'] != null) {
                    await loadPage(item['page_url'].toString(), item, week);
                  }
                case 'Discussion':
                  await loadDiscussion(item['content_id'], item, week);
                case 'ExternalTool':
                case 'ExternalUrl':
                case 'File':
                  if (isLearningXItem(item)) {
                    await loadLearningX(item, week);
                    continue;
                  }
                  if (await loadInternalLink(item, week)) continue;
                  if (item['due_at'] == null &&
                      plainText(
                        (item['body'] ??
                                item['description'] ??
                                item['message'] ??
                                '')
                            .toString(),
                      ).isEmpty &&
                      !mayContainDeadline((item['title'] ?? '').toString())) {
                    unexposedModuleItems++;
                  }
                  await register(
                    item,
                    'module_item',
                    'module:$courseId',
                    week: week,
                    videoLink: item['html_url'] as String?,
                  );
              }
            } on Exception {
              incomplete = true;
            }
          }
        }
        if (!foundItems) {
          List<Map<String, dynamic>> pages;
          try {
            pages = await canvas.list('/api/v1/courses/$courseId/pages', {
              'include[]': 'body',
              'published': 'true',
            });
          } on LmsException catch (error) {
            // 페이지 메뉴를 쓰지 않는 과목은 404를 돌려준다. 수집할 자료가 없는 것으로 본다.
            if (error.statusCode != 404) rethrow;
            pages = const [];
          }
          for (final page in pages) {
            try {
              if (page['body'] == null && page['url'] != null) {
                await loadPage(page['url'].toString(), page, null);
              } else {
                await register(
                  {...page, 'id': page['page_id'] ?? page['url']},
                  'page',
                  'module:$courseId',
                );
              }
            } on Exception {
              incomplete = true;
            }
          }
        }
        if (incomplete) throw const LmsException('일부 주차학습 조회 실패');
      });
    }
    for (final activity in activities.values) {
      activity.lmsStatus = statuses[activity.sourceId] ?? activity.lmsStatus;
    }
    if (unexposedModuleItems > 0) {
      warnings.add(
        '주차학습 $unexposedModuleItems건은 LMS 응답에 본문·기한이 없어 분석할 수 없습니다.',
      );
    }
    return SyncResult(
      courses,
      activities.values.toList(),
      nextMemo,
      scopes,
      failures,
      warnings,
      activeCourseIds,
      statuses,
    );
  }
}
