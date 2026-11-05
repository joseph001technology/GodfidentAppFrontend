import 'package:dio/dio.dart';

import '../../core/api_response.dart';
import '../../core/dio_client.dart';
import '../../models/online_video.dart';

/// Why a call to the Godfident server did not work. The screens turn these into plain sentences.
enum CloudProblem {
  /// No internet, or the server could not be reached (it may be waking up).
  offline,

  /// Not signed in, or the session could not be renewed.
  signIn,

  /// The server refused the request (for example a name that already exists). [CloudException.message] explains.
  rejected,

  /// Something unexpected on the server.
  server,
}

class CloudException implements Exception {
  final CloudProblem problem;
  final String message;
  final int? status;
  const CloudException(this.problem, this.message, {this.status});

  @override
  String toString() => 'CloudException($problem, $message)';

  /// Sentence for the person.
  String get friendly => switch (problem) {
        CloudProblem.offline => 'This needs an internet connection. Your saved videos are still here.',
        CloudProblem.signIn => 'Please sign in again to use your Online videos.',
        CloudProblem.rejected => message,
        CloudProblem.server => 'Godfident could not reach its server just now. Please try again.',
      };
}

/// The Godfident server's Online Videos API (apps/online_videos in the Django project).
/// Every call is made as the signed-in person; the server only ever returns that person's records.
abstract class OnlineVideoRemote {
  Future<RemotePage> list({required int offset, required int limit, String scope = 'all', String? collectionId});

  /// Saves a link. If the same video is already saved the existing record comes back with [duplicate] true.
  Future<({RemoteVideo video, bool duplicate})> create({
    required String id,
    required String url,
    required String key,
    required String platform,
    String? collectionId,
  });

  Future<void> delete(String id);

  /// Only the fields passed are changed. Pass [clearCollection] to take a video out of its collection.
  Future<void> update(String id, {String? collectionId, bool clearCollection = false, String? customTitle});

  Future<RemoteCollections> collections();
  Future<OnlineCollection> createCollection(String id, String name);
  Future<void> renameCollection(String id, String name);
  Future<void> deleteCollection(String id);
}

/// Uses the app's existing DioClient, so sign-in, token renewal and 401 handling are the ones every other
/// feature already uses.
class DioOnlineVideoRemote implements OnlineVideoRemote {
  DioOnlineVideoRemote([Dio? dio]) : _dio = dio ?? DioClient.instance;

  final Dio _dio;
  static const _base = '/api/online-videos';

  /// Maps Dio's errors to [CloudException] (one place, so every call reports problems the same way).
  Future<T> _run<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      if (code == null) {
        // Timeout, no route, DNS ... the server was not reached.
        throw CloudException(CloudProblem.offline, 'offline');
      }
      if (code == 401) throw CloudException(CloudProblem.signIn, 'sign in', status: code);
      // A 404 whose body is NOT the API's own JSON ({"detail": "Not found."}) means the address itself is not
      // served: this Godfident server does not have the Online videos routes (not deployed / not registered).
      // That is a SERVER problem, not the server refusing the link. It must not be treated as "rejected":
      // a rejected share is forgotten for good, whereas a server problem keeps the shared link on the phone
      // and tries again, so nothing is lost while the server is being fixed.
      if (code == 404 && e.response?.data is! Map) {
        throw CloudException(CloudProblem.server, 'online videos not available on the server', status: code);
      }
      if (code >= 500) throw CloudException(CloudProblem.server, 'server error', status: code);
      throw CloudException(CloudProblem.rejected, _detail(e.response?.data), status: code);
    }
  }

  /// The server's own explanation, in plain words, when it gave one.
  static String _detail(dynamic data) {
    try {
      if (data is Map) {
        final d = data['detail'];
        if (d is String && d.isNotEmpty) return d;
        for (final v in data.values) {
          if (v is List && v.isNotEmpty && v.first is String) return v.first as String;
          if (v is String && v.isNotEmpty) return v;
        }
      }
    } catch (_) {}
    return 'The server did not accept that.';
  }

  @override
  Future<RemotePage> list({required int offset, required int limit, String scope = 'all', String? collectionId}) =>
      _run(() async {
        final res = await _dio.get('$_base/videos/', queryParameters: {
          'limit': limit,
          'offset': offset,
          if (scope == 'none') 'collection': 'none',
          if (scope == 'collection' && collectionId != null) 'collection': collectionId,
        });
        final m = readMap(res.data);
        final items = [for (final r in readList(m)) RemoteVideo.fromJson(readMap(r))];
        return RemotePage(items: items, count: (m['count'] as num?)?.toInt() ?? items.length);
      });

  @override
  Future<({RemoteVideo video, bool duplicate})> create({
    required String id,
    required String url,
    required String key,
    required String platform,
    String? collectionId,
  }) =>
      _run(() async {
        final res = await _dio.post('$_base/videos/', data: {
          'id': id,
          'url': url,
          'dedupe_key': key,
          'platform': platform,
          if (collectionId != null) 'collection': collectionId,
        });
        final m = readMap(res.data);
        return (video: RemoteVideo.fromJson(m), duplicate: m['duplicate'] == true);
      });

  @override
  Future<void> delete(String id) => _run(() async {
        try {
          await _dio.delete('$_base/videos/$id/');
        } on DioException catch (e) {
          if (e.response?.statusCode == 404) return; // already gone (removed on another phone)
          rethrow;
        }
      });

  @override
  Future<void> update(String id, {String? collectionId, bool clearCollection = false, String? customTitle}) =>
      _run(() async {
        await _dio.patch('$_base/videos/$id/', data: {
          if (clearCollection) 'collection': null else if (collectionId != null) 'collection': collectionId,
          if (customTitle != null) 'custom_title': customTitle,
        });
      });

  @override
  Future<RemoteCollections> collections() => _run(() async {
        final res = await _dio.get('$_base/collections/');
        final m = readMap(res.data);
        return RemoteCollections(
          collections: [
            for (final c in readList(m))
              OnlineCollection(
                id: readMap(c)['id'] as String,
                name: readMap(c)['name'] as String,
                count: (readMap(c)['video_count'] as num?)?.toInt() ?? 0,
              ),
          ],
          total: (m['total_videos'] as num?)?.toInt() ?? 0,
          unsorted: (m['unsorted_videos'] as num?)?.toInt() ?? 0,
        );
      });

  @override
  Future<OnlineCollection> createCollection(String id, String name) => _run(() async {
        final res = await _dio.post('$_base/collections/', data: {'id': id, 'name': name});
        final m = readMap(res.data);
        return OnlineCollection(id: m['id'] as String, name: m['name'] as String, count: (m['video_count'] as num?)?.toInt() ?? 0);
      });

  @override
  Future<void> renameCollection(String id, String name) => _run(() async {
        await _dio.patch('$_base/collections/$id/', data: {'name': name});
      });

  @override
  Future<void> deleteCollection(String id) => _run(() async {
        try {
          await _dio.delete('$_base/collections/$id/');
        } on DioException catch (e) {
          if (e.response?.statusCode == 404) return;
          rethrow;
        }
      });
}
