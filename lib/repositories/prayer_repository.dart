import '../core/dio_client.dart';
import '../services/daily_activity.dart';
import '../core/api_response.dart';
import '../models/prayer.dart';
import '../services/prayer_vault.dart';
import 'package:dio/dio.dart';

class PrayerRepository {
  final _dio = DioClient.instance;

  /// Other people\u2019s prayers need the unlock token from the Website Protection
  /// Key. It is attached whenever the vault is open (harmless for own prayers).
  Options? get _vaultOptions {
    final t = PrayerVault.instance.token;
    return t == null ? null : Options(headers: {'X-Prayer-Unlock': t});
  }

  /// Runs a call; if the server says the vault is locked, lock it here too and
  /// raise [PrayersLocked] so the screen can ask for the key again.
  Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on DioException catch (e) {
      if (isPrayersLocked(e)) {
        PrayerVault.instance.lock();
        throw const PrayersLocked();
      }
      rethrow;
    }
  }

  /// My own prayers (default) or, with [prayerFor] = 'other', the prayers I keep
  /// for other people (needs the Website Protection Key to have been entered).
  Future<List<Prayer>> getList({
    String? prayerType,
    String? status,
    String? search,
    String ordering = '-created_at',
    String prayerFor = 'self',
  }) {
    if (prayerFor == 'other' && !PrayerVault.instance.isOpen) {
      return Future.error(const PrayersLocked());
    }
    return _guard(() async {
      final res = await _dio.get('/api/prayer/',
          queryParameters: {
            if (prayerType != null) 'prayer_type': prayerType,
            if (status != null) 'status': status,
            if (search != null && search.isNotEmpty) 'search': search,
            if (prayerFor == 'other') 'prayer_for': 'other',
            'ordering': ordering,
          },
          options: _vaultOptions);
      final list = readList(res.data);
      return (list).map((j) => Prayer.fromJson(j)).toList();
    });
  }

  Future<List<PrayerCategory>> getCategories() async {
    final res = await _dio.get('/api/prayer/categories/');
    return readList(res.data).map((j) => PrayerCategory.fromJson(j)).toList();
  }

  Future<Prayer> getDetail(int id) => _guard(() async {
        final res = await _dio.get('/api/prayer/$id/', options: _vaultOptions);
        return Prayer.fromJson(readMap(res.data));
      });

  Future<Prayer> create({
    required String title,
    required String content,
    String prayerType = 'request',
    String scripture = '',
    int? category,
    bool reminderEnabled = false,
    bool isPrivate = true,
    String prayerFor = 'self',
    String personName = '',
  }) =>
      _guard(() async {
        final res = await _dio.post('/api/prayer/',
            data: {
              'title': title,
              'content': content,
              'prayer_type': prayerType,
              'prayer_for': prayerFor,
              if (prayerFor == 'other') 'person_name': personName,
              if (scripture.isNotEmpty) 'scripture': scripture,
              if (category != null) 'category': category,
              'reminder_enabled': reminderEnabled,
              'is_private': isPrivate,
            },
            options: _vaultOptions);
        return Prayer.fromJson(readMap(res.data));
      });

  Future<Prayer> update(int id, Map<String, dynamic> data) => _guard(() async {
        final res = await _dio.patch('/api/prayer/$id/', data: data, options: _vaultOptions);
        return Prayer.fromJson(readMap(res.data));
      });

  Future<void> delete(int id) => _guard(() async {
        await _dio.delete('/api/prayer/$id/', options: _vaultOptions);
      });

  Future<void> markAnswered(int id, {String note = ''}) => _guard(() async {
        await _dio.post('/api/prayer/$id/mark_answered/',
            data: {if (note.isNotEmpty) 'note': note}, options: _vaultOptions);
      });

  /// Back to "unanswered" (marked answered by mistake, or it needs prayer again).
  Future<void> reopen(int id) => _guard(() async {
        await _dio.post('/api/prayer/$id/reopen/', data: {}, options: _vaultOptions);
      });

  Future<void> logPrayer(int id, {String note = ''}) => _guard(() async {
        DailyActivity.markPrayed();
        await _dio.post('/api/prayer/$id/log_prayer/',
            data: {if (note.isNotEmpty) 'note': note}, options: _vaultOptions);
      });

  /// Alias for logPrayer - records that a prayer was prayed
  Future<void> recordPrayer(int id, {String note = ''}) => logPrayer(id, note: note);

  Future<PrayerStats> getStats() async {
    final res = await _dio.get('/api/prayer/stats/');
    return PrayerStats.fromJson(readDataMap(res.data));
  }

  Future<Map<String, dynamic>> getStreak() async {
    final res = await _dio.get('/api/prayer/streak/');
    return readDataMap(res.data);
  }

  // ── Prayer Sessions (/api/prayer/sessions/) ─────────────────────
  Future<List<PrayerSession>> getSessions() async {
    final res = await _dio.get('/api/prayer/sessions/');
    return (readList(res.data)).map((j) => PrayerSession.fromJson(j)).toList();
  }

  Future<PrayerSession> createSession({String title = '', String notes = '', int plannedMinutes = 0}) async {
    final res = await _dio.post('/api/prayer/sessions/', data: {
      if (plannedMinutes > 0) 'planned_minutes': plannedMinutes,
      if (title.isNotEmpty) 'title': title,
      if (notes.isNotEmpty) 'notes': notes,
    });
    return PrayerSession.fromJson(readMap(res.data));
  }

  Future<PrayerSession> endSession(int id, {required int durationSeconds, int? tzOffsetMinutes}) async {
    final res = await _dio.post('/api/prayer/sessions/$id/end/', data: {
      'duration_seconds': durationSeconds,
      // Lets the server count the day the session STARTED, in the person's own time zone.
      'tz_offset': tzOffsetMinutes ?? DateTime.now().timeZoneOffset.inMinutes,
    });
    return PrayerSession.fromJson(readDataMap(res.data));
  }

  Future<void> deleteSession(int id) async {
    await _dio.delete('/api/prayer/sessions/$id/');
  }

  // ── Prayer Logs (/api/prayer/logs/) ─────────────────────────────
  Future<List<PrayerLog>> getLogs() async {
    final res = await _dio.get('/api/prayer/logs/');
    return (readList(res.data)).map((j) => PrayerLog.fromJson(j)).toList();
  }

  Future<PrayerLog> createLog({required int prayerId, String note = ''}) async {
    DailyActivity.markPrayed();
    final res = await _dio.post('/api/prayer/logs/', data: {
      'prayer': prayerId,
      if (note.isNotEmpty) 'note': note,
    });
    return PrayerLog.fromJson(readMap(res.data));
  }

  Future<void> deleteLog(int id) async {
    await _dio.delete('/api/prayer/logs/$id/');
  }

  // ── Prayer Timer Logs (/api/prayer/timer-logs/) ─────────────────
  Future<List<PrayerTimerLog>> getTimerLogs() async {
    final res = await _dio.get('/api/prayer/timer-logs/');
    return (readList(res.data)).map((j) => PrayerTimerLog.fromJson(j)).toList();
  }

  Future<PrayerTimerLog> createTimerLog({required int durationSeconds}) async {
    final res = await _dio.post('/api/prayer/timer-logs/', data: {
      'duration_seconds': durationSeconds,
    });
    return PrayerTimerLog.fromJson(readMap(res.data));
  }

  Future<void> deleteTimerLog(int id) async {
    await _dio.delete('/api/prayer/timer-logs/$id/');
  }

  // ── Prayer Journal (/api/prayer/journals/) ──────────────────────
  Future<List<PrayerJournal>> getJournals() async {
    final res = await _dio.get('/api/prayer/journals/');
    return (readList(res.data)).map((j) => PrayerJournal.fromJson(j)).toList();
  }

  Future<PrayerJournal> createJournal(Map<String, dynamic> data) async {
    final res = await _dio.post('/api/prayer/journals/', data: data);
    return PrayerJournal.fromJson(readMap(res.data));
  }

  Future<PrayerJournal> updateJournal(int id, Map<String, dynamic> data) async {
    final res = await _dio.patch('/api/prayer/journals/$id/', data: data);
    return PrayerJournal.fromJson(readMap(res.data));
  }

  Future<void> deleteJournal(int id) async {
    await _dio.delete('/api/prayer/journals/$id/');
  }
}
