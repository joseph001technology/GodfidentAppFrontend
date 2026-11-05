import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme.dart';
import '../../services/sos_service.dart';

/// Settings for the ONE floating Godfident Focus button (Profile > Floating Focus button). Its menu offers
/// "Start Focus" and "I Need God (SOS)". There is no separate SOS notification any more.
///
/// Nothing here asks for a permission by itself: every prompt follows a tap by the person, and after a
/// "no" the screen only shows the state and a button, it does not ask again on its own.
class SosSettingsScreen extends StatefulWidget {
  const SosSettingsScreen({super.key});
  @override
  State<SosSettingsScreen> createState() => _SosSettingsScreenState();
}

class _SosSettingsScreenState extends State<SosSettingsScreen> with WidgetsBindingObserver {
  SosStatus _s = SosStatus.unsupported;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back from Android's settings: let the phone start the button if it is now allowed, then re-read.
    if (state == AppLifecycleState.resumed) {
      SosService.refresh().then((_) => _load());
    }
  }

  Future<void> _load() async {
    final s = await SosService.status();
    if (mounted) setState(() {
      _s = s;
      _loaded = true;
    });
  }

  void _say(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  // ───────────── floating button ─────────────

  Future<void> _toggleButton(bool on) async {
    if (!on) {
      await SosService.setButtonEnabled(false);
      return _load();
    }
    if (!_s.overlayGranted) {
      final go = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Show the Godfident Focus button over other apps?'),
          content: const Text(
            'Android requires your permission before an app can draw anything on top of other apps. Godfident needs it to '
            'show one small button there, with a menu to start a focus session or ask for SOS.\n\n'
            'Godfident uses it only for that button and its menu. It cannot read your screen, '
            'and nothing about what you do is stored or sent.\n\n'
            'On the next screen, switch on “Allow display over other apps” for Godfident, then come back.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Not now')),
            TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Open Android settings')),
          ],
        ),
      );
      if (go != true) return; // declined: the switch stays off and nothing is asked again
    }
    final r = await SosService.setButtonEnabled(true);
    if (r == 'needs_permission') await SosService.requestOverlayPermission();
    await _load();
  }

  // ───────────── text ─────────────

  String _buttonSub() {
    if (!_s.buttonEnabled) return 'Off';
    if (!_s.overlayGranted) return 'Waiting for Android’s permission (see below)';
    if (_s.lastError == SosErrors.overlayFailed) return 'Android would not show the button. Turn it off and on again.';
    if (_s.hidden) {
      final t = TimeOfDay.fromDateTime(_s.hiddenUntil!);
      return 'Hidden until ${t.format(context)}';
    }
    if (_s.buttonRunning) return 'On — shown over other apps';
    return 'On, but not showing right now. Opening Godfident again restores it.';
  }

  Widget _card(List<Widget> children) => Container(
        margin: const EdgeInsets.only(bottom: 14),
        decoration: BoxDecoration(
          color: AppTheme.navySurface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: AppTheme.navyOutline),
        ),
        child: Column(children: children),
      );

  @override
  Widget build(BuildContext context) {
    final disabledActions = !_s.buttonEnabled || !_s.overlayGranted;
    return Scaffold(
      backgroundColor: AppTheme.navy,
      appBar: AppBar(
        title: const Text('Floating Focus button'),
        backgroundColor: AppTheme.navy,
        foregroundColor: AppTheme.inkNavy,
        elevation: 0,
      ),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator(color: AppTheme.gold))
          : ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 40), children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: Text(
                  'One small Godfident Focus button you can keep over other apps. Tap it to start a focus session, or tap '
                  '“I Need God (SOS)” when you need to stop and turn back to God: confirm, and Godfident starts a five-minute '
                  'session with the app and website blocking you already set up. Nothing starts until you choose and confirm.',
                  style: TextStyle(color: AppTheme.textSecondary, height: 1.4),
                ),
              ),
              _card([
                SwitchListTile(
                  value: _s.buttonEnabled,
                  onChanged: _toggleButton,
                  title: Text('Floating Godfident Focus button', style: TextStyle(fontWeight: FontWeight.w700, color: AppTheme.textPrimary)),
                  subtitle: Text(_buttonSub(), style: TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: Icon(_s.overlayGranted ? Icons.check_circle : Icons.radio_button_unchecked,
                      color: _s.overlayGranted ? AppTheme.emerald : AppTheme.textMuted),
                  title: const Text('Display over other apps'),
                  subtitle: Text(_s.overlayGranted ? 'Allowed by Android' : 'Not allowed yet. Android keeps this setting.',
                      style: TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
                  trailing: _s.overlayGranted
                      ? null
                      : TextButton(onPressed: SosService.requestOverlayPermission, child: const Text('Open settings')),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.vertical_align_center_rounded),
                  title: const Text('Move or hide the button'),
                  subtitle: Text('Drag the button to move it; it settles on the nearest edge.',
                      style: TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Wrap(spacing: 8, runSpacing: 4, children: [
                    OutlinedButton(
                      onPressed: disabledActions
                          ? null
                          : () async {
                              await SosService.resetPosition();
                              _say('The button is back at the edge of the screen.');
                              _load();
                            },
                      child: const Text('Reset position'),
                    ),
                    OutlinedButton(
                      onPressed: disabledActions
                          ? null
                          : () async {
                              await SosService.hideFor(const Duration(hours: 1));
                              _say('Hidden for 1 hour. It comes back by itself.');
                              _load();
                            },
                      child: const Text('Hide for 1 hour'),
                    ),
                    if (_s.hidden)
                      OutlinedButton(
                        onPressed: () async {
                          await SosService.showNow();
                          _load();
                        },
                        child: const Text('Show now'),
                      ),
                  ]),
                ),
              ]),
              _card([
                ListTile(
                  leading: Icon(Icons.shield_outlined, color: AppTheme.emerald),
                  title: const Text('Start a focus session'),
                  subtitle: Text('Works without the floating button.',
                      style: TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.go('/focus'),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: Icon(Icons.favorite_rounded, color: AppTheme.goldAccent),
                  title: const Text('Open SOS now'),
                  subtitle: Text('Works without the floating button.',
                      style: TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push('/sos'),
                ),
              ]),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  'Good to know\n'
                  '• Android requires one small, silent notification (“Godfident Focus — The floating button is on”) while the button is on. It goes away when you switch the button off. There is no separate SOS notification.\n'
                  '• SOS cannot close other apps. It starts a five-minute session and uses the app and website blocking you have already set up; the SOS screen always says what is really blocked.\n'
                  '• Android may hide the button on some system screens (such as the lock screen) and in some apps, and some phones stop background apps to save battery. If the button disappears, allow Godfident to run in the background in Permissions.\n'
                  '• SOS sends nothing to anyone: no location, no screen content, no message to your contacts.',
                  style: TextStyle(fontSize: 12.5, height: 1.5, color: AppTheme.textSecondary),
                ),
              ),
            ]),
    );
  }
}

/// Error codes written by the native side (see SosService.kt).
class SosErrors {
  static const overlayPermission = 'overlay_permission';
  static const overlayFailed = 'overlay_failed';
  static const foregroundFailed = 'foreground_start_failed';
}
