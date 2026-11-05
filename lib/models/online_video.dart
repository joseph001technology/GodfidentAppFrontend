/// Online Videos: links to videos that stay on their own platform.
///
/// Nothing here is a video file. A saved entry is only a reference (the link,
/// the platform, a title and a thumbnail address when one is known).
///
/// WHERE THINGS LIVE
///  - The Godfident server (Django/PostgreSQL) is the source of truth for the link, its platform,
///    the collection it is in, when it was saved and a title the person typed. Each belongs to one account.
///  - The phone keeps a cache of those records plus the things that can be looked up again:
///    the platform's title and the thumbnail (see LinkMetadataService / OnlineThumbnailCache).
library;

/// Where a saved link comes from. Detected from the link's address.
enum VideoPlatform {
  youtube('youtube', 'YouTube'),
  instagram('instagram', 'Instagram'),
  tiktok('tiktok', 'TikTok'),
  facebook('facebook', 'Facebook'),
  vimeo('vimeo', 'Vimeo'),
  other('other', 'Web');

  const VideoPlatform(this.id, this.label);

  /// Stored in the database.
  final String id;

  /// Shown to the person.
  final String label;

  static VideoPlatform fromId(String? id) {
    for (final p in VideoPlatform.values) {
      if (p.id == id) return p;
    }
    return VideoPlatform.other;
  }
}

/// How far the one-time title/thumbnail lookup for a video has got.
/// It is asked at most once per video (see LinkMetadataService), never in bulk.
class MetaState {
  MetaState._();

  /// Not looked up yet (or the last attempt only failed because of the network).
  static const int pending = 0;

  /// Looked up successfully.
  static const int done = 1;

  /// The platform does not offer a preview for this link, or the video is
  /// private / removed. Only a manual "Refresh preview" tries again.
  static const int unavailable = 2;
}

class OnlineVideo {
  final String id;

  /// The cleaned link that is opened and played.
  final String url;
  final VideoPlatform platform;

  /// Title from the platform, or the one the person typed. May be null.
  final String? title;

  /// Address of a preview picture on the platform's servers. May be null or expired.
  final String? thumbUrl;

  /// null = not in a collection.
  final String? collectionId;
  final DateTime addedAt;
  final int metaState;

  /// The person renamed it: a platform title must never overwrite that.
  final bool titleEdited;

  const OnlineVideo({
    required this.id,
    required this.url,
    required this.platform,
    this.title,
    this.thumbUrl,
    this.collectionId,
    required this.addedAt,
    this.metaState = MetaState.pending,
    this.titleEdited = false,
  });

  String get displayTitle {
    final t = title?.trim() ?? '';
    return t.isEmpty ? '${platform.label} video' : t;
  }

  factory OnlineVideo.fromMap(Map<dynamic, dynamic> m) => OnlineVideo(
        id: m['id'] as String,
        url: m['url'] as String,
        platform: VideoPlatform.fromId(m['platform'] as String?),
        title: m['title'] as String?,
        thumbUrl: m['thumbUrl'] as String?,
        collectionId: m['collectionId'] as String?,
        addedAt: DateTime.fromMillisecondsSinceEpoch((m['addedAt'] as num?)?.toInt() ?? 0),
        metaState: (m['metaState'] as num?)?.toInt() ?? MetaState.pending,
        titleEdited: ((m['titleEdited'] as num?)?.toInt() ?? 0) == 1,
      );

  OnlineVideo copyWith({
    String? title,
    String? thumbUrl,
    String? collectionId,
    bool clearCollection = false,
    int? metaState,
    bool? titleEdited,
  }) =>
      OnlineVideo(
        id: id,
        url: url,
        platform: platform,
        title: title ?? this.title,
        thumbUrl: thumbUrl ?? this.thumbUrl,
        collectionId: clearCollection ? null : (collectionId ?? this.collectionId),
        addedAt: addedAt,
        metaState: metaState ?? this.metaState,
        titleEdited: titleEdited ?? this.titleEdited,
      );
}

class OnlineCollection {
  final String id;
  final String name;
  final int count;

  const OnlineCollection({required this.id, required this.name, this.count = 0});

  factory OnlineCollection.fromMap(Map<dynamic, dynamic> m) => OnlineCollection(
        id: m['id'] as String,
        name: m['name'] as String,
        count: (m['count'] as num?)?.toInt() ?? 0,
      );
}

/// One page of saved videos.
class VideoPage {
  final List<OnlineVideo> items;
  final bool hasMore;

  /// How many videos match the current filter in total (not just this page).
  final int total;

  /// The server could not be reached, so this page came from the copy kept on the phone.
  final bool fromCache;

  const VideoPage({this.items = const [], this.hasMore = false, this.total = 0, this.fromCache = false});
}

/// A saved link as the Godfident server describes it. [titleHint] / [thumbHint] never come
/// from the server: they are what the phone already knew when saving (the share's subject,
/// YouTube's predictable thumbnail address) and are used only to fill the local cache.
class RemoteVideo {
  final String id;
  final String url;
  final VideoPlatform platform;
  final String key;
  final String? collectionId;

  /// The title the person typed ('' / null = none).
  final String? customTitle;
  final DateTime createdAt;
  final String? titleHint;
  final String? thumbHint;

  const RemoteVideo({
    required this.id,
    required this.url,
    required this.platform,
    required this.key,
    this.collectionId,
    this.customTitle,
    required this.createdAt,
    this.titleHint,
    this.thumbHint,
  });

  factory RemoteVideo.fromJson(Map<String, dynamic> j) => RemoteVideo(
        id: j['id'] as String,
        url: j['url'] as String,
        platform: VideoPlatform.fromId(j['platform'] as String?),
        key: (j['dedupe_key'] as String?) ?? '',
        collectionId: j['collection'] as String?,
        customTitle: j['custom_title'] as String?,
        createdAt: DateTime.tryParse((j['created_at'] as String?) ?? '') ?? DateTime.now(),
      );

  RemoteVideo withHints({String? titleHint, String? thumbHint}) => RemoteVideo(
        id: id,
        url: url,
        platform: platform,
        key: key,
        collectionId: collectionId,
        customTitle: customTitle,
        createdAt: createdAt,
        titleHint: titleHint,
        thumbHint: thumbHint,
      );

  /// For the method channel (the phone's local cache).
  Map<String, Object?> toMap() => {
        'id': id,
        'url': url,
        'key': key,
        'platform': platform.id,
        'collectionId': collectionId,
        'customTitle': customTitle,
        'addedAt': createdAt.millisecondsSinceEpoch,
        'titleHint': titleHint,
        'thumbHint': thumbHint,
      };
}

/// One page of the server's answer.
class RemotePage {
  final List<RemoteVideo> items;

  /// How many videos match in total.
  final int count;
  const RemotePage({this.items = const [], this.count = 0});
}

/// The server's collections with the two numbers the filter chips show.
class RemoteCollections {
  final List<OnlineCollection> collections;
  final int total;
  final int unsorted;
  const RemoteCollections({this.collections = const [], this.total = 0, this.unsorted = 0});
}
