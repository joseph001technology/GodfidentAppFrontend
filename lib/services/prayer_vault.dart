import 'package:dio/dio.dart';

/// Thrown when the server says "enter your Website Protection Key first".
class PrayersLocked implements Exception {
  const PrayersLocked();
  @override
  String toString() => 'Enter your Website Protection Key to open other people’s prayers.';
}

/// True if [e] is the server’s "prayers_locked" answer (403).
bool isPrayersLocked(Object e) {
  if (e is! DioException || e.response?.statusCode != 403) return false;
  final d = e.response?.data;
  if (d is Map) {
    final errors = d['errors'];
    if (errors is Map && errors['prayers_locked'] == true) return true;
    if (d['prayers_locked'] == true) return true;
  }
  return false;
}

/// Holds the short-lived "unlock token" that proves the Website Protection Key
/// was entered. MEMORY ONLY: it is never written to disk, so closing the app,
/// or the token running out, locks other people’s prayers again.
class PrayerVault {
  PrayerVault._();
  static final PrayerVault instance = PrayerVault._();

  /// A little shorter than the server’s 30 minutes, so the app locks first.
  static const Duration lifetime = Duration(minutes: 25);

  String? _token;
  DateTime? _openedAt;

  bool get isOpen => token != null;

  String? get token {
    final t = _token, at = _openedAt;
    if (t == null || at == null) return null;
    if (DateTime.now().difference(at) > lifetime) {
      lock();
      return null;
    }
    return t;
  }

  void open(String token) {
    _token = token;
    _openedAt = DateTime.now();
  }

  void lock() {
    _token = null;
    _openedAt = null;
  }
}
