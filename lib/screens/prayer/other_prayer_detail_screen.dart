import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/theme.dart';
import '../../models/prayer.dart';
import '../../providers/other_prayers_provider.dart';
import '../../providers/remaining_providers.dart' show prayerRepositoryProvider;
import '../../services/prayer_vault.dart';
import '../../widgets/common/app_widgets.dart';
import 'prayer_key_panel.dart';
import 'prayer_ui.dart';

/// One prayer that I keep for someone else: who, what, and whether God has
/// answered it yet. Opened from the "Other people’s prayers" list.
class OtherPrayerDetailScreen extends ConsumerWidget {
  final int id;
  const OtherPrayerDetailScreen({super.key, required this.id});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(otherPrayerListProvider);
    final notifier = ref.read(otherPrayerListProvider.notifier);

    if (async.hasError && async.error is PrayersLocked) {
      // The key timed out while this page was open: ask for it again right here.
      return Scaffold(
        backgroundColor: AppTheme.navy,
        appBar: AppBar(backgroundColor: Colors.transparent),
        body: SingleChildScrollView(child: PrayerKeyPanel(onUnlocked: () => notifier.unlocked())),
      );
    }

    return async.when(
      loading: () => Scaffold(backgroundColor: AppTheme.navy, appBar: AppBar(), body: const ShimmerList()),
      error: (e, _) => Scaffold(
        backgroundColor: AppTheme.navy,
        appBar: AppBar(),
        body: ErrorView(message: friendlyError(e), onRetry: () => notifier.load()),
      ),
      data: (prayers) {
        final matches = prayers.where((p) => p.id == id);
        if (matches.isEmpty) {
          return Scaffold(
            backgroundColor: AppTheme.navy,
            appBar: AppBar(backgroundColor: Colors.transparent),
            body: const Center(child: Text('This prayer is no longer in your list.')),
          );
        }
        return _body(context, ref, matches.first);
      },
    );
  }

  Widget _body(BuildContext context, WidgetRef ref, Prayer p) {
    final color = statusColor(p);
    final first = p.personName.trim().split(RegExp(r'\s+')).first;

    return Scaffold(
      backgroundColor: AppTheme.navy,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: Text(p.personName, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: 'Edit',
            icon: const Icon(Icons.edit, color: AppTheme.gold),
            onPressed: () async {
              await context.push('/prayer/others/${p.id}/edit');
              ref.read(otherPrayerListProvider.notifier).load();
            },
          ),
          PopupMenuButton<String>(
            onSelected: (v) {
              if (v == 'delete') _delete(context, ref, p);
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'delete', child: Text('Delete', style: TextStyle(color: Colors.red))),
            ],
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
        children: [
          // Who it is for
          Row(children: [
            CircleAvatar(
              radius: 28,
              backgroundColor: color.withValues(alpha: 0.16),
              child: Text(initialOf(p.personName),
                  style: TextStyle(fontFamily: 'Lora', fontWeight: FontWeight.bold, fontSize: 24, color: color)),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('PRAYER FOR',
                    style: TextStyle(fontSize: 10.5, letterSpacing: 1.2, fontWeight: FontWeight.w700, color: AppTheme.textMuted)),
                Text(p.personName,
                    style: TextStyle(fontFamily: 'Lora', fontSize: 22, fontWeight: FontWeight.bold, color: AppTheme.ink)),
              ]),
            ),
          ]),
          const SizedBox(height: 16),

          // Answered / unanswered: a full-width banner, impossible to miss.
          _statusBanner(p, first),
          const SizedBox(height: 18),

          Text(p.title, style: TextStyle(fontFamily: 'Lora', fontSize: 20, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
          const SizedBox(height: 4),
          Text(
            [
              _cap(p.prayerType),
              if (prayerDate(p.createdAt).isNotEmpty) 'Added ${prayerDate(p.createdAt)}',
            ].join(' · '),
            style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
          ),
          const GoldDivider(),
          Text('DETAILS',
              style: TextStyle(fontSize: 10.5, letterSpacing: 1.2, fontWeight: FontWeight.w700, color: AppTheme.textMuted)),
          const SizedBox(height: 8),
          Text(p.content, style: Theme.of(context).textTheme.bodyLarge?.copyWith(height: 1.7)),
          if (p.scripture.isNotEmpty) ...[
            const SizedBox(height: 16),
            Row(children: [
              const Icon(Icons.menu_book_outlined, color: AppTheme.gold, size: 16),
              const SizedBox(width: 8),
              Expanded(child: Text(p.scripture, style: const TextStyle(color: AppTheme.gold, fontSize: 13))),
            ]),
          ],
          if (p.isAnswered && p.answeredNote.isNotEmpty) ...[
            const GoldDivider(),
            const Text('HOW GOD ANSWERED',
                style: TextStyle(fontSize: 10.5, letterSpacing: 1.2, fontWeight: FontWeight.w700, color: AppTheme.emerald)),
            const SizedBox(height: 8),
            Text(p.answeredNote,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: AppTheme.emerald, fontStyle: FontStyle.italic, height: 1.6)),
          ],
          const GoldDivider(),

          if (!p.isAnswered)
            Row(children: [
              Expanded(
                child: ElevatedButton.icon(
                  icon: const Icon(Icons.check, size: 16),
                  label: const Text('Mark answered'),
                  style: ElevatedButton.styleFrom(backgroundColor: AppTheme.emerald, foregroundColor: Colors.white),
                  onPressed: () => _markAnswered(context, ref, p),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.volunteer_activism, size: 16, color: AppTheme.gold),
                  label: Text('Pray for $first', overflow: TextOverflow.ellipsis, style: const TextStyle(color: AppTheme.gold)),
                  style: OutlinedButton.styleFrom(side: const BorderSide(color: AppTheme.gold)),
                  onPressed: () => _pray(context, ref, p),
                ),
              ),
            ])
          else
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                icon: const Icon(Icons.undo, size: 16),
                label: const Text('Mark as unanswered again'),
                onPressed: () => _reopen(context, ref, p),
              ),
            ),
          const SizedBox(height: 14),
          Center(
            child: Text('Prayed ${p.timesPrayed} time${p.timesPrayed == 1 ? '' : 's'}',
                style: Theme.of(context).textTheme.bodySmall),
          ),
        ],
      ),
    );
  }

  Widget _statusBanner(Prayer p, String first) {
    final answered = p.isAnswered;
    final color = statusColor(p);
    final date = prayerDate(p.answeredAt);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: answered ? 0.16 : 0.10),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color, width: 1.4),
      ),
      child: Row(children: [
        Icon(answered ? Icons.check_circle : Icons.hourglass_top_rounded, size: 30, color: color),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(answered ? 'ANSWERED' : 'UNANSWERED',
                style: TextStyle(fontSize: 13, letterSpacing: 1, fontWeight: FontWeight.w800, color: color)),
            const SizedBox(height: 2),
            Text(
              answered
                  ? (date.isEmpty ? 'God answered this prayer. Praise Him!' : 'God answered this on $date. Praise Him!')
                  : 'Still waiting. Keep praying for $first.',
              style: TextStyle(fontSize: 13, color: AppTheme.textSecondary),
            ),
          ]),
        ),
      ]),
    );
  }

  static String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

  Future<void> _pray(BuildContext context, WidgetRef ref, Prayer p) async {
    final messenger = ScaffoldMessenger.of(context);
    final notifier = ref.read(otherPrayerListProvider.notifier);
    try {
      await ref.read(prayerRepositoryProvider).logPrayer(p.id);
      await notifier.load();
      messenger.showSnackBar(const SnackBar(content: Text('Amen. Prayer recorded.')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(friendlyError(e))));
    }
  }

  Future<void> _reopen(BuildContext context, WidgetRef ref, Prayer p) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(otherPrayerListProvider.notifier).reopen(p.id);
      messenger.showSnackBar(const SnackBar(content: Text('Moved back to unanswered.')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(friendlyError(e))));
    }
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, Prayer p) async {
    final navigator = GoRouter.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final notifier = ref.read(otherPrayerListProvider.notifier);
    // Buttons close the dialog with the DIALOG's own context (d), as elsewhere in the app.
    final confirm = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Delete prayer'),
        content: Text('Remove this prayer for ${p.personName}?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(d, true), child: const Text('Delete', style: TextStyle(color: Colors.red))),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      await notifier.delete(p.id);
      if (navigator.canPop()) navigator.pop();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(friendlyError(e))));
    }
  }

  Future<void> _markAnswered(BuildContext context, WidgetRef ref, Prayer p) async {
    final messenger = ScaffoldMessenger.of(context);
    final notifier = ref.read(otherPrayerListProvider.notifier);
    final noteCtrl = TextEditingController();
    final note = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        backgroundColor: AppTheme.navySurface,
        title: const Text('Praise God!'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('How did God answer this prayer for ${p.personName}?'),
            const SizedBox(height: 12),
            TextField(
              controller: noteCtrl,
              maxLines: 3,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(hintText: 'What happened (optional)'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(minimumSize: const Size(0, 44)),
            onPressed: () => Navigator.pop(d, noteCtrl.text.trim()),
            child: const Text('Mark answered'),
          ),
        ],
      ),
    );
    if (note == null) return; // Cancel, or tapped outside
    try {
      await notifier.markAnswered(p.id, note: note);
      messenger.showSnackBar(const SnackBar(content: Text('Praise God! Marked as answered.')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(friendlyError(e))));
    }
  }
}
