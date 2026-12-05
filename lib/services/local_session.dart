import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

abstract class SessionPersistence {
  Future<Map<String, String>?> readSession();
  Future<void> saveSession(String token, String userId);
  Future<Map<String, dynamic>?> readCache(String userId);
  Future<void> saveCache(String userId, Map<String, dynamic> data);
  Future<void> clear(String? userId);
}

class LocalSession implements SessionPersistence {
  static const _secure = FlutterSecureStorage();
  static const _sessionKey = 'lms_notification.session.v1';
  String _cacheKey(String user) => 'lms_notification.cache.v1.$user';
  // 이전 앱 이름(모아)으로 저장된 키. 처음 읽을 때 새 키로 옮긴다.
  static const _legacySessionKey = 'moa.lms.session.v1';
  String _legacyCacheKey(String user) => 'moa.lms.cache.v1.$user';
  @override
  Future<Map<String, String>?> readSession() async {
    var value = await _secure.read(key: _sessionKey);
    if (value == null) {
      value = await _secure.read(key: _legacySessionKey);
      if (value == null) return null;
      await _secure.write(key: _sessionKey, value: value);
      await _secure.delete(key: _legacySessionKey);
    }
    return (jsonDecode(value) as Map<String, dynamic>).cast<String, String>();
  }

  @override
  Future<void> saveSession(String token, String userId) => _secure.write(
    key: _sessionKey,
    value: jsonEncode({'token': token, 'userId': userId}),
  );
  @override
  Future<Map<String, dynamic>?> readCache(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    var value = prefs.getString(_cacheKey(userId));
    if (value == null) {
      value = prefs.getString(_legacyCacheKey(userId));
      if (value == null) return null;
      await prefs.setString(_cacheKey(userId), value);
      await prefs.remove(_legacyCacheKey(userId));
    }
    try {
      return jsonDecode(value) as Map<String, dynamic>;
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> saveCache(String userId, Map<String, dynamic> data) async {
    if (!await (await SharedPreferences.getInstance()).setString(
      _cacheKey(userId),
      jsonEncode(data),
    )) {
      throw StateError('일정을 저장하지 못했습니다.');
    }
  }

  @override
  Future<void> clear(String? userId) async {
    await _secure.delete(key: _sessionKey);
    await _secure.delete(key: _legacySessionKey);
    if (userId != null) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_cacheKey(userId));
      await prefs.remove(_legacyCacheKey(userId));
    }
  }
}
