import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/theme.dart';
import '../../core/widgets/progress_ring.dart' show ProgressRing;
import '../../providers/restriction_provider.dart';
import '../../providers/video_provider.dart';
import '../../repositories/bible_repository.dart';
import '../../services/focus_session_manager.dart';
import '../../services/restriction_store.dart';
import '../../services/session_ticker.dart';
import '../../services/sos_service.dart';
import '../../services/sos_session.dart';
import '../../services/website_protection_service.dart';

enum _Phase { resolving, asking, starting, active, ended, failed }

/// What protection is REALLY running, shown to the person as it is (never assumed).
class _Protection {
  final bool appsBlocking; // the session is really blocking apps
  final bool appsChosen; // apps (or "only Godfident") are configured at all
  final bool webRunning; // Safe Browsing filter is running now
  final bool webWanted; // ... is switched on but not running
  const _Protection({required this.appsBlocking, required this.appsChosen, required this.webRunning, required this.webWanted});
}

/// The SOS rescue screen (`/sos`).
///
/// Opening it NEVER starts anything by itself. A session starts only after an explicit YES:
///  - YES on the floating Godfident Focus button's SOS confirmation (the phone leaves a one-shot confirmation, picked up in [_resolve]), or
///  - YES on this screen's own "Ready to refocus?" question (in-app entry).
/// If a session is already running (SOS or normal) the screen simply shows it; it never starts a second one.
class SosScreen extends ConsumerStatefulWidget {
  const SosScreen({super.key});
  @override
  ConsumerState<SosScreen> createState() => _SosScreenState();
}

class _SosScreenState extends ConsumerState<SosScreen> with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  /// SharedPreferences key: the start time of the session whose content (Bible / video) was already opened,
  /// so rebuilding or reopening this screen never opens it a second time.
  static const _kOpenedFor = 'sos_content_opened_for';

  _Phase _phase = _Phase.resolving;
  bool _resolving = false;
  bool _checkingEnd = false;

  /// The "Ready to refocus?" question closes itself after this long. It never starts SOS.
  late final AnimationController _ask = AnimationController(vsync: this, duration: const Duration(seconds: 7));

  _Protection? _prot;
  String? _error;
  String _contentNote = '';
  DateTime? _lastEnd;
  int _plannedMinutes = SosSession.minutes;
  bool _completed = false;
  bool _websitesOn = false;
  bool _ownSession = true; // false = a normal Focus session was already running

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SosSession.instance.launches.addListener(_resolve);
    SessionTicker.instance.addListener(_onTick);
    _ask.addStatusListener((s) {
      if (s == AnimationStatus.completed && _phase == _Phase.asking) _leave(); // timed out: nothing started
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _resolve());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    SosSession.instance.launches.removeListener(_resolve);
    SessionTicker.instance.removeListener(_onTick);
    _ask.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // The countdown is computed from the session's end time, so it is already right; this just re-reads it.
      SessionManager.instance.reconcile();
      SessionTicker.instance.refresh();
    }
  }

  void _leave() {
    if (!mounted) return;
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/home');
    }
  }

  // ───────────────────────── decide what to show ─────────────────────────

  Future<void> _resolve() async {
    if (_resolving) return; // several triggers at once (first frame + route event) are handled once
    _resolving = true;
    try {
      final pending = await SosService.consumePending(); // true once per confirmed YES
      final info = await SessionManager.instance.info();
      if (!mounted) return;
      if (pending) {
        await _begin(); // idempotent: never a second session
        return;
      }
      if (_phase == _Phase.resolving) {
        if (info.active) {
          await _enterActive(info, openContent: false);
        } else {
          _showAsk();
        }
      }
    } finally {
      _resolving = false;
    }
  }

  void _showAsk() {
    setState(() => _phase = _Phase.asking);
    _ask.forward(from: 0);
  }

  /// Runs only after an explicit YES.
  Future<void> _begin() async {
    if (_phase == _Phase.starting) return; // duplicate tap
    _ask.stop();
    setState(() {
      _phase = _Phase.starting;
      _error = null;
    });
    final r = await SosSession.instance.beginConfirmed();
    if (!mounted) return;
    if (!r.ok) {
      setState(() {
        _phase = _Phase.failed;
        _error = r.message ?? 'The session could not be started.';
      });
      return;
    }
    final info = await SessionManager.instance.info();
    if (!mounted) return;
    _ownSession = info.title == SosSession.sessionTitle;
    await _enterActive(info, openContent: r.outcome == SosOutcome.started);
  }

  Future<void> _enterActive(SessionInfo info, {required bool openContent}) async {
    _ownSession = info.title == SosSession.sessionTitle;
    // Make sure the website filter is enforcing too (the same check the app makes whenever it opens).
    try {
      await ref.read(restrictedSitesProvider.notifier).guard().timeout(const Duration(seconds: 4));
    } catch (_) {}
    final prot = await _readProtection(info.blocking);
    if (!mounted) return;
    setState(() {
      _phase = _Phase.active;
      _lastEnd = info.endAt;
      _plannedMinutes = info.plannedMinutes > 0 ? info.plannedMinutes : SosSession.minutes;
      _prot = prot;
      _websitesOn = prot.webRunning;
    });
    SessionTicker.instance.refresh();
    if (openContent) _openRescueContent(info);
  }

  Future<_Protection> _readProtection(bool appsBlocking) async {
    var chosen = false;
    try {
      final apps = await RestrictionStore.instance.loadApps();
      chosen = apps.isNotEmpty || await RestrictionStore.instance.getAllowOnly();
    } catch (_) {}
    var running = false;
    var wanted = false;
    try {
      final w = await WebsiteProtectionService.instance.status();
      running = w.running;
      wanted = w.wanted;
    } catch (_) {}
    return _Protection(appsBlocking: appsBlocking, appsChosen: chosen, webRunning: running, webWanted: wanted);
  }

  // ───────────────────────── rescue content ─────────────────────────

  /// Bible first. If it cannot be reached, a video stored on the phone. If neither, the offline
  /// prayer and steps already on this screen. Never waits long and never blocks the countdown.
  Future<void> _openRescueContent(SessionInfo info) async {
    final started = info.startedAt?.millisecondsSinceEpoch ?? 0;
    if (started == 0) return;
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getInt(_kOpenedFor) == started) return; // already opened for this session
    await prefs.setInt(_kOpenedFor, started);
    if (!mounted) return;
    setState(() => _contentNote = 'Finding something to open…');
    final bible = await _bibleReachable();
    final video = bible ? false : await _videoAvailable();
    if (!mounted) return;
    final choice = chooseRescueContent(bibleReachable: bible, videoAvailable: video);
    setState(() {
      _contentNote = choice == RescueContent.offline
          ? 'The Bible could not be reached and no video is saved on this phone, so here is a prayer and some steps to begin with.'
          : '';
    });
    // Only open it if the person is still looking at this screen (they may have gone elsewhere).
    if (ModalRoute.of(context)?.isCurrent != true) return;
    switch (choice) {
      case RescueContent.bible:
        context.push('/bible');
      case RescueContent.video:
        context.push('/video-player/random'); // plays from the phone: no internet needed
      case RescueContent.offline:
        break;
    }
  }

  Future<bool> _bibleReachable() async {
    try {
      await BibleRepository().getTranslations().timeout(const Duration(seconds: 3));
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _videoAvailable() async {
    try {
      final store = ref.read(videoLibraryStoreProvider);
      final state = await store.load().timeout(const Duration(seconds: 4));
      return state.folder.connected && store.eligibleVideos.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  // ───────────────────────── session end ─────────────────────────

  void _onTick() {
    if (!mounted) return;
    final snap = SessionTicker.instance.value;
    if (snap.active && snap.info.endAt != null) _lastEnd = snap.info.endAt;
    if (_phase == _Phase.active && !snap.active) _confirmEnded();
  }

  /// The ticker said "no session". Ask the phone itself before declaring it over (the first reading after
  /// starting can be stale).
  Future<void> _confirmEnded() async {
    if (_checkingEnd) return;
    _checkingEnd = true;
    try {
      final info = await SessionManager.instance.info();
      if (!mounted || info.active || _phase != _Phase.active) return;
      final end = _lastEnd;
      var web = _websitesOn;
      try {
        web = (await WebsiteProtectionService.instance.status()).running;
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _completed = end != null && sosRanToCompletion(end, DateTime.now());
        _websitesOn = web;
        _phase = _Phase.ended;
      });
    } finally {
      _checkingEnd = false;
    }
  }

  Future<void> _endEarly() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('End your session early?'),
        content: const Text('The countdown will stop, and the app blocking from this session will stop with it.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep going')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('End session')),
        ],
      ),
    );
    if (yes != true) return;
    await SessionManager.instance.end(early: true);
    await SessionTicker.instance.refresh();
    await _confirmEnded();
  }

  Future<void> _resumeFrozen() async {
    await SessionManager.instance.resume();
    await SessionTicker.instance.refresh();
    final info = await SessionManager.instance.info();
    if (mounted) await _enterActive(info, openContent: false);
  }

  // ───────────────────────── UI ─────────────────────────

  ButtonStyle get _gold => FilledButton.styleFrom(
        backgroundColor: AppTheme.gold,
        foregroundColor: AppTheme.inkNavy,
        minimumSize: const Size(double.infinity, 54),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        textStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
      );

  ButtonStyle get _soft => OutlinedButton.styleFrom(
        foregroundColor: AppTheme.goldAccent,
        side: BorderSide(color: AppTheme.gold.withValues(alpha: 0.6)),
        minimumSize: const Size(double.infinity, 50),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        textStyle: const TextStyle(fontWeight: FontWeight.w700),
      );

  TextStyle get _heading => TextStyle(fontFamily: 'Lora', fontSize: 26, fontWeight: FontWeight.bold, color: AppTheme.textPrimary);

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false, // system Back leaves the screen but never ends the session
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave();
      },
      child: Scaffold(
        backgroundColor: AppTheme.navy,
        body: SafeArea(
          child: switch (_phase) {
            _Phase.resolving || _Phase.starting => _busy(),
            _Phase.asking => _askView(),
            _Phase.active => _activeView(),
            _Phase.ended => _endedView(),
            _Phase.failed => _failedView(),
          },
        ),
      ),
    );
  }

  Widget _busy() => Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const CircularProgressIndicator(color: AppTheme.gold),
          const SizedBox(height: 16),
          Text(_phase == _Phase.starting ? 'Starting your session…' : 'One moment…',
              style: TextStyle(color: AppTheme.textSecondary)),
        ]),
      );

  /// The same question as the floating panel: nothing starts unless the person taps YES.
  Widget _askView() => Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.favorite_rounded, size: 44, color: AppTheme.goldAccent),
            const SizedBox(height: 16),
            Text('Ready to refocus?', textAlign: TextAlign.center, style: _heading),
            const SizedBox(height: 10),
            Text('Start your five-minute session and reconnect with God.',
                textAlign: TextAlign.center, style: TextStyle(fontSize: 15, color: AppTheme.textSecondary)),
            const SizedBox(height: 28),
            FilledButton(style: _gold, onPressed: _begin, child: const Text('YES, START SOS')),
            const SizedBox(height: 6),
            TextButton(
              onPressed: _leave,
              child: Text('Cancel — keep doing what I’m doing',
                  style: TextStyle(color: AppTheme.goldAccent, fontWeight: FontWeight.w700)),
            ),
            const SizedBox(height: 14),
            AnimatedBuilder(
              animation: _ask,
              builder: (_, __) => ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: 1 - _ask.value,
                  minHeight: 4,
                  color: AppTheme.gold,
                  backgroundColor: AppTheme.navyOutline,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text('This closes by itself. Nothing starts unless you tap YES.',
                textAlign: TextAlign.center, style: TextStyle(fontSize: 11.5, color: AppTheme.textMuted)),
          ]),
        ),
      );

  Duration _fallbackLeft() {
    final end = _lastEnd;
    if (end == null) return Duration.zero;
    final d = end.difference(DateTime.now());
    return d.isNegative ? Duration.zero : d;
  }

  Widget _activeView() {
    return ValueListenableBuilder<SessionSnapshot>(
      valueListenable: SessionTicker.instance,
      builder: (context, snap, _) {
        final totalSec = math.max(1, _plannedMinutes * 60);
        // Until the ticker has read the session, use the end time we already know.
        final left = snap.active ? snap.left : _fallbackLeft();
        final progress = snap.active ? snap.progress : (1 - left.inSeconds / totalSec).clamp(0.0, 1.0).toDouble();
        return ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 32), children: [
          Row(children: [
            Expanded(
              child: Text(_ownSession ? 'Five minutes with God' : 'Your focus session', style: _heading.copyWith(fontSize: 22)),
            ),
            IconButton(
              tooltip: 'Close this screen (your session keeps running)',
              onPressed: _leave,
              icon: Icon(Icons.close_rounded, color: AppTheme.textSecondary),
            ),
          ]),
          const SizedBox(height: 10),
          Center(
            child: ProgressRing(
              progress: progress,
              size: 230,
              strokeWidth: 10,
              color: AppTheme.gold,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(
                  formatSessionLeft(left),
                  style: TextStyle(
                    fontSize: 52,
                    fontWeight: FontWeight.w800,
                    color: AppTheme.textPrimary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                Text(snap.frozen ? 'paused' : 'left', style: TextStyle(color: AppTheme.textMuted)),
              ]),
            ),
          ),
          const SizedBox(height: 18),
          if (snap.frozen) ...[
            _card(
              icon: Icons.pause_circle_outline,
              color: AppTheme.accentPink,
              text: 'This session is paused, so nothing is being blocked right now.',
              action: TextButton(onPressed: _resumeFrozen, child: const Text('Resume')),
            ),
            const SizedBox(height: 10),
          ],
          _protectionCard(snap.frozen),
          if (_contentNote.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(_contentNote, style: TextStyle(fontSize: 13, color: AppTheme.textSecondary)),
          ],
          const SizedBox(height: 16),
          _actions(),
          const SizedBox(height: 18),
          _prayerCard(),
          const SizedBox(height: 10),
          Center(
            child: TextButton(
              onPressed: _endEarly,
              child: Text('End session early', style: TextStyle(color: AppTheme.textMuted, fontWeight: FontWeight.w600)),
            ),
          ),
        ]);
      },
    );
  }

  Widget _card({required IconData icon, required Color color, required String text, Widget? action}) => Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
        decoration: BoxDecoration(
          color: AppTheme.navySurface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppTheme.navyOutline),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          Icon(icon, color: color, size: 22),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: TextStyle(fontSize: 13, color: AppTheme.textPrimary))),
          if (action != null) action,
        ]),
      );

  /// Says exactly what is and is not protected.
  Widget _protectionCard(bool frozen) {
    final p = _prot;
    if (p == null) return const SizedBox.shrink();
    final apps = frozen
        ? ('Apps are not being blocked while the session is paused.', Icons.shield_outlined, AppTheme.textMuted, null as String?)
        : p.appsBlocking
            ? ('Your chosen apps are blocked until the timer ends.', Icons.verified_user_rounded, AppTheme.emerald, null)
            : !p.appsChosen
                ? ('No apps are being blocked: you have not chosen any yet.', Icons.shield_outlined, AppTheme.textMuted, '/focus/apps')
                : ('Timer only: Android is not blocking apps right now. Turn on Godfident Focus in Permissions.',
                    Icons.warning_amber_rounded, AppTheme.danger, '/focus/permissions');
    final web = p.webRunning
        ? ('Website protection is on.', Icons.language_rounded, AppTheme.emerald, null as String?)
        : p.webWanted
            ? ('Website protection is switched on but could not start. Open Safe Browsing.', Icons.warning_amber_rounded, AppTheme.danger, '/focus/websites')
            : ('Website protection is off (no protected sites are set up).', Icons.language_rounded, AppTheme.textMuted, '/focus/websites');
    Widget row((String, IconData, Color, String?) r) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(r.$2, color: r.$3, size: 20),
            const SizedBox(width: 10),
            Expanded(child: Text(r.$1, style: TextStyle(fontSize: 13, color: AppTheme.textPrimary))),
            if (r.$4 != null)
              GestureDetector(
                onTap: () => context.push(r.$4!),
                child: Text('Fix', style: TextStyle(color: AppTheme.goldAccent, fontWeight: FontWeight.w700, fontSize: 13)),
              ),
          ]),
        );
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      decoration: BoxDecoration(
        color: AppTheme.navySurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.navyOutline),
      ),
      child: Column(children: [row(apps), row(web)]),
    );
  }

  Widget _actions() => Column(children: [
        FilledButton.icon(
          style: _gold,
          onPressed: () => context.push('/bible'),
          icon: const Icon(Icons.menu_book_rounded),
          label: const Text('Open the Bible'),
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          style: _soft,
          onPressed: () => context.push('/video-player/random'),
          icon: const Icon(Icons.play_circle_outline_rounded),
          label: const Text('Play a video from my phone'),
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          style: _soft,
          onPressed: () => context.push('/rules'),
          icon: const Icon(Icons.rule_rounded),
          label: const Text('My Universal Rules'),
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          style: _soft,
          onPressed: () => context.push('/videos?tab=online'),
          icon: const Icon(Icons.public_rounded),
          label: const Text('Online videos (needs internet)'),
        ),
      ]);

  /// Works with no internet and no server: this text is written into the app.
  Widget _prayerCard() => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppTheme.navySurface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: AppTheme.gold.withValues(alpha: 0.5)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('A prayer to begin', style: TextStyle(fontFamily: 'Lora', fontSize: 17, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
          const SizedBox(height: 8),
          Text(
            'Lord, I am here. I am weak, and You are strong. Help me turn away from this and turn toward You. '
            'Hold me steady for these five minutes. Amen.',
            style: TextStyle(fontSize: 14.5, height: 1.45, fontStyle: FontStyle.italic, color: AppTheme.textPrimary),
          ),
          const SizedBox(height: 14),
          Text('Right now', style: TextStyle(fontWeight: FontWeight.w700, color: AppTheme.goldAccent)),
          const SizedBox(height: 6),
          for (final s in const [
            'Put your phone down, or set it face-down, and take three slow breaths.',
            'Move: stand up, drink some water, step into another room or outside.',
            'Say the prayer out loud, then tell God in your own words what is happening.',
            'If you can, tell someone you trust that you need support today. Godfident will not contact anyone for you.',
          ])
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('•  ', style: TextStyle(color: AppTheme.goldAccent, fontWeight: FontWeight.w800)),
                Expanded(child: Text(s, style: TextStyle(fontSize: 13.5, height: 1.4, color: AppTheme.textSecondary))),
              ]),
            ),
        ]),
      );

  Widget _endedView() {
    final msg = sosEndedMessage(
      completed: _completed,
      appsWereBlocked: _prot?.appsBlocking ?? false,
      websitesStillOn: _websitesOn,
    );
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(_completed ? Icons.check_circle_rounded : Icons.info_outline_rounded,
              size: 56, color: _completed ? AppTheme.emerald : AppTheme.goldAccent),
          const SizedBox(height: 16),
          Text(_completed ? 'Well done' : 'Session ended', style: _heading),
          const SizedBox(height: 10),
          Text(msg, textAlign: TextAlign.center, style: TextStyle(fontSize: 14.5, height: 1.45, color: AppTheme.textSecondary)),
          const SizedBox(height: 26),
          FilledButton(style: _gold, onPressed: () => context.go('/home'), child: const Text('Done')),
          const SizedBox(height: 10),
          OutlinedButton(style: _soft, onPressed: () => context.go('/bible'), child: const Text('Keep reading the Bible')),
        ]),
      ),
    );
  }

  Widget _failedView() => Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.error_outline_rounded, size: 48, color: AppTheme.danger),
            const SizedBox(height: 14),
            Text('The session did not start', style: _heading.copyWith(fontSize: 22)),
            const SizedBox(height: 8),
            Text(_error ?? 'Something went wrong.', textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textSecondary)),
            const SizedBox(height: 22),
            FilledButton(style: _gold, onPressed: _begin, child: const Text('Try again')),
            const SizedBox(height: 10),
            OutlinedButton(style: _soft, onPressed: () => context.push('/bible'), child: const Text('Open the Bible anyway')),
            const SizedBox(height: 4),
            TextButton(onPressed: _leave, child: const Text('Not now')),
            const SizedBox(height: 14),
            _prayerCard(),
          ]),
        ),
      );
}
