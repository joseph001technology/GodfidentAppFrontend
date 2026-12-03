import 'dart:async';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../core/theme.dart';
import '../../services/prayer_vault.dart';
import '../../services/website_protection_service.dart';

/// Asks for the Website Protection Key (the SAME key that guards the blocked
/// websites list). Wrong-attempt counting and the lockout are the key’s own, so
/// guessing here is no easier than guessing it on the Safe Browsing screen.
///
/// [onUnlocked] runs once the key was accepted AND the server handed back its
/// short-lived token (so the prayers can really be loaded).
class PrayerKeyPanel extends StatefulWidget {
  final VoidCallback onUnlocked;
  final String title;
  const PrayerKeyPanel({super.key, required this.onUnlocked, this.title = 'Protected prayers'});

  @override
  State<PrayerKeyPanel> createState() => _PrayerKeyPanelState();
}

class _PrayerKeyPanelState extends State<PrayerKeyPanel> {
  final _svc = WebsiteProtectionService.instance;
  final _ctrl = TextEditingController();

  bool _loading = true;
  bool? _hasKey; // null = could not check (offline and nothing stored on this phone)
  bool _busy = false;
  bool _hide = true;
  String? _error;
  int _lockLeft = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    final has = await _svc.hasKey();
    final locked = await _svc.lockedSeconds();
    if (!mounted) return;
    setState(() {
      _hasKey = has;
      _lockLeft = locked;
      _loading = false;
    });
    if (locked > 0) _startTimer();
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (t) async {
      final l = await _svc.lockedSeconds();
      if (!mounted) return t.cancel();
      setState(() => _lockLeft = l);
      if (l == 0) t.cancel();
    });
  }

  Future<void> _unlock() async {
    if (_busy || _ctrl.text.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final r = await _svc.verifyKey(_ctrl.text);
    _ctrl.clear();
    if (!mounted) return;
    if (r.ok) {
      if (PrayerVault.instance.isOpen) {
        setState(() => _busy = false);
        widget.onUnlocked();
      } else {
        // The key was right, but the phone could not reach the server, which is
        // what actually releases the prayers.
        setState(() {
          _busy = false;
          _error = 'Key accepted, but you are offline. Connect to the internet to open these prayers.';
        });
      }
      return;
    }
    setState(() {
      _busy = false;
      _lockLeft = r.lockedSeconds;
      _error = r.lockedSeconds > 0
          ? 'Too many wrong attempts.'
          : (r.message ??
              (r.remaining >= 0
                  ? 'Incorrect key. ${r.remaining} attempt${r.remaining == 1 ? '' : 's'} left.'
                  : 'Incorrect key.'));
    });
    if (r.lockedSeconds > 0) _startTimer();
  }

  String _mmss(int s) => '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(40),
        child: Center(child: CircularProgressIndicator(color: AppTheme.gold)),
      );
    }

    final IconData icon;
    final String heading;
    final String body;
    final List<Widget> actions;

    if (_hasKey == null) {
      icon = Icons.cloud_off_outlined;
      heading = 'Connect to continue';
      body = 'Godfident needs to check your account once to find your Website Protection Key.';
      actions = [
        _button('Try again', () {
          setState(() => _loading = true);
          _init();
        }),
      ];
    } else if (_hasKey == false) {
      icon = Icons.key_outlined;
      heading = 'Create your key first';
      body = 'Other people’s prayers are protected with the same key as your blocked websites. '
          'You have not created it yet: set it up once, then come back here.';
      actions = [
        _button('Create my key', () async {
          await context.push('/focus/websites');
          if (!mounted) return;
          setState(() => _loading = true);
          _init();
        }),
      ];
    } else {
      icon = Icons.lock;
      heading = widget.title;
      body = 'These prayers are private. Enter your Website Protection Key to open them. '
          'It is the same key that protects your blocked websites.';
      actions = [
        TextField(
          controller: _ctrl,
          obscureText: _hide,
          enabled: _lockLeft == 0 && !_busy,
          onSubmitted: (_) => _unlock(),
          decoration: InputDecoration(
            labelText: 'Website Protection Key',
            suffixIcon: IconButton(
              icon: Icon(_hide ? Icons.visibility_outlined : Icons.visibility_off_outlined),
              onPressed: () => setState(() => _hide = !_hide),
            ),
          ),
        ),
        if (_lockLeft > 0)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text('Locked for ${_mmss(_lockLeft)}',
                textAlign: TextAlign.center, style: const TextStyle(color: AppTheme.danger)),
          ),
        const SizedBox(height: 14),
        _button(_busy ? 'Checking…' : 'Open prayers', (_busy || _lockLeft > 0) ? null : _unlock),
      ];
    }

    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Icon(icon, size: 40, color: AppTheme.gold),
          const SizedBox(height: 12),
          Text(heading,
              textAlign: TextAlign.center,
              style: TextStyle(fontFamily: 'Lora', fontSize: 20, fontWeight: FontWeight.bold, color: AppTheme.ink)),
          const SizedBox(height: 8),
          Text(body, textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textSecondary, height: 1.4)),
          const SizedBox(height: 18),
          ...actions,
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: AppTheme.danger)),
            ),
        ],
      ),
    );
  }

  Widget _button(String label, VoidCallback? onTap) => ElevatedButton(
        onPressed: onTap,
        style: ElevatedButton.styleFrom(
          backgroundColor: AppTheme.gold,
          foregroundColor: AppTheme.inkNavy,
          minimumSize: const Size.fromHeight(48),
        ),
        child: Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
      );
}

/// Makes sure other people’s prayers are unlocked, asking for the key in a
/// bottom sheet if needed. Returns true when they are open.
Future<bool> ensurePrayerVaultOpen(BuildContext context) async {
  if (PrayerVault.instance.isOpen) return true;
  final ok = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppTheme.navy,
    builder: (sheet) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(sheet).viewInsets.bottom),
      child: SingleChildScrollView(
        child: PrayerKeyPanel(onUnlocked: () => Navigator.of(sheet).pop(true)),
      ),
    ),
  );
  return ok == true && PrayerVault.instance.isOpen;
}
