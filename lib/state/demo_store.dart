import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/activity.dart';
import '../services/canvas_client.dart';
import '../services/deadline_analyzer.dart';
import '../services/local_session.dart';
import '../services/lms_sync.dart';

// Retains the UI's existing store interface; demo data is opt-in at app entry.
class DemoStore extends ChangeNotifier {
  DemoStore({DateTime? now, this.canvasFactory = _canvas})
    : referenceDate = now ?? DateTime.now(),
      _clock = null,
      persistence = null,
      analyzer = null {
    activities = createDemoActivities(referenceDate);
  }
  DemoStore.live({
    SessionPersistence? persistence,
    DeadlineAnalyzer? analyzer,
    this.canvasFactory = _canvas,
    // 테스트에서 현재 시각(서울 기준)을 고정할 때 사용한다.
    DateTime Function()? clock,
  }) : _clock = clock,
       referenceDate = (clock ?? seoulNow)(),
       persistence = persistence ?? LocalSession(),
       analyzer = analyzer ?? DeadlineAnalyzer() {
    activities = [];
    _clockTimer = Timer.periodic(
      const Duration(minutes: 1),
      (_) => notifyListeners(),
    );
  }
  static CanvasClient _canvas(String token) => CanvasClient(token);
  final CanvasClient Function(String) canvasFactory;
  final SessionPersistence? persistence;
  final DeadlineAnalyzer? analyzer;
  DateTime referenceDate;
  late List<Activity> activities;
  List<Course> _courses = [];
  Map<String, dynamic> _memo = {};
  String? _token;
  String? userId;
  bool syncing = false;
  bool connecting = false;
  bool _disposed = false;
  String? syncMessage;
  bool notificationsEnabled = true;
  bool showCompleted = false;
  int defaultReminderMinutes = 1440;
  DateTime? lastSynced;
  Future<void> _saveQueue = Future.value();
  Timer? _clockTimer;
  final DateTime Function()? _clock;
  DateTime _seoulNow() => (_clock ?? seoulNow)();

  bool get isLive => persistence != null;
  DateTime get currentDate => isLive ? _seoulNow() : referenceDate;
  List<Course> get courses => isLive
      ? _courses
      : {for (final a in activities) a.course.id: a.course}.values.toList();
  int get pendingCount => activities
      .where(
        (a) => !a.isCompleted && a.dueAt != null && !a.isOverdue(currentDate),
      )
      .length;
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  Future<bool> restore() async {
    if (!isLive) return false;
    try {
      final session = await persistence!.readSession();
      if (session == null) return false;
      _token = session['token'];
      userId = session['userId'];
      await _loadCache(userId!);
      return _token != null;
    } on Exception {
      syncMessage = '저장된 연결을 복원하지 못했습니다. 토큰을 다시 입력해주세요.';
      return false;
    }
  }

  Future<void> _loadCache(String id) async {
    final cache = await persistence!.readCache(id);
    activities = [];
    _courses = [];
    _memo = {};
    notificationsEnabled = true;
    showCompleted = false;
    defaultReminderMinutes = 1440;
    lastSynced = null;
    if (cache == null) return;
    try {
      final restored = (cache['activities'] as List)
          .map((v) => Activity.fromJson(v as Map<String, dynamic>))
          .toList();
      final courses = (cache['courses'] as List)
          .map((v) => Course.fromJson(v as Map<String, dynamic>))
          .toList();
      activities = restored;
      _courses = courses;
      _memo = (cache['memo'] as Map<String, dynamic>?) ?? {};
      notificationsEnabled = cache['notificationsEnabled'] as bool? ?? true;
      showCompleted = cache['showCompleted'] as bool? ?? false;
      defaultReminderMinutes = cache['defaultReminderMinutes'] as int? ?? 1440;
      lastSynced = DateTime.tryParse(cache['lastSynced'] as String? ?? '');
    } on Exception {
      syncMessage = '저장된 일정을 읽지 못해 LMS에서 다시 가져옵니다.';
    }
  }

  Future<void> connect(String value) async {
    if (syncing || connecting) {
      throw const LmsException('진행 중인 동기화가 끝난 뒤 다시 시도해주세요.');
    }
    final token = value.trim();
    if (token.isEmpty) throw const LmsException('LMS 액세스 토큰을 입력해주세요.');
    connecting = true;
    notifyListeners();
    final canvas = canvasFactory(token);
    try {
      final profile = await canvas.object('/api/v1/users/self/profile');
      if (profile['id'] == null) {
        throw const LmsException('LMS 사용자 정보를 확인할 수 없습니다.');
      }
      final id = profile['id'].toString();
      await _saveQueue;
      await persistence!.saveSession(token, id);
      if (id != userId) await _loadCache(id);
      _token = token;
      userId = id;
      syncMessage = null;
    } finally {
      canvas.close();
      connecting = false;
      notifyListeners();
    }
    await synchronize();
  }

  Future<void> synchronize() async {
    if (!isLive) {
      refreshDemo();
      return;
    }
    if (syncing || connecting || _token == null) return;
    syncing = true;
    syncMessage = null;
    notifyListeners();
    final canvas = canvasFactory(_token!);
    try {
      final result = await LmsSyncService(
        canvas: canvas,
        analyzer: analyzer!,
        now: _clock?.call(),
      ).fetch(memo: _memo);
      final old = {for (final a in activities) a.id: a};
      for (final previous in old.values) {
        final status = result.sourceStatuses[previous.sourceId];
        if (status != null && status != LmsStatus.unknown) {
          previous.lmsStatus = status;
        }
      }
      final incoming = <String, Activity>{};
      final replaced = <String>{};
      for (final fresh in result.activities) {
        final sameSource = old.values
            .where((a) => a.sourceId == fresh.sourceId)
            .toList();
        // A source gaining an official deadline replaces its former AI result.
        final freshCount = result.activities
            .where((a) => a.sourceId == fresh.sourceId)
            .length;
        final previous =
            old[fresh.id] ??
            (freshCount == 1 && sameSource.length == 1
                ? sameSource.single
                : null);
        if (previous != null && previous.id != fresh.id) {
          replaced.add(previous.id);
        }
        if (fresh.source == DeadlineSource.lms) {
          replaced.addAll(sameSource.map((a) => a.id));
        }
        if (previous != null) {
          if (fresh.lmsStatus == LmsStatus.unknown) {
            fresh.lmsStatus = previous.lmsStatus;
          }
          fresh.completed = previous.completed;
          fresh.remindersEnabled = previous.remindersEnabled;
          fresh.reminderMinutes = previous.reminderMinutes;
          if (previous.deadlineEdited) {
            fresh.dueAt = previous.dueAt;
            fresh.dateOnly = previous.dateOnly;
            fresh.deadlineEdited = true;
          }
        }
        incoming[fresh.id] = fresh;
      }
      for (final previous in old.values) {
        if (!incoming.containsKey(previous.id) &&
            !replaced.contains(previous.id) &&
            result.activeCourseIds.contains(previous.course.id) &&
            (previous.deadlineEdited ||
                previous.isCompleted ||
                result.failedSources.contains(previous.sourceId) ||
                !result.scopes.contains(previous.originScope))) {
          incoming[previous.id] = previous;
        }
      }
      activities = incoming.values.toList();
      // Keep inaccessible courses visible when their previous activities were retained.
      _courses = {
        for (final c in result.courses) c.id: c,
        for (final a in activities) a.course.id: a.course,
      }.values.toList();
      _memo = result.memo;
      referenceDate = _seoulNow();
      lastSynced = referenceDate;
      syncMessage = result.warnings.isEmpty ? null : result.warnings.join('\n');
      await _persist();
    } on Exception catch (error) {
      syncMessage = error is LmsException
          ? error.message
          : '일정을 동기화하지 못했습니다. 기존 일정은 유지됩니다.';
    } finally {
      canvas.close();
      syncing = false;
      notifyListeners();
    }
  }

  Future<void> _persist() {
    if (!isLive || userId == null) return Future.value();
    final id = userId!;
    final snapshot = {
      'activities': activities.map((a) => a.toJson()).toList(),
      'courses': _courses.map((c) => c.toJson()).toList(),
      'memo': Map<String, dynamic>.from(_memo),
      'notificationsEnabled': notificationsEnabled,
      'showCompleted': showCompleted,
      'defaultReminderMinutes': defaultReminderMinutes,
      'lastSynced': lastSynced?.toIso8601String(),
    };
    _saveQueue = _saveQueue
        .then((_) => persistence!.saveCache(id, snapshot))
        .catchError((Object error) {
          syncMessage = '일정 변경을 기기에 저장하지 못했습니다.';
          notifyListeners();
        });
    return _saveQueue;
  }

  void _changed() {
    notifyListeners();
    unawaited(_persist());
  }

  void toggleCompleted(Activity activity) {
    if (activity.lmsCompleted) return;
    activity.completed = !activity.completed;
    _changed();
  }

  void updateDeadline(Activity activity, DateTime date) {
    activity.dueAt = date;
    activity.dateOnly = false;
    activity.deadlineEdited = true;
    _changed();
  }

  void setNotifications(bool value) {
    notificationsEnabled = value;
    _changed();
  }

  void setShowCompleted(bool value) {
    showCompleted = value;
    _changed();
  }

  void setDefaultReminder(int value) {
    defaultReminderMinutes = value;
    _changed();
  }

  void setActivityReminder(Activity activity, bool value) {
    activity.remindersEnabled = value;
    _changed();
  }

  void setActivityReminderMinutes(Activity activity, int value) {
    activity.reminderMinutes = value;
    _changed();
  }

  void refreshDemo() {
    lastSynced = DateTime.now();
    notifyListeners();
  }

  Future<void> logout() async {
    if (syncing || connecting) return;
    await _saveQueue;
    if (isLive) await persistence!.clear(userId);
    _token = null;
    userId = null;
    activities = [];
    _courses = [];
    _memo = {};
    syncMessage = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    _disposed = true;
    analyzer?.close();
    super.dispose();
  }
}
