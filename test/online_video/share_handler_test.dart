import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../../lib/services/online_video/cloud_online_video_gateway.dart';
import '../../lib/services/online_video/online_share_handler.dart';
import '../../lib/services/online_video/online_video_store.dart';
import '../../lib/services/online_video/share_notice.dart';
import 'fake_gateway.dart';
import 'fake_remote.dart';

const _yt = 'Look at this https://youtu.be/dQw4w9WgXcQ?si=abc';

void main() {
  late FakeGateway local;
  late FakeRemote remote;
  late CloudOnlineVideoGateway gw;
  late GoRouter router;
  bool? signedIn;
  late OnlineShareHandler handler;

  setUp(() {
    ShareNotice.instance
      ..clear()
      ..onlineAgain();
    local = FakeGateway();
    remote = FakeRemote();
    gw = CloudOnlineVideoGateway(local, remote);
    router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const SizedBox()),
      GoRoute(path: '/videos', builder: (_, __) => const SizedBox()),
    ]);
    signedIn = true;
    handler = OnlineShareHandler(
      gateway: gw,
      store: OnlineVideoStore(gw),
      router: () => router,
      authStatus: () => signedIn,
      messenger: () => null,
    );
  });

  Future<void> boot(WidgetTester t) => t.pumpWidget(MaterialApp.router(routerConfig: router));

  testWidgets('a share while signed out is kept, then saved after signing in', (t) async {
    await boot(t);
    signedIn = false;
    local.receiveShare(_yt);
    await handler.consume();
    expect(local.pending, hasLength(1)); // not lost
    expect(remote.rows, isEmpty);

    signedIn = true; // the person signed in
    await handler.consume();
    expect(local.pending, isEmpty); // forgotten only after it was saved
    expect(remote.rows, hasLength(1));
    expect(remote.rows.single.key, 'youtube:dQw4w9WgXcQ');
  });

  testWidgets('a share while offline waits and is saved when the internet is back', (t) async {
    await boot(t);
    remote.offline = true;
    local.receiveShare(_yt);
    await handler.consume();
    expect(local.pending, hasLength(1));
    expect(remote.rows, isEmpty);

    remote.offline = false;
    await handler.consume();
    expect(local.pending, isEmpty);
    expect(remote.rows, hasLength(1));
  });

  testWidgets('the same video shared twice is saved once', (t) async {
    await boot(t);
    local.receiveShare(_yt);
    local.receiveShare('https://www.youtube.com/watch?v=dQw4w9WgXcQ');
    await handler.consume();
    expect(remote.rows, hasLength(1));
    expect(local.pending, isEmpty);
  });

  testWidgets('text with no usable link is dropped, not kept forever', (t) async {
    await boot(t);
    local.receiveShare('just some words');
    await handler.consume();
    expect(local.pending, isEmpty);
    expect(remote.rows, isEmpty);
  });

  testWidgets('a session that ended keeps the link too', (t) async {
    await boot(t);
    remote.signedIn = false; // the app thinks it is signed in, but the server says the session is over
    local.receiveShare(_yt);
    await handler.consume();
    expect(local.pending, hasLength(1));
    expect(remote.rows, isEmpty);
  });

  testWidgets('retries are silent: the reason is told ONCE in Notifications, again only after going online', (t) async {
    await boot(t);
    remote.offline = true;
    local.receiveShare(_yt);
    await handler.consume();
    await handler.consume(); // a second retry must not create a second message
    await handler.consume();

    expect(ShareNotice.instance.consume(), isNotNull); // first visit to Notifications: told
    expect(ShareNotice.instance.consume(), isNull); // second visit: nothing new

    ShareNotice.instance.onlineAgain(); // internet came back but the link is still waiting
    await handler.consume();
    expect(ShareNotice.instance.consume(), isNotNull); // told once more
    expect(ShareNotice.instance.consume(), isNull);
  });

  testWidgets('once the waiting links are saved there is nothing to tell', (t) async {
    await boot(t);
    remote.offline = true;
    local.receiveShare(_yt);
    await handler.consume();
    remote.offline = false;
    ShareNotice.instance.onlineAgain();
    await handler.consume(); // saved
    expect(local.pending, isEmpty);
    expect(ShareNotice.instance.consume(), isNull);
  });
}
