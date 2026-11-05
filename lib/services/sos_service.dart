import 'dart:io' show Platform;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// What Android actually says about the floating Godfident Focus button right now.
/// Nothing here is assumed: it is read from the phone every time (see SosPlugin.kt).
@immutable
class SosStatus {
  /// Android's "Display over other apps" permission for Godfident.
  final bool overlayGranted;

  /// The person WANTS the floating button (the switch). It only appears once Android allows it.
  final bool buttonEnabled;

  /// The button is on screen at this moment.
  final bool buttonRunning;

  final DateTime? hiddenUntil;

  /// '' | overlay_permission | overlay_failed | foreground_start_failed
  final String lastError;

  const SosStatus({
    this.overlayGranted = false,
    this.buttonEnabled = false,
    this.buttonRunning = false,
    this.hiddenUntil,
    this.lastError = '',
  });

  /// Used on platforms without the feature (iOS, tests): everything off.
  static const unsupported = SosStatus();

  /// The person turned the button on, but Android has not (or no longer) given the permission.
  bool get buttonNeedsPermission => buttonEnabled && !overlayGranted;

  bool get hidden => hiddenUntil != null && hiddenUntil!.isAfter(DateTime.now());

  factory SosStatus.fromMap(Map<Object?, Object?> m) {
    final hidden = (m['hiddenUntilMs'] as num?)?.toInt() ?? 0;
    return SosStatus(
      overlayGranted: m['overlayGranted'] == true,
      buttonEnabled: m['buttonEnabled'] == true,
      buttonRunning: m['buttonRunning'] == true,
      hiddenUntil: hidden > 0 ? DateTime.fromMillisecondsSinceEpoch(hidden) : null,
      lastError: '${m['lastError'] ?? ''}',
    );
  }
}

/// Dart side of the native floating Godfident Focus button (Start Focus / SOS), channel `com.godfident/sos`.
/// Every method is safe to call anywhere: on iOS or on any channel failure it returns a harmless default.
class SosService {
  SosService._();
  static const MethodChannel _ch = MethodChannel('com.godfident/sos');
  static bool get _ok => !kIsWeb && Platform.isAndroid;

  static Future<SosStatus> status() async {
    if (!_ok) return SosStatus.unsupported;
    try {
      final m = await _ch.invokeMethod<Map<Object?, Object?>>('status');
      return m == null ? SosStatus.unsupported : SosStatus.fromMap(m);
    } catch (_) {
      return SosStatus.unsupported;
    }
  }

  /// Returns 'ok', 'needs_permission' (the switch is saved; Android must still allow the overlay) or 'error'.
  static Future<String> setButtonEnabled(bool on) async {
    if (!_ok) return 'error';
    try {
      return await _ch.invokeMethod<String>('setButtonEnabled', {'enabled': on}) ?? 'error';
    } catch (_) {
      return 'error';
    }
  }

  /// Opens Android's "Display over other apps" page for Godfident.
  static Future<void> requestOverlayPermission() async {
    if (!_ok) return;
    try {
      await _ch.invokeMethod('requestOverlayPermission');
    } catch (_) {}
  }

  /// Hides the floating button for [d]; it comes back by itself.
  static Future<void> hideFor(Duration d) async {
    if (!_ok) return;
    try {
      await _ch.invokeMethod('hideFor', {'minutes': d.inMinutes < 1 ? 1 : d.inMinutes});
    } catch (_) {}
  }

  static Future<void> showNow() async {
    if (!_ok) return;
    try {
      await _ch.invokeMethod('showNow');
    } catch (_) {}
  }

  static Future<void> resetPosition() async {
    if (!_ok) return;
    try {
      await _ch.invokeMethod('resetPosition');
    } catch (_) {}
  }

  /// Starts / repairs the button if it is wanted (call when returning from Android settings).
  static Future<void> refresh() async {
    if (!_ok) return;
    try {
      await _ch.invokeMethod('refresh');
    } catch (_) {}
  }

  /// true exactly once per "YES, START SOS" pressed on the floating panel. Reading it clears it.
  static Future<bool> consumePending() async {
    if (!_ok) return false;
    try {
      return await _ch.invokeMethod<bool>('consumePending') ?? false;
    } catch (_) {
      return false;
    }
  }
}
