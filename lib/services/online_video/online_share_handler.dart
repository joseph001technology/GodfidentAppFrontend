import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'online_video_gateway.dart';
import 'online_video_store.dart';
import 'share_notice.dart';
import 'video_link.dart';

/// Receives links shared to Godfident from Android's share menu and saves them to the person's account.
///
/// How a share reaches Dart (see OnlineVideoPlugin.kt):
///  - the plugin writes the shared text to a small table on the phone as soon as it arrives, so nothing is
///    lost even if Godfident was closed, signed out, offline or is killed a moment later;
///  - when Godfident is already open the plugin also "pokes" Dart, which then asks.
///
/// A waiting share is removed ONLY after it was saved (or can never be saved: no link in it). Until then it
/// stays, and this handler tries again whenever something changes: the person signs in, the phone comes back
/// online, or Godfident returns to the front.
class OnlineShareHandler {
  OnlineShareHandler({
    required this.gateway,
    required this.store,
    required this.router,
    required this.authStatus,
    required this.messenger,
  });

  final OnlineVideoGateway gateway;
  final OnlineVideoStore store;
  final GoRouter Function() router;

  /// true = signed in, false = not signed in, null = still being checked.
  final bool? Function() authStatus;
  final ScaffoldMessengerState? Function() messenger;

  StreamSubscription<void>? _poke;
  StreamSubscription<bool>? _net;
  bool _busy = false;
  bool _again = false; // something changed while a pass was running: do one more pass

  void start() {
    _poke ??= gateway.sharePokes.listen((_) => consume());
    _net ??= gateway.connectivity.listen((online) {
      if (online) {
        ShareNotice.instance.onlineAgain(); // Notifications may explain once more if links are still waiting
        consume(); // internet is back: save what was waiting
      }
    });
    consume(); // Godfident was opened by a share while it was closed
    // Guard against cold-start race where native SQLite insert completes slightly after engine attaches
    Future.delayed(const Duration(milliseconds: 600), () => consume());
    Future.delayed(const Duration(milliseconds: 1800), () => consume());
  }

  void dispose() {
    _poke?.cancel();
    _poke = null;
    _net?.cancel();
    _net = null;
  }

  /// Saves everything that is waiting. Safe to call at any time (sign-in, resume, connectivity ...).
  Future<void> consume() async {
    if (_busy) {
      _again = true;
      return;
    }
    _busy = true;
    try {
      do {
        _again = false;
        final allSaved = await _pass();
        if (allSaved) ShareNotice.instance.clear(); // nothing waiting any more: nothing to tell
      } while (_again);
    } catch (_) {
      // A broken share must never crash the app.
    } finally {
      _busy = false;
    }
  }

  /// true = nothing is left waiting after this pass.
  Future<bool> _pass() async {
    var after = 0;
    // Bounded: a pass handles at most 20 waiting shares.
    for (var i = 0; i < 20; i++) {
      final c = await gateway.takePendingShare(afterId: after);
      if (c == null) return true;
      after = c.id;
      final keepGoing = await _handle(c);
      if (!keepGoing) return false;
    }
    return false;
  }

  /// Returns false when the remaining shares cannot be saved right now either (signed out / offline).
  Future<bool> _handle(SharedContent c) async {
    // No usable link in it: say so once and drop it (keeping it would never help).
    final parsed = VideoLinkParser.parseText(c.text);
    if (parsed.link == null) {
      await gateway.ackShare(c.id);
      _say(OnlineVideoStore.message(await store.addFromText(c.text, subject: c.subject)));
      return true;
    }

    // Wait (briefly) for the sign-in check on a cold start, so the screen below is not thrown away by the login redirect.
    for (var i = 0; i < 50 && authStatus() == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    if (authStatus() != true) {
      // The login screen is already showing (the router sends signed-out people there). The link waits on the phone.
      // Silent retry: the reason is shown once in Notifications (see ShareNotice), never as a repeating pop-up.
      ShareNotice.instance.report('Sign in to save your shared links. Godfident keeps them until you do.');
      return false;
    }

    final out = await store.addFromText(c.text, subject: c.subject);
    switch (out.kind) {
      case AddKind.added:
      case AddKind.duplicate:
        await gateway.ackShare(c.id); // saved: now it may be forgotten here
        _open(out);
        return true;
      case AddKind.offline:
        ShareNotice.instance.report('Shared links are waiting. Godfident will save them when you are back online.');
        return false;
      case AddKind.signIn:
        ShareNotice.instance.report('Please sign in again to save your shared links. Godfident keeps them until you do.');
        return false;
      case AddKind.failed:
        ShareNotice.instance.report(out.detail == 'server_missing'
            ? 'Your shared links are kept on this phone, but the Godfident server does not have Online videos switched on yet, '
                'so they cannot be added to your account. Godfident will try again automatically.'
            : 'Could not save your shared links just now. Godfident will try again.');
        return false;
      case AddKind.rejected:
      case AddKind.noUrl:
      case AddKind.invalid:
      case AddKind.homepageOnly:
        // The server (or the checks) said no for good: retrying would repeat the same answer.
        await gateway.ackShare(c.id);
        _say(OnlineVideoStore.message(out));
        return true;
    }
  }

  void _open(AddOutcome out) {
    final r = router();
    final dup = out.kind == AddKind.duplicate ? 1 : 0;
    // Online videos live inside Videos, on the "Online" tab.
    final target = '/videos?tab=online&added=${out.video!.id}&dup=$dup';
    final here = r.routerDelegate.currentConfiguration.uri.path;
    if (here.startsWith('/videos')) {
      r.go(target); // already there: refresh it with the new link
    } else {
      r.push(target); // Back returns to where the person was
    }
  }

  void _say(String text) {
    try {
      messenger()?.showSnackBar(SnackBar(content: Text(text)));
    } catch (_) {}
  }
}
