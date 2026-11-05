import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';

import '../../models/online_video.dart';
import 'online_video_gateway.dart';
import 'online_video_remote.dart';
import 'video_link.dart';

/// The gateway the app uses: the Godfident server is the source of truth, the phone's database is a cache.
///
/// READING  A page is asked from the server (one page at a time, `limit`/`offset`), stored in the cache and
///          returned together with the title / thumbnail the phone already knows. If the server cannot be
///          reached the same page is read from the cache instead ([VideoPage.fromCache] is true).
///          Scrolling through records that are already loaded makes no request at all; a request is made
///          only when the list needs its next page.
/// WRITING  Saving, removing, renaming and moving need the server: the change is made there first and only
///          then in the cache, so the two never disagree. Without internet a [CloudException] explains why.
/// LOCAL    Titles and thumbnails (regenerable) and shares waiting to be saved are handled by the cache alone.
class CloudOnlineVideoGateway implements OnlineVideoGateway {
  CloudOnlineVideoGateway(this._local, this._remote);

  final OnlineVideoGateway _local;
  final OnlineVideoRemote _remote;

  /// Collections the cache is known to contain. A video can only be filed in a collection the cache has.
  final Set<String> _knownCollections = {};

  /// SharedPreferences flag: links that were saved on this phone BEFORE accounts existed have been sent to the account.
  static const _legacyUploadedKey = 'online_videos_local_links_uploaded_v1';
  bool _legacyDone = false;
  bool _legacyBusy = false;

  @override
  Stream<void> get sharePokes => _local.sharePokes;

  @override
  Stream<bool> get connectivity => _local.connectivity;

  // ------------------------------------------------------------------ reading

  @override
  Future<VideoPage> page({required int offset, required int limit, String scope = 'all', String? collectionId}) async {
    final RemotePage r;
    try {
      var first = await _remote.list(offset: offset, limit: limit, scope: scope, collectionId: collectionId);
      // The server answered, so it is the right moment to send up links that only exist on this phone (saved
      // before online storage existed). Without this they would stay in the phone's database but never be shown,
      // because the list on screen is always the server's. Once, per phone; safe to repeat (the server de-duplicates).
      if (offset == 0 && await _uploadPhoneOnlyLinks()) {
        first = await _remote.list(offset: offset, limit: limit, scope: scope, collectionId: collectionId);
      }
      r = first;
    } on CloudException catch (e) {
      // Not signed in: never show a cached library as if it belonged to whoever is signed in next.
      if (e.problem == CloudProblem.signIn) rethrow;
      final cached = await _local.page(offset: offset, limit: limit, scope: scope, collectionId: collectionId);
      return VideoPage(items: cached.items, hasMore: cached.hasMore, total: cached.total, fromCache: true);
    }
    await _ensureCollections(r.items.map((v) => v.collectionId));
    final items = await _local.upsertRemote(r.items);
    return VideoPage(items: items, hasMore: offset + r.items.length < r.count, total: r.count);
  }

  @override
  Future<OnlineVideo?> get(String id) => _local.get(id);

  @override
  Future<CollectionList> collections() async {
    try {
      final r = await _remote.collections();
      await _local.syncCollections(r.collections);
      _knownCollections
        ..clear()
        ..addAll(r.collections.map((c) => c.id));
      return CollectionList(collections: r.collections, total: r.total, unsorted: r.unsorted);
    } on CloudException catch (e) {
      if (e.problem == CloudProblem.signIn) rethrow;
      return _local.collections();
    }
  }

  /// Sends the links (and collections) that exist only on this phone to the signed-in account, oldest first.
  /// Returns true when at least one link was sent, so the caller re-reads the server's list.
  ///
  /// The flag is set only when every link was either accepted or refused for good (for example the library is
  /// full). If the server or the internet fails half-way nothing is marked, and the next load continues; links
  /// already sent come back as duplicates, so nothing is saved twice. Never throws.
  Future<bool> _uploadPhoneOnlyLinks() async {
    if (_legacyDone || _legacyBusy) return false;
    _legacyBusy = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_legacyUploadedKey) == true) {
        _legacyDone = true;
        return false;
      }

      // Everything the phone holds, read a page at a time from the local cache.
      final local = <OnlineVideo>[];
      for (var offset = 0;;) {
        final p = await _local.page(offset: offset, limit: 100, scope: 'all');
        local.addAll(p.items);
        offset += p.items.length;
        if (!p.hasMore || p.items.isEmpty) break;
      }
      final cols = (await _local.collections()).collections;

      // Collections first. The server may answer with an existing collection of the same name (another id).
      final colMap = <String, String>{};
      for (final c in cols) {
        try {
          final made = await _remote.createCollection(c.id, c.name);
          colMap[c.id] = made.id;
        } on CloudException catch (e) {
          if (e.problem != CloudProblem.rejected) return false; // offline / sign-in / server: try again later
        }
      }

      var sent = false;
      for (final v in local.reversed) {
        final key = VideoLinkParser.parseText(v.url).link?.key ?? '';
        try {
          final r = await _remote.create(
            id: v.id,
            url: v.url,
            key: key,
            platform: v.platform.id,
            collectionId: v.collectionId == null ? null : colMap[v.collectionId],
          );
          if (!r.duplicate) sent = true;
          // A title the person typed on this phone is theirs: keep it.
          if (v.titleEdited && (v.title ?? '').trim().isNotEmpty) {
            await _remote.update(r.video.id, customTitle: v.title!.trim());
          }
        } on CloudException catch (e) {
          if (e.problem != CloudProblem.rejected) return false; // offline / sign-in / server: try again later
          // Refused for good: do not keep trying this one.
        }
      }

      await prefs.setBool(_legacyUploadedKey, true);
      _legacyDone = true;
      return sent;
    } catch (_) {
      return false; // never stop the list from loading because of this
    } finally {
      _legacyBusy = false;
    }
  }

  /// Fetches the server's collections when a record refers to one the cache does not have yet.
  Future<void> _ensureCollections(Iterable<String?> ids) async {
    if (ids.every((id) => id == null || _knownCollections.contains(id))) return;
    try {
      await collections();
    } on CloudException {
      // The records are still stored; they just are not filed until collections can be read.
    }
  }

  // ------------------------------------------------------------------ writing (server first)

  @override
  Future<AddResult> add({
    required String id,
    required String url,
    required String key,
    required VideoPlatform platform,
    String? title,
    String? thumbUrl,
    String? collectionId,
  }) async {
    final r = await _remote.create(id: id, url: url, key: key, platform: platform.id, collectionId: collectionId);
    await _ensureCollections([r.video.collectionId]);
    final saved = await _local.upsertRemote([r.video.withHints(titleHint: title, thumbHint: thumbUrl)]);
    if (saved.isEmpty) return const AddResult(AddStatus.failed);
    return AddResult(r.duplicate ? AddStatus.duplicate : AddStatus.added, saved.first);
  }

  @override
  Future<void> remove(String id) async {
    await _remote.delete(id);
    await _local.remove(id);
  }

  @override
  Future<void> setCollection(String id, String? collectionId) async {
    await _remote.update(id, collectionId: collectionId, clearCollection: collectionId == null);
    await _ensureCollections([collectionId]);
    await _local.setCollection(id, collectionId);
  }

  @override
  Future<void> rename(String id, String title) async {
    await _remote.update(id, customTitle: title.trim());
    await _local.rename(id, title);
  }

  @override
  Future<OnlineCollection?> createCollection(String id, String name) async {
    final c = await _remote.createCollection(id, name);
    await collections(); // refresh the cache (the server may have returned an existing collection)
    return c;
  }

  @override
  Future<bool> renameCollection(String id, String name) async {
    try {
      await _remote.renameCollection(id, name);
    } on CloudException catch (e) {
      if (e.problem == CloudProblem.rejected && e.status == 409) return false; // that name is taken
      rethrow;
    }
    await _local.renameCollection(id, name);
    return true;
  }

  @override
  Future<void> deleteCollection(String id) async {
    await _remote.deleteCollection(id);
    _knownCollections.remove(id);
    await _local.deleteCollection(id);
  }

  // ------------------------------------------------------------------ local only

  @override
  Future<void> saveMeta(String id, {String? title, String? thumbUrl, required int state}) =>
      _local.saveMeta(id, title: title, thumbUrl: thumbUrl, state: state);

  @override
  Future<List<OnlineVideo>> upsertRemote(List<RemoteVideo> items) => _local.upsertRemote(items);

  @override
  Future<void> syncCollections(List<OnlineCollection> collections) => _local.syncCollections(collections);

  @override
  Future<void> clearCache() {
    _knownCollections.clear();
    return _local.clearCache();
  }

  @override
  Future<SharedContent?> takePendingShare({int afterId = 0}) => _local.takePendingShare(afterId: afterId);

  @override
  Future<void> ackShare(int id) => _local.ackShare(id);

  @override
  Future<int> pendingShareCount() => _local.pendingShareCount();

  @override
  Future<bool> isOnline() => _local.isOnline();

  @override
  Future<OpenResult> openExternal(String url) => _local.openExternal(url);
}
