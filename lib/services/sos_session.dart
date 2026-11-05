import 'package:flutter/foundation.dart';
import 'focus_session_manager.dart';

/// The five-minute SOS rescue session. It is an ordinary Godfident Focus session (so it reuses the existing
/// countdown, the app / website protection, the end-of-session notification and the completion rules) with
/// three differences that protect privacy and discretion:
///  * it never creates server records (no Focus or Prayer session is sent to the backend);
///  * it does not start music on its own;
///  * its name is neutral, because the name is shown on the lock-screen session card.

enum SosOutcome {
  /// A new five-minute session was started.
  started,

  /// A session was already running (SOS or a normal one): nothing new was started, the existing one is shown.
  alreadyRunning,

  /// A frozen (paused) session was resumed instead of starting a second one.
  resumed,

  failed,
}

@immutable
class SosStartResult {
  final SosOutcome outcome;

  /// Whether chosen apps are REALLY being blocked by this session (false = timer only).
  final bool appsBlocking;
  final String? message;
  const SosStartResult(this.outcome, {this.appsBlocking = false, this.message});
  bool get ok => outcome != SosOutcome.failed;
}

/// What to open after SOS starts. The Bible comes first; if it cannot be reached, a video stored on the
/// phone; if neither, the offline rescue content on the SOS screen itself (always available).
enum RescueContent { bible, video, offline }

RescueContent chooseRescueContent({required bool bibleReachable, required bool videoAvailable}) {
  if (bibleReachable) return RescueContent.bible;
  if (videoAvailable) return RescueContent.video;
  return RescueContent.offline;
}

/// A session counts as finished (not ended early) when its clock ran out. A few seconds of slack covers the
/// gap between the last tick and the phone clearing the session.
bool sosRanToCompletion(DateTime endAt, DateTime now, {Duration slack = const Duration(seconds: 3)}) =>
    !now.isBefore(endAt.subtract(slack));

/// The honest sentence shown when the session is over, so nobody believes protection is still on.
String sosEndedMessage({required bool completed, required bool appsWereBlocked, required bool websitesStillOn}) {
  final head = completed ? 'Your five minutes are complete.' : 'Your session has ended.';
  final apps = appsWereBlocked
      ? 'The app blocking from this session has stopped.'
      : 'No apps were being blocked during this session.';
  final web = websitesStillOn ? ' Website protection (Safe Browsing) is separate and is still on.' : '';
  return '$head $apps$web';
}

class SosSession {
  SosSession._();
  static final SosSession instance = SosSession._();

  /// The neutral name of the session. It is also how the SOS screen recognises "its" session.
  static const sessionTitle = 'Five-minute refocus';
  static const minutes = 5;

  /// Bumped when the phone says "SOS was confirmed" while the app is already open.
  final ValueNotifier<int> launches = ValueNotifier<int>(0);
  void nativeLaunchRequested() => launches.value++;

  Future<SosStartResult>? _inFlight;

  /// Starts the session the person just CONFIRMED (never call this without an explicit YES).
  /// Safe to call twice at once or again later: it starts at most one session, because
  ///  - concurrent calls share one future, and
  ///  - [SessionManager.start] refuses while any session is running or frozen.
  Future<SosStartResult> beginConfirmed() {
    return _inFlight ??= _begin().whenComplete(() => _inFlight = null);
  }

  Future<SosStartResult> _begin() async {
    final sm = SessionManager.instance;
    final info = await sm.info();
    if (info.active) {
      if (info.frozen) {
        // A paused session exists: continue it rather than creating a second one.
        final ok = await sm.resume();
        final after = await sm.info();
        return SosStartResult(ok ? SosOutcome.resumed : SosOutcome.failed,
            appsBlocking: after.blocking, message: ok ? null : 'Could not resume your paused session.');
      }
      return SosStartResult(SosOutcome.alreadyRunning, appsBlocking: info.blocking);
    }
    final r = await sm.start(
      minutes: minutes,
      purpose: 'both',
      requireBlocking: false, // the rescue must start even if no app can be blocked; the screen says so
      title: sessionTitle,
      music: false,
      serverRecords: false,
    );
    if (!r.ok) {
      // Another start won the race a moment ago: show that one.
      final again = await sm.info();
      if (again.active) return SosStartResult(SosOutcome.alreadyRunning, appsBlocking: again.blocking);
      return SosStartResult(SosOutcome.failed, message: r.message ?? 'Could not start the session.');
    }
    return SosStartResult(SosOutcome.started, appsBlocking: r.blocking);
  }
}
