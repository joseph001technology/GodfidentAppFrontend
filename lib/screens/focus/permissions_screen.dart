import 'package:flutter/material.dart';
import '../../core/theme.dart';
import '../../services/focus_blocking_service.dart';
import '../../services/native_session.dart';
import '../../services/permissions_service.dart';

/// Every permission Godfident needs, its real current state, and a button that
/// takes the user to the exact Android screen. Re-checks when they come back.
class PermissionsScreen extends StatefulWidget {
  const PermissionsScreen({super.key});
  @override
  State<PermissionsScreen> createState() => _PermissionsScreenState();
}

class _PermissionsScreenState extends State<PermissionsScreen> with WidgetsBindingObserver {
  List<PermissionItem>? _items;
  Map<String, dynamic> _health = const {};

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
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) _load(); // back from Android settings
  }

  Future<void> _load() async {
    final items = await PermissionsService.instance.snapshot();
    final health = await FocusBlockingService.instance.serviceHealth();
    if (mounted) setState(() {
      _items = items;
      _health = health;
    });
  }

  Future<void> _ask(PermissionItem p) async {
    if (p.id == 'autostart') {
      final maker = await NativeSession.manufacturer();
      final oppo = ['realme', 'oppo', 'oneplus'].any(maker.contains);
      final xiaomi = ['xiaomi', 'redmi', 'poco'].any(maker.contains);
      final transsion = ['tecno', 'infinix', 'itel'].any(maker.contains);
      final huawei = ['huawei', 'honor'].any(maker.contains);
      final samsung = maker.contains('samsung');

      String desc = 'Many phone makers stop apps that are not open. On the next screen, find Godfident and allow auto-start / background activity.';
      if (oppo) {
        desc = 'On Realme / Oppo phones:\n\n'
            '• Allow auto launch\n'
            '• Allow background activity (under Battery usage)\n\n'
            'Then lock Godfident in your recent apps screen.';
      } else if (xiaomi) {
        desc = 'On Xiaomi / Redmi / POCO phones:\n\n'
            '• Switch ON Autostart for Godfident\n'
            '• In Battery Saver, select "No restrictions"';
      } else if (transsion) {
        desc = 'On Tecno / Infinix phones:\n\n'
            '• Turn ON Auto-start in Phone Master\n'
            '• Allow background activity';
      } else if (huawei) {
        desc = 'On Huawei / Honor phones:\n\n'
            '• Under App Launch, turn off "Manage automatically"\n'
            '• Enable Auto-launch, Secondary launch & Run in background';
      } else if (samsung) {
        desc = 'On Samsung phones:\n\n'
            '• Add Godfident to "Never sleeping apps" in Device Care\n'
            '• Set Battery to Unrestricted';
      }

      if (!mounted) return;
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Let Godfident run in the background'),
          content: Text(desc),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Not now')),
            TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Open settings')),
          ],
        ),
      );
      if (ok != true) return;
    }
    if (p.id == 'accessibility') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Turn on Godfident Focus'),
          content: const Text(
            'Godfident uses Android\u2019s Accessibility service ONLY to detect which app has just opened, so it can send you Home when you open an app you chose to block.\n\n'
            'It cannot read your screen, your messages or anything you type.\n\n'
            'On the next screen: Installed apps (or Downloaded apps) \u2192 Godfident Focus \u2192 switch it on.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Not now')),
            TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Continue')),
          ],
        ),
      );
      if (ok != true) return;
    }
    final hint = await PermissionsService.instance.request(p.id);
    if (hint != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(hint), duration: const Duration(seconds: 8)));
    }
    await _load();
  }

  /// If Godfident Focus (the Accessibility service) is off, says what Android recorded about why.
  /// Read from the phone only; nothing is sent anywhere.
  Widget _healthCard(List<PermissionItem> items) {
    final a11yOn = items.any((p) => p.id == 'accessibility' && p.granted);
    final likely = '${_health['likely'] ?? 'unknown'}';
    final unbinds = (_health['unbindCount'] as num?)?.toInt() ?? 0;
    if (a11yOn && unbinds == 0 && likely != 'crash') return const SizedBox.shrink();
    final crash = '${_health['crash'] ?? ''}';
    final why = switch (likely) {
      'force_stop' =>
        'Android recorded Godfident being force-stopped. That switches Godfident Focus off. It happens when you swipe the app away on some phones, or when a phone cleaner / battery manager (Phone Master, Optimizer, Security) closes it.',
      'crash' =>
        'Godfident closed because of an error${crash.isEmpty ? '' : ' ($crash)'}. Android switches Godfident Focus off after that. Please report this line so it can be fixed.',
      'anr' => 'Godfident stopped responding and Android closed it, which switches Godfident Focus off.',
      'memory' => 'Android closed Godfident to free memory. Allow it to run in the background below.',
      'resources' => 'Android closed Godfident for using too many resources.',
      _ => 'Android has not recorded a reason. On many phones the battery manager switches accessibility services off.',
    };
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.navySurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.danger.withValues(alpha: 0.5)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.info_outline, color: AppTheme.danger, size: 20),
          const SizedBox(width: 8),
          const Text('Why Godfident Focus switches off', style: TextStyle(fontWeight: FontWeight.w700)),
        ]),
        const SizedBox(height: 6),
        Text(why, style: TextStyle(fontSize: 12.5, height: 1.4, color: AppTheme.textSecondary)),
        const SizedBox(height: 6),
        Text(
          'To keep it on: allow Auto-start and background activity below, lock Godfident in your recent apps, and exclude it from any cleaner or battery saver.',
          style: TextStyle(fontSize: 12.5, height: 1.4, color: AppTheme.textSecondary),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    return Scaffold(
      backgroundColor: AppTheme.navy,
      appBar: AppBar(
        title: const Text('Permissions'),
        backgroundColor: AppTheme.navy,
        foregroundColor: AppTheme.inkNavy,
        elevation: 0,
      ),
      body: items == null
          ? const Center(child: CircularProgressIndicator(color: AppTheme.gold))
          : ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 40), children: [
              Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: Text(
                  'Android decides what Godfident may do. Each item below shows what is really switched on right now.',
                  style: TextStyle(color: AppTheme.textSecondary),
                ),
              ),
              _healthCard(items),
              for (final p in items)
                Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppTheme.navySurface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: p.granted ? AppTheme.emerald.withValues(alpha: 0.5) : AppTheme.navyOutline),
                  ),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Icon(p.granted ? Icons.check_circle : Icons.radio_button_unchecked,
                        color: p.granted ? AppTheme.emerald : AppTheme.textMuted),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(p.title, style: const TextStyle(fontWeight: FontWeight.w700)),
                        Text('${p.feature}${p.required ? '' : ' · optional'}',
                            style: const TextStyle(fontSize: 11, color: AppTheme.goldDark)),
                        const SizedBox(height: 4),
                        Text(p.why, style: TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
                      ]),
                    ),
                    if (!p.granted)
                      TextButton(onPressed: () => _ask(p), child: const Text('Enable')),
                  ]),
                ),
            ]),
    );
  }
}
