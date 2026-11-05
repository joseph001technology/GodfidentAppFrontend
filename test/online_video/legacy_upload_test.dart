import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../lib/models/online_video.dart';
import '../../lib/services/online_video/cloud_online_video_gateway.dart';
import 'fake_gateway.dart';
import 'fake_remote.dart';

/// Links saved on the phone BEFORE online storage existed must reach the account (once) instead of
/// staying hidden in the phone's database.
void main() {
  late FakeGateway local;
  late FakeRemote remote;
  late CloudOnlineVideoGateway gw;

  OnlineVideo oldLink(String id, String url, int t) => OnlineVideo(
        id: id,
        url: url,
        platform: VideoPlatform.youtube,
        addedAt: DateTime.fromMillisecondsSinceEpoch(t),
      );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    local = FakeGateway()
      ..rows.addAll([
        oldLink('a1', 'https://www.youtube.com/watch?v=dQw4w9WgXcQ', 1),
        oldLink('a2', 'https://youtu.be/9bZkp7q19f0', 2),
      ]);
    remote = FakeRemote();
    gw = CloudOnlineVideoGateway(local, remote);
  });

  test('phone-only links are sent to the account when the server answers, and shown', () async {
    final page = await gw.page(offset: 0, limit: 24);
    expect(remote.rows, hasLength(2));
    expect(page.items, hasLength(2));
    expect(page.fromCache, isFalse);
  });

  test('they are sent only once', () async {
    await gw.page(offset: 0, limit: 24);
    final writes = remote.writeCalls;
    await gw.page(offset: 0, limit: 24);
    // a second gateway on the same phone (app restarted) must not send them again either
    await CloudOnlineVideoGateway(local, remote).page(offset: 0, limit: 24);
    expect(remote.writeCalls, writes);
    expect(remote.rows, hasLength(2));
  });

  test('offline: nothing is sent, nothing is lost, and the next successful load sends them', () async {
    remote.offline = true;
    final cached = await gw.page(offset: 0, limit: 24);
    expect(cached.fromCache, isTrue);
    expect(cached.items, hasLength(2));
    expect(remote.rows, isEmpty);

    remote.offline = false;
    await gw.page(offset: 0, limit: 24);
    expect(remote.rows, hasLength(2));
  });
}
