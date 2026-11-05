import 'package:flutter_test/flutter_test.dart';

import '../../lib/models/online_video.dart';
import '../../lib/providers/online_video_provider.dart';
import '../../lib/services/online_video/cloud_online_video_gateway.dart';
import '../../lib/services/online_video/link_metadata_service.dart';
import '../../lib/services/online_video/online_video_store.dart';
import '../../lib/services/online_video/thumbnail_cache.dart';
import 'fake_gateway.dart';
import 'fake_remote.dart';

/// The app's real wiring, with in-memory stand-ins for the two ends:
/// [remote] = the Godfident server (source of truth), [local] = the phone's cache.
class Env {
  final local = FakeGateway();
  final remote = FakeRemote();
  late final gw = CloudOnlineVideoGateway(local, remote);
  late final store = OnlineVideoStore(gw);

  OnlineLibraryController controller() =>
      OnlineLibraryController(store, gw, LinkMetadataService(), OnlineThumbnailCache());

  Future<void> seed(int n) async {
    for (var i = 0; i < n; i++) {
      await store.addFromText('https://www.instagram.com/reel/CODE${i.toString().padLeft(5, '0')}/');
    }
  }
}

void main() {
  group('OnlineVideoStore (saving links)', () {
    test('saves a shared link, using the share subject as a title hint', () async {
      final e = Env();
      final out = await e.store.addFromText(
        'Watch this https://www.instagram.com/reel/C1a2B3c4D5e/?igsh=zz',
        subject: 'Amazing worship moment',
      );
      expect(out.kind, AddKind.added);
      expect(out.video!.platform, VideoPlatform.instagram);
      expect(out.video!.url, 'https://www.instagram.com/reel/C1a2B3c4D5e/');
      expect(out.video!.title, 'Amazing worship moment');
      expect(e.remote.rows, hasLength(1)); // on the server ...
      expect(e.local.rows, hasLength(1)); // ... and cached on the phone
    });

    test('a subject that is only the link again is not used as a title', () async {
      final e = Env();
      final out = await e.store.addFromText('https://youtu.be/dQw4w9WgXcQ', subject: 'https://youtu.be/dQw4w9WgXcQ');
      expect(out.video!.title, isNull);
      expect(out.video!.thumbUrl, 'https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg'); // no request needed
    });

    test('the same video shared in another form is a duplicate', () async {
      final e = Env();
      expect((await e.store.addFromText('https://youtu.be/dQw4w9WgXcQ?si=a')).kind, AddKind.added);
      final again = await e.store.addFromText('https://www.youtube.com/watch?v=dQw4w9WgXcQ&feature=share');
      expect(again.kind, AddKind.duplicate);
      expect(e.remote.rows, hasLength(1));
      expect(e.local.rows, hasLength(1));
    });

    test('text without a usable link saves nothing and explains why', () async {
      final e = Env();
      for (final t in ['', 'no link here', 'ftp://x.com/a', 'https://www.youtube.com/']) {
        final o = await e.store.addFromText(t);
        expect(o.ok, isFalse, reason: t);
        expect(OnlineVideoStore.message(o), isNotEmpty);
      }
      expect(e.remote.rows, isEmpty);
      expect(e.remote.writeCalls, 0); // nothing invalid was even sent
    });

    test('saving needs the server, not a title, thumbnail or embed', () async {
      final e = Env();
      final o = await e.store.addFromText('https://www.facebook.com/reel/9876543210');
      expect(o.kind, AddKind.added);
      expect(o.video!.thumbUrl, isNull);
      expect(o.video!.metaState, MetaState.pending);
    });

    test('offline: nothing is saved and the person is told why', () async {
      final e = Env();
      e.remote.offline = true;
      final o = await e.store.addFromText('https://youtu.be/dQw4w9WgXcQ');
      expect(o.kind, AddKind.offline);
      expect(OnlineVideoStore.message(o), contains('offline'));
      expect(e.local.rows, isEmpty);
    });

    test('signed out: nothing is saved', () async {
      final e = Env();
      e.remote.signedIn = false;
      expect((await e.store.addFromText('https://youtu.be/dQw4w9WgXcQ')).kind, AddKind.signIn);
      expect(e.remote.rows, isEmpty);
    });
  });

  group('OnlineLibraryController (pagination and lazy previews)', () {
    test('opening reads only the first page, newest first; loadMore reads the next', () async {
      final e = Env();
      await e.seed(30);
      final c = e.controller();
      await c.init();
      expect(c.state.items, hasLength(OnlineLibraryController.pageSize));
      expect(c.state.hasMore, isTrue);
      expect(c.state.total, 30);
      expect(c.state.items.first.url, contains('CODE00029')); // newest first
      expect(e.remote.listCalls, 1);

      await c.loadMore();
      expect(c.state.items, hasLength(30));
      expect(c.state.hasMore, isFalse);
      expect(e.remote.listCalls, 2);

      await c.loadMore(); // nothing more: no further request
      expect(e.remote.listCalls, 2);
      c.dispose();
    });

    test('opening the screen again soon after does not ask the server again', () async {
      final e = Env();
      await e.seed(3);
      final c = e.controller();
      await c.init();
      await c.init();
      expect(e.remote.listCalls, 1);
      await c.init(force: true); // e.g. just saved from the share menu
      expect(e.remote.listCalls, 2);
      c.dispose();
    });

    test('previews are looked up lazily, once, and never for platforms without a public lookup', () async {
      final e = Env();
      await e.seed(3);
      final c = e.controller();
      await c.init();
      expect(e.local.saveMetaCalls, 0); // opening the library asked for nothing

      final v = c.state.items.first;
      await c.ensureMeta(v); // Instagram: no oEmbed -> answered locally, no request
      expect(e.local.saveMetaCalls, 1);
      expect(c.state.items.first.metaState, MetaState.unavailable);

      await c.ensureMeta(c.state.items.first); // already answered: not asked again
      expect(e.local.saveMetaCalls, 1);
      c.dispose();
    });

    test('offline: no lookups; when internet returns the retry counter moves', () async {
      final e = Env();
      await e.seed(1);
      e.local.online = false;
      final c = e.controller();
      await c.init();
      expect(c.state.online, isFalse);
      await c.ensureMeta(c.state.items.first);
      expect(e.local.saveMetaCalls, 0);

      final tick = c.state.retryTick;
      e.local.emitOnline(true);
      await Future<void>.delayed(Duration.zero);
      expect(c.state.online, isTrue);
      expect(c.state.retryTick, tick + 1);
      c.dispose();
    });

    test('collections: move, filter, delete keeps the videos', () async {
      final e = Env();
      await e.seed(4);
      final c = e.controller();
      await c.init();
      final col = await c.createCollection('Sermons');
      expect(await c.move(c.state.items[0].id, col!.id), isTrue);
      expect(await c.move(c.state.items[1].id, col.id), isTrue);
      expect(c.state.collections.single.count, 2);
      expect(c.state.unsorted, 2);

      await c.setFilter('collection', collectionId: col.id);
      expect(c.state.items, hasLength(2));

      await c.deleteCollection(col.id);
      expect(c.state.scope, 'all');
      expect(c.state.items, hasLength(4)); // nothing was lost
      expect(c.state.collections, isEmpty);
      c.dispose();
    });

    test('renaming a collection to a name that exists is refused with a sentence', () async {
      final e = Env();
      final c = e.controller();
      await c.init();
      final a = await c.createCollection('One');
      await c.createCollection('Two');
      expect(await c.renameCollection(a!.id, 'TWO'), 'A collection with that name already exists.');
      expect(await c.renameCollection(a.id, 'Uno'), isNull);
      c.dispose();
    });

    test('removing a saved link removes only that entry, on the server too', () async {
      final e = Env();
      await e.seed(3);
      final c = e.controller();
      await c.init();
      expect(await c.remove(c.state.items.first.id), isTrue);
      expect(c.state.items, hasLength(2));
      expect(e.remote.rows, hasLength(2));
      expect(e.local.rows, hasLength(2));
      c.dispose();
    });
  });

  group('Cloud behaviour (offline, signed out, other phone)', () {
    test('a change that needs the server does nothing offline and says so', () async {
      final e = Env();
      await e.seed(2);
      final c = e.controller();
      await c.init();
      e.remote.offline = true;
      final id = c.state.items.first.id;
      expect(await c.remove(id), isFalse);
      expect(c.state.items, hasLength(2)); // still there
      expect(e.remote.rows, hasLength(2));
      expect(c.state.notice, isNotNull);
      expect(c.state.notice!.text, contains('internet'));
      c.dispose();
    });

    test('server unreachable: the copy on the phone is shown', () async {
      final e = Env();
      await e.seed(3);
      final first = e.controller();
      await first.init(); // fills the cache
      first.dispose();

      e.remote.offline = true;
      final c = e.controller();
      await c.init();
      expect(c.state.fromCache, isTrue);
      expect(c.state.items, hasLength(3));
      expect(c.state.error, isNull);

      // when the server is back, the real list replaces the copy
      e.remote.offline = false;
      e.local.emitOnline(true);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(c.state.fromCache, isFalse);
      c.dispose();
    });

    test('signed out: the cached library is NOT shown as if it belonged to the next person', () async {
      final e = Env();
      await e.seed(2);
      final first = e.controller();
      await first.init();
      first.dispose();

      e.remote.signedIn = false;
      final c = e.controller();
      await c.init();
      expect(c.state.items, isEmpty);
      expect(c.state.error, isNotNull);
      c.dispose();
    });

    test('signing out empties the screen and the cache', () async {
      final e = Env();
      await e.seed(2);
      final c = e.controller();
      await c.init();
      await c.signedOut();
      expect(c.state.items, isEmpty);
      expect(e.local.rows, isEmpty);
      expect(e.local.clearCalls, 1);
      c.dispose();
    });

    test('after a reinstall or on another phone the same account shows the same library', () async {
      final e = Env();
      await e.seed(5);
      // a brand-new phone: empty cache, same server account
      final phone2 = FakeGateway();
      final gw2 = CloudOnlineVideoGateway(phone2, e.remote);
      final c = OnlineLibraryController(OnlineVideoStore(gw2), gw2, LinkMetadataService(), OnlineThumbnailCache());
      await c.init();
      expect(c.state.items, hasLength(5));
      expect(c.state.total, 5);
      c.dispose();
    });

    test('a title the person typed comes back on another phone; looked-up titles stay on the phone', () async {
      final e = Env();
      final out = await e.store.addFromText('https://youtu.be/dQw4w9WgXcQ');
      await e.gw.rename(out.video!.id, 'My favourite');
      await e.gw.saveMeta(out.video!.id, title: 'Platform title', thumbUrl: 'https://img/x.jpg', state: MetaState.done);

      // Same phone: the page refresh keeps what the phone looked up, and the typed title wins.
      var page = await e.gw.page(offset: 0, limit: 10);
      expect(page.items.single.title, 'My favourite');
      expect(page.items.single.thumbUrl, 'https://img/x.jpg');
      expect(page.items.single.metaState, MetaState.done);

      // Other phone: only the typed title is on the server.
      final gw2 = CloudOnlineVideoGateway(FakeGateway(), e.remote);
      page = await gw2.page(offset: 0, limit: 10);
      expect(page.items.single.title, 'My favourite');
      expect(page.items.single.metaState, MetaState.pending);
    });
  });
}
