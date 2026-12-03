import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/theme.dart';
import '../../models/prayer.dart';
import '../../providers/other_prayers_provider.dart';
import '../../services/prayer_vault.dart';
import '../../widgets/common/app_widgets.dart';
import 'prayer_key_panel.dart';
import 'prayer_ui.dart';

/// "Other people’s prayers": every prayer I keep for someone else, as a list.
/// Tapping a row opens that prayer’s own detail page. The whole page is behind
/// the Website Protection Key, and locks again when I leave or close the app.
class OtherPrayersScreen extends ConsumerStatefulWidget {
  const OtherPrayersScreen({super.key});

  @override
  ConsumerState<OtherPrayersScreen> createState() => _OtherPrayersScreenState();
}

enum _Tab { unanswered, answered, all }

class _OtherPrayersScreenState extends ConsumerState<OtherPrayersScreen> with WidgetsBindingObserver {
  _Tab _tab = _Tab.unanswered;
  String _query = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    PrayerVault.instance.lock(); // leaving the page locks it again
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    // Same behaviour as the protected website list: leaving the app locks it.
    if (s == AppLifecycleState.paused) ref.read(otherPrayerListProvider.notifier).lockNow();
  }

  Future<void> _add() async {
    await context.push('/prayer/others/new');
    if (!mounted) return;
    ref.read(otherPrayerListProvider.notifier).load();
  }

  Future<void> _open(Prayer p) async {
    await context.push('/prayer/others/${p.id}');
    if (!mounted) return;
    ref.read(otherPrayerListProvider.notifier).load();
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(otherPrayerListProvider);
    final locked = async.hasError && async.error is PrayersLocked;

    return Scaffold(
      backgroundColor: AppTheme.navy,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: Text('Other people’s prayers',
            style: TextStyle(fontFamily: 'Lora', fontSize: 21, fontWeight: FontWeight.bold, color: AppTheme.ink)),
        actions: [
          if (!locked && async.hasValue)
            IconButton(
              tooltip: 'Lock now',
              icon: const Icon(Icons.lock_outline, color: AppTheme.goldDark),
              onPressed: () => ref.read(otherPrayerListProvider.notifier).lockNow(),
            ),
        ],
      ),
      floatingActionButton: (!locked && async.hasValue)
          ? FloatingActionButton.extended(
              backgroundColor: AppTheme.gold,
              foregroundColor: AppTheme.inkNavy,
              shape: const StadiumBorder(),
              onPressed: _add,
              icon: const Icon(Icons.person_add_alt_1),
              label: const Text('Add a prayer', style: TextStyle(fontWeight: FontWeight.w700)),
            )
          : null,
      body: locked
          ? SingleChildScrollView(
              child: PrayerKeyPanel(onUnlocked: () => ref.read(otherPrayerListProvider.notifier).unlocked()),
            )
          : async.when(
              loading: () => const ShimmerList(),
              error: (e, _) => ErrorView(
                message: friendlyError(e),
                onRetry: () => ref.read(otherPrayerListProvider.notifier).load(),
              ),
              data: _content,
            ),
    );
  }

  Widget _content(List<Prayer> all) {
    final waiting = all.where((p) => !p.isAnswered).toList();
    final answered = all.where((p) => p.isAnswered).toList();

    final q = _query.trim().toLowerCase();
    bool hit(Prayer p) =>
        q.isEmpty ||
        p.personName.toLowerCase().contains(q) ||
        p.title.toLowerCase().contains(q) ||
        p.content.toLowerCase().contains(q);

    final showWaiting = _tab != _Tab.answered ? waiting.where(hit).toList() : <Prayer>[];
    final showAnswered = _tab != _Tab.unanswered ? answered.where(hit).toList() : <Prayer>[];

    return RefreshIndicator(
      color: AppTheme.gold,
      onRefresh: () => ref.read(otherPrayerListProvider.notifier).load(),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 110),
        children: [
          Row(children: [
            Expanded(child: _tabTile(_Tab.unanswered, Icons.hourglass_top_rounded, 'Unanswered', waiting.length, AppTheme.goldDark)),
            const SizedBox(width: 10),
            Expanded(child: _tabTile(_Tab.answered, Icons.check_circle, 'Answered', answered.length, AppTheme.emerald)),
            const SizedBox(width: 10),
            Expanded(child: _tabTile(_Tab.all, Icons.list_alt_rounded, 'All', all.length, AppTheme.textSecondary)),
          ]),
          const SizedBox(height: 14),
          TextField(
            onChanged: (v) => setState(() => _query = v),
            decoration: const InputDecoration(
              hintText: 'Search by name or prayer',
              prefixIcon: Icon(Icons.search),
              isDense: true,
            ),
          ),
          const SizedBox(height: 16),
          if (all.isEmpty)
            _empty(
              icon: Icons.groups_2_outlined,
              title: 'No one here yet',
              body: 'Write down the people you promised to pray for, and what they asked. '
                  'You will see their requests here, and can mark each one when God answers.',
              action: true,
            )
          else if (showWaiting.isEmpty && showAnswered.isEmpty)
            _empty(
              icon: _tab == _Tab.answered ? Icons.celebration_outlined : Icons.search_off,
              title: q.isNotEmpty
                  ? 'Nothing matches “$_query”'
                  : _tab == _Tab.answered
                      ? 'No answered prayers yet'
                      : 'No unanswered prayers',
              body: q.isNotEmpty
                  ? 'Try another name or word.'
                  : _tab == _Tab.answered
                      ? 'Keep praying. When God answers, open the prayer and mark it answered.'
                      : 'Every prayer here has been answered. Praise God!',
              action: false,
            )
          else ...[
            if (showWaiting.isNotEmpty) ...[
              if (_tab == _Tab.all) _sectionHeader('WAITING FOR AN ANSWER', showWaiting.length, AppTheme.goldDark),
              for (final p in showWaiting) _row(p),
            ],
            if (showAnswered.isNotEmpty) ...[
              if (_tab == _Tab.all) _sectionHeader('ANSWERED', showAnswered.length, AppTheme.emerald),
              for (final p in showAnswered) _row(p),
            ],
          ],
        ],
      ),
    );
  }

  Widget _sectionHeader(String label, int n, Color color) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 6, 4, 10),
        child: Row(children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 8),
          Text('$label · $n',
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, letterSpacing: 1, color: color)),
        ]),
      );

  Widget _tabTile(_Tab tab, IconData icon, String label, int n, Color color) {
    final on = _tab == tab;
    return GestureDetector(
      onTap: () => setState(() => _tab = tab),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          color: on ? color.withValues(alpha: 0.14) : AppTheme.navySurface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: on ? color : AppTheme.navyOutline, width: on ? 1.6 : 1),
        ),
        child: Column(children: [
          Icon(icon, size: 19, color: color),
          const SizedBox(height: 4),
          Text('$n', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17, color: AppTheme.ink)),
          Text(label, style: TextStyle(fontSize: 11, fontWeight: on ? FontWeight.w700 : FontWeight.w500, color: AppTheme.textSecondary)),
        ]),
      ),
    );
  }

  /// One prayer as a list row: coloured edge + avatar + name, title, status.
  Widget _row(Prayer p) {
    final color = statusColor(p);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: p.isAnswered ? Color.alphaBlend(AppTheme.emerald.withValues(alpha: 0.07), AppTheme.navySurface) : AppTheme.navySurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.isAnswered ? AppTheme.emerald.withValues(alpha: 0.45) : AppTheme.navyOutline),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(15),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () => _open(p),
            child: IntrinsicHeight(
              child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Container(width: 5, color: color),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 12, 8, 12),
                    child: Row(children: [
                      CircleAvatar(
                        radius: 21,
                        backgroundColor: color.withValues(alpha: 0.16),
                        child: Text(initialOf(p.personName),
                            style: TextStyle(fontFamily: 'Lora', fontWeight: FontWeight.bold, fontSize: 18, color: color)),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(p.personName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontFamily: 'Lora', fontSize: 16, fontWeight: FontWeight.bold, color: AppTheme.textPrimary)),
                          const SizedBox(height: 2),
                          Text(p.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: AppTheme.textPrimary)),
                          const SizedBox(height: 2),
                          Text(p.content,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12.5, color: AppTheme.textSecondary)),
                          const SizedBox(height: 8),
                          Row(children: [
                            PrayerStatusPill(prayer: p),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                p.isAnswered && prayerDate(p.answeredAt).isNotEmpty
                                    ? prayerDate(p.answeredAt)
                                    : 'Prayed ${p.timesPrayed}×',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                              ),
                            ),
                          ]),
                        ]),
                      ),
                      Icon(Icons.chevron_right, color: AppTheme.textMuted),
                    ]),
                  ),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _empty({required IconData icon, required String title, required String body, required bool action}) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(22),
        decoration: BoxDecoration(
          color: AppTheme.navySurface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: AppTheme.navyOutline),
        ),
        child: Column(children: [
          Icon(icon, size: 40, color: AppTheme.goldDark),
          const SizedBox(height: 12),
          Text(title,
              textAlign: TextAlign.center,
              style: TextStyle(fontFamily: 'Lora', fontSize: 19, fontWeight: FontWeight.bold, color: AppTheme.ink)),
          const SizedBox(height: 8),
          Text(body, textAlign: TextAlign.center, style: TextStyle(fontSize: 13.5, height: 1.45, color: AppTheme.textSecondary)),
          if (action) ...[
            const SizedBox(height: 16),
            ElevatedButton.icon(
              onPressed: _add,
              style: ElevatedButton.styleFrom(backgroundColor: AppTheme.gold, foregroundColor: AppTheme.inkNavy),
              icon: const Icon(Icons.person_add_alt_1, size: 18),
              label: const Text('Add a prayer'),
            ),
          ],
        ]),
      );
}
