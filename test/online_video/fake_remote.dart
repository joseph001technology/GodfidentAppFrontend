import '../../lib/models/online_video.dart';
import '../../lib/services/online_video/online_video_remote.dart';

/// In-memory stand-in for the Django API (apps/online_videos), for tests. It follows the same rules:
/// one library per account, a video is saved once per account, collection names are unique ignoring case.
class FakeRemote implements OnlineVideoRemote {
  final List<RemoteVideo> rows = [];
  final List<OnlineCollection> cols = [];
  bool offline = false;
  bool signedIn = true;
  int listCalls = 0;
  int writeCalls = 0;
  int _clock = 0;

  void _check() {
    if (!signedIn) throw const CloudException(CloudProblem.signIn, 'sign in', status: 401);
    if (offline) throw const CloudException(CloudProblem.offline, 'offline');
  }

  List<RemoteVideo> _filtered(String scope, String? cid) {
    final l = rows.where((v) {
      if (scope == 'collection') return v.collectionId == cid;
      if (scope == 'none') return v.collectionId == null;
      return true;
    }).toList();
    l.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return l;
  }

  @override
  Future<RemotePage> list({required int offset, required int limit, String scope = 'all', String? collectionId}) async {
    _check();
    listCalls++;
    final l = _filtered(scope, collectionId);
    return RemotePage(items: l.skip(offset).take(limit).toList(), count: l.length);
  }

  @override
  Future<({RemoteVideo video, bool duplicate})> create({
    required String id,
    required String url,
    required String key,
    required String platform,
    String? collectionId,
  }) async {
    _check();
    writeCalls++;
    for (final v in rows) {
      if (v.key == key) return (video: v, duplicate: true);
    }
    final v = RemoteVideo(
      id: id,
      url: url,
      platform: VideoPlatform.fromId(platform),
      key: key,
      collectionId: collectionId,
      createdAt: DateTime.fromMillisecondsSinceEpoch(++_clock),
    );
    rows.add(v);
    return (video: v, duplicate: false);
  }

  @override
  Future<void> delete(String id) async {
    _check();
    writeCalls++;
    rows.removeWhere((v) => v.id == id);
  }

  @override
  Future<void> update(String id, {String? collectionId, bool clearCollection = false, String? customTitle}) async {
    _check();
    writeCalls++;
    final i = rows.indexWhere((v) => v.id == id);
    if (i < 0) throw const CloudException(CloudProblem.rejected, 'not found', status: 404);
    final o = rows[i];
    rows[i] = RemoteVideo(
      id: o.id,
      url: o.url,
      platform: o.platform,
      key: o.key,
      collectionId: clearCollection ? null : (collectionId ?? o.collectionId),
      customTitle: customTitle ?? o.customTitle,
      createdAt: o.createdAt,
    );
  }

  @override
  Future<RemoteCollections> collections() async {
    _check();
    return RemoteCollections(
      collections: [for (final c in cols) OnlineCollection(id: c.id, name: c.name, count: rows.where((v) => v.collectionId == c.id).length)],
      total: rows.length,
      unsorted: rows.where((v) => v.collectionId == null).length,
    );
  }

  @override
  Future<OnlineCollection> createCollection(String id, String name) async {
    _check();
    writeCalls++;
    for (final c in cols) {
      if (c.name.toLowerCase() == name.trim().toLowerCase()) return c;
    }
    final c = OnlineCollection(id: id, name: name.trim());
    cols.add(c);
    return c;
  }

  @override
  Future<void> renameCollection(String id, String name) async {
    _check();
    writeCalls++;
    final clash = cols.any((c) => c.id != id && c.name.toLowerCase() == name.toLowerCase());
    if (clash) throw const CloudException(CloudProblem.rejected, 'You already have a collection with that name.', status: 409);
    final i = cols.indexWhere((c) => c.id == id);
    if (i >= 0) cols[i] = OnlineCollection(id: id, name: name);
  }

  @override
  Future<void> deleteCollection(String id) async {
    _check();
    writeCalls++;
    cols.removeWhere((c) => c.id == id);
    for (var i = 0; i < rows.length; i++) {
      if (rows[i].collectionId == id) {
        final o = rows[i];
        rows[i] = RemoteVideo(id: o.id, url: o.url, platform: o.platform, key: o.key, customTitle: o.customTitle, createdAt: o.createdAt);
      }
    }
  }
}
