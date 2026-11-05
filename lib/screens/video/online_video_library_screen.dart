import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme.dart';
import '../../models/online_video.dart';
import '../../providers/online_video_provider.dart';
import '../../services/online_video/online_video_gateway.dart';
import '../../services/online_video/online_video_store.dart';
import 'online_video_card.dart';

/// Online videos: links to Christian videos saved from Instagram, TikTok, Facebook,
/// YouTube and others. They stay on their own platform - Godfident stores only the
/// link (on the person's Godfident account, so it is there after a reinstall or on
/// another phone) and shows them as a calm gallery. There is no feed, no suggestions
/// and nothing plays by itself.
///
/// Choosing a video opens it in its own app (Instagram, YouTube, Facebook ...), or in
/// the browser when that app is not installed. Godfident never plays it inside itself.
///
/// This is the "Online" tab of Videos ([VideoLibraryScreen]); the clips stored ON the
/// phone are the other tab.
class OnlineVideoLibraryScreen extends ConsumerStatefulWidget {
  /// Set when opened right after a link was saved from the share menu.
  final String? addedId;
  final bool wasDuplicate;

  /// Shown inside the Videos screen (which provides the title bar) instead of as a page of its own.
  final bool embedded;

  const OnlineVideoLibraryScreen({super.key, this.addedId, this.wasDuplicate = false, this.embedded = false});

  @override
  ConsumerState<OnlineVideoLibraryScreen> createState() => _OnlineVideoLibraryScreenState();
}

class _OnlineVideoLibraryScreenState extends ConsumerState<OnlineVideoLibraryScreen> with WidgetsBindingObserver {
  final _scroll = ScrollController();

  OnlineLibraryController get _ctrl => ref.read(onlineLibraryProvider.notifier);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scroll.addListener(_onScroll);
    Future.microtask(() async {
      // Opened by a share: the new link was saved a moment ago, so read the list again.
      await _ctrl.init(force: widget.addedId != null);
      if (!mounted) return;
      final id = widget.addedId;
      if (id != null) {
        final v = await ref.read(onlineVideoGatewayProvider).get(id);
        if (mounted && v != null) await _afterSave(v, duplicate: widget.wasDuplicate);
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    // Back from another app: re-check the connection so the banner and retries are right.
    if (s == AppLifecycleState.resumed) {
      _ctrl.refreshConnectivity();
    }
  }

  void _onScroll() {
    // Ordinary pagination of the person's OWN saved list: the next 24 records are read
    // from the phone's database when the end of what is shown comes near.
    if (_scroll.hasClients && _scroll.position.pixels > _scroll.position.maxScrollExtent - 500) {
      _ctrl.loadMore();
    }
  }

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  // ------------------------------------------------------------------ opening

  /// Opens the video where it lives: the platform's own app, or the browser if that app is not installed.
  /// Godfident never plays it inside itself (no WebView, no downloading).
  Future<void> _open(OnlineVideo v) async {
    final gw = ref.read(onlineVideoGatewayProvider);
    // Playing needs internet. Asked at the moment of opening, not from a stale value.
    if (!await gw.isOnline()) {
      _say('An internet connection is required to play online videos. Your saved videos are still here.');
      return;
    }
    switch (await gw.openExternal(v.url)) {
      case OpenResult.app:
        break; // the platform's app is showing it
      case OpenResult.browser:
        _say('${v.platform.label} is not installed, so the video opened in your browser.');
      case OpenResult.failed:
        _say("Couldn't open this link. It may have been removed, or no app can open it.");
    }
  }

  // ------------------------------------------------------------------ menu

  Future<void> _menu(String action, OnlineVideo v) async {
    switch (action) {
      case 'open':
        await _open(v);
      case 'move':
        await _collectionSheet(v, title: 'Move to a collection');
      case 'rename':
        await _rename(v);
      case 'refresh':
        if (!ref.read(onlineLibraryProvider).online) {
          _say('Connect to the internet to refresh the preview.');
        } else {
          await _ctrl.refreshPreview(v);
        }
      case 'remove':
        if (await _confirm('Remove this video?', 'Only the saved link is removed from Godfident. The video stays where it is online.', 'Remove')) {
          if (await _ctrl.remove(v.id)) _say('Removed.');
        }
    }
  }

  Future<bool> _confirm(String title, String body, String action) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(action, style: const TextStyle(color: AppTheme.danger))),
        ],
      ),
    );
    return r == true;
  }

  Future<String?> _askText(String title, {String initial = '', String hint = '', String action = 'Save'}) async {
    final c = TextEditingController(text: initial);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: c,
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(hintText: hint),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(action)),
        ],
      ),
    );
    final text = c.text;
    c.dispose();
    return ok == true ? text : null;
  }

  Future<void> _rename(OnlineVideo v) async {
    final t = await _askText('Rename', initial: v.title ?? '', hint: v.displayTitle);
    if (t != null) await _ctrl.rename(v.id, t);
  }

  // ------------------------------------------------------------------ adding

  /// Paste-a-link dialog. Stays open and explains the problem when the text has no usable link.
  Future<void> _addDialog() async {
    final c = TextEditingController();
    String? error;
    final saved = await showDialog<AddOutcome>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Add a video link'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(
              controller: c,
              autofocus: true,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: InputDecoration(
                hintText: 'Paste a link',
                suffixIcon: IconButton(
                  tooltip: 'Paste',
                  icon: const Icon(Icons.content_paste),
                  onPressed: () async {
                    final d = await Clipboard.getData(Clipboard.kTextPlain);
                    if (d?.text != null) setD(() => c.text = d!.text!.trim());
                  },
                ),
              ),
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(error!, style: const TextStyle(color: AppTheme.danger, fontSize: 12.5)),
              ),
            const SizedBox(height: 8),
            Text(
              'Tip: in Instagram, TikTok, Facebook or YouTube tap Share and choose Godfident.',
              style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            TextButton(
              onPressed: () async {
                final out = await _ctrl.addFromText(c.text);
                if (out.ok) {
                  if (ctx.mounted) Navigator.pop(ctx, out);
                } else {
                  setD(() => error = OnlineVideoStore.message(out));
                }
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    c.dispose();
    if (saved != null && saved.video != null && mounted) {
      await _afterSave(saved.video!, duplicate: saved.kind == AddKind.duplicate);
    }
  }

  /// After a link was saved (here or from the share menu): say so, and offer - never force - a collection.
  Future<void> _afterSave(OnlineVideo v, {required bool duplicate}) async {
    await _collectionSheet(
      v,
      title: duplicate ? 'Already in your Online videos' : 'Saved to Online videos',
      subtitle: v.collectionId == null ? 'Add it to a collection? (optional)' : 'It is already in a collection. Move it?',
      skipLabel: 'Done',
    );
  }

  Future<void> _collectionSheet(OnlineVideo v, {required String title, String? subtitle, String skipLabel = 'Cancel'}) async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.navySurface,
      isScrollControlled: true,
      builder: (ctx) => Consumer(builder: (ctx, ref, _) {
        final st = ref.watch(onlineLibraryProvider);
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.7),
            child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 16, 16, 12), children: [
              Text(title, style: const TextStyle(fontFamily: 'Lora', fontSize: 18, fontWeight: FontWeight.bold)),
              if (subtitle != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(subtitle, style: TextStyle(color: AppTheme.textSecondary)),
                ),
              const SizedBox(height: 8),
              for (final c in st.collections)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(v.collectionId == c.id ? Icons.folder : Icons.folder_outlined, color: AppTheme.goldDark),
                  title: Text(c.name),
                  trailing: Text('${c.count}', style: TextStyle(color: AppTheme.textMuted)),
                  onTap: () async {
                    Navigator.pop(ctx);
                    if (await _ctrl.move(v.id, c.id)) _say('Added to ${c.name}.');
                  },
                ),
              if (v.collectionId != null)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.folder_off_outlined, color: AppTheme.textMuted),
                  title: const Text('Take out of its collection'),
                  onTap: () async {
                    Navigator.pop(ctx);
                    await _ctrl.move(v.id, null);
                  },
                ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.create_new_folder_outlined, color: AppTheme.goldDark),
                title: const Text('New collection…'),
                onTap: () async {
                  final name = await _askText('New collection', hint: 'e.g. Sermons, Worship, Testimonies', action: 'Create');
                  if (name == null || name.trim().isEmpty) return;
                  final made = await _ctrl.createCollection(name);
                  if (made == null) return; // the reason was shown
                  if (ctx.mounted) Navigator.pop(ctx);
                  if (await _ctrl.move(v.id, made.id)) _say('Added to ${made.name}.');
                },
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(onPressed: () => Navigator.pop(ctx), child: Text(skipLabel)),
              ),
            ]),
          ),
        );
      }),
    );
  }

  Future<void> _manageCollection(OnlineCollection c) async {
    final act = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppTheme.navySurface,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(title: Text(c.name, style: const TextStyle(fontWeight: FontWeight.w700))),
          ListTile(leading: const Icon(Icons.edit_outlined), title: const Text('Rename'), onTap: () => Navigator.pop(ctx, 'rename')),
          ListTile(
            leading: const Icon(Icons.delete_outline, color: AppTheme.danger),
            title: const Text('Delete collection'),
            subtitle: const Text('The videos stay saved.'),
            onTap: () => Navigator.pop(ctx, 'delete'),
          ),
        ]),
      ),
    );
    if (act == 'rename') {
      final name = await _askText('Rename collection', initial: c.name);
      if (name != null && name.trim().isNotEmpty) {
        final problem = await _ctrl.renameCollection(c.id, name);
        if (problem != null && problem.isNotEmpty) _say(problem);
      }
    } else if (act == 'delete') {
      if (await _confirm('Delete "${c.name}"?', 'The videos stay in your Online videos. Only the collection is removed.', 'Delete')) {
        await _ctrl.deleteCollection(c.id);
      }
    }
  }

  // ------------------------------------------------------------------ UI

  @override
  Widget build(BuildContext context) {
    final st = ref.watch(onlineLibraryProvider);
    // Offline / signed-out / server messages from the controller (one snackbar per message).
    ref.listen<LibraryNotice?>(onlineLibraryProvider.select((x) => x.notice), (prev, next) {
      if (next != null && next.seq != prev?.seq) _say(next.text);
    });
    final body = Column(children: [
      if (!st.online) _offlineBanner() else if (st.fromCache) _cacheBanner(),
      if (st.pending > 0) _pendingBanner(st.pending),
      _collectionBar(st),
      Expanded(child: _content(st)),
    ]);
    final fab = FloatingActionButton.extended(
      backgroundColor: AppTheme.gold,
      foregroundColor: AppTheme.inkNavy,
      shape: const StadiumBorder(),
      onPressed: _addDialog,
      icon: const Icon(Icons.add_link),
      label: const Text('Add link', style: TextStyle(fontWeight: FontWeight.w700)),
    );
    return Scaffold(
      backgroundColor: AppTheme.navy,
      // Inside Videos the title bar belongs to that screen.
      appBar: widget.embedded
          ? null
          : AppBar(
              title: const Text('Online videos'),
              backgroundColor: AppTheme.navy,
              foregroundColor: AppTheme.ink,
              elevation: 0,
            ),
      floatingActionButton: fab,
      body: body,
    );
  }

  Widget _infoBanner(IconData icon, String text) => Container(
        width: double.infinity,
        margin: const EdgeInsets.fromLTRB(16, 4, 16, 4),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: AppTheme.navyVariant,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppTheme.navyOutline),
        ),
        child: Row(children: [
          Icon(icon, size: 18, color: AppTheme.textSecondary),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: TextStyle(fontSize: 12.5, color: AppTheme.textSecondary))),
        ]),
      );

  /// The server could not be reached, so the list is the copy kept on this phone.
  Widget _cacheBanner() => _infoBanner(
        Icons.cloud_sync_outlined,
        'Showing the copy saved on this phone. It updates when Godfident can reach the internet.',
      );

  Widget _pendingBanner(int n) => _infoBanner(
        Icons.schedule_send_outlined,
        n == 1
            ? '1 shared link is waiting. It is saved to your account once you are signed in and online.'
            : '$n shared links are waiting. They are saved to your account once you are signed in and online.',
      );

  Widget _offlineBanner() => _infoBanner(
        Icons.cloud_off_outlined,
        'You are offline. Your saved videos are here, but playing them needs the internet.',
      );

  Widget _collectionBar(OnlineLibraryState st) {
    Widget chip(String label, bool selected, VoidCallback onTap, {VoidCallback? onLong}) => Padding(
          padding: const EdgeInsets.only(right: 8),
          child: GestureDetector(
            onLongPress: onLong,
            child: ChoiceChip(
              label: Text(label),
              selected: selected,
              showCheckmark: false,
              selectedColor: AppTheme.goldLight,
              backgroundColor: AppTheme.navySurface,
              side: BorderSide(color: selected ? AppTheme.goldLight : AppTheme.navyOutline),
              labelStyle: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: selected ? AppTheme.inkNavy : AppTheme.textPrimary),
              onSelected: (_) => onTap(),
            ),
          ),
        );
    return SizedBox(
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
        children: [
          chip('All (${st.totalAll})', st.scope == 'all', () => _ctrl.setFilter('all')),
          if (st.collections.isNotEmpty) chip('Not sorted (${st.unsorted})', st.scope == 'none', () => _ctrl.setFilter('none')),
          for (final c in st.collections)
            chip('${c.name} (${c.count})', st.scope == 'collection' && st.collectionId == c.id,
                () => _ctrl.setFilter('collection', collectionId: c.id),
                onLong: () => _manageCollection(c)),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ActionChip(
              avatar: const Icon(Icons.add, size: 16),
              label: const Text('Collection'),
              backgroundColor: AppTheme.navySurface,
              side: BorderSide(color: AppTheme.navyOutline),
              labelStyle: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.textPrimary),
              onPressed: () async {
                final name = await _askText('New collection', hint: 'e.g. Sermons, Worship, Testimonies', action: 'Create');
                if (name != null && name.trim().isNotEmpty) {
                  await _ctrl.createCollection(name); // a failure is explained by the notice below
                }
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _content(OnlineLibraryState st) {
    if (st.loading && st.items.isEmpty) {
      return const Center(child: CircularProgressIndicator(color: AppTheme.gold));
    }
    if (st.error != null && st.items.isEmpty) {
      return _message(
        icon: Icons.error_outline,
        title: 'Could not open your videos',
        body: st.error!,
        action: OutlinedButton(onPressed: _ctrl.reload, child: const Text('Try again')),
      );
    }
    if (st.items.isEmpty) {
      return st.totalAll == 0 ? _emptyLibrary() : _emptyFilter();
    }
    return RefreshIndicator(
      color: AppTheme.gold,
      onRefresh: _ctrl.reload,
      child: CustomScrollView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        cacheExtent: 200, // build only slightly beyond the screen: cards load their picture when built
        slivers: [
          SliverToBoxAdapter(child: _header()),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            sliver: SliverGrid(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 240,
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                childAspectRatio: 0.84,
              ),
              delegate: SliverChildBuilderDelegate(
                (ctx, i) {
                  final v = st.items[i];
                  return OnlineVideoCard(
                    key: ValueKey(v.id),
                    video: v,
                    onOpen: () => _open(v),
                    onMenu: (a) => _menu(a, v),
                  );
                },
                childCount: st.items.length,
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
              child: Center(
                child: st.loadingMore
                    ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.gold))
                    : st.hasMore
                        ? TextButton(onPressed: _ctrl.loadMore, child: const Text('Show more'))
                        : Text('${st.total} saved', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _header() => Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: Text(
          'Links to videos on their own platforms. Nothing is downloaded, and nothing plays after the one you choose.',
          style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.35),
        ),
      );

  Widget _emptyLibrary() => _message(
        icon: Icons.ondemand_video_outlined,
        title: 'Save videos worth coming back to',
        body: 'Found something good on Instagram, TikTok, Facebook or YouTube? Tap Share, choose Godfident, and it is kept here '
            '— without the feed. You can also paste a link.',
        action: FilledButton.icon(onPressed: _addDialog, icon: const Icon(Icons.add_link), label: const Text('Paste a link')),
      );

  Widget _emptyFilter() => _message(
        icon: Icons.folder_open_outlined,
        title: 'Nothing here yet',
        body: 'No videos in this collection. Use a video’s menu to move it here.',
        action: OutlinedButton(onPressed: () => _ctrl.setFilter('all'), child: const Text('Show all')),
      );

  Widget _message({required IconData icon, required String title, required String body, Widget? action}) => ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const SizedBox(height: 40),
          Icon(icon, size: 52, color: AppTheme.goldDark),
          const SizedBox(height: 14),
          Text(title,
              textAlign: TextAlign.center,
              style: TextStyle(fontFamily: 'Lora', fontSize: 20, fontWeight: FontWeight.bold, color: AppTheme.ink)),
          const SizedBox(height: 8),
          Text(body, textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textSecondary, height: 1.4)),
          if (action != null) ...[const SizedBox(height: 18), Center(child: action)],
        ],
      );
}
