import 'package:flutter_test/flutter_test.dart';
import '../../lib/services/sos_service.dart';
import '../../lib/services/sos_session.dart';

void main() {
  group('rescue content priority', () {
    test('the Bible comes first, even when a video exists', () {
      expect(chooseRescueContent(bibleReachable: true, videoAvailable: true), RescueContent.bible);
      expect(chooseRescueContent(bibleReachable: true, videoAvailable: false), RescueContent.bible);
    });
    test('Bible unreachable -> a video stored on the phone', () {
      expect(chooseRescueContent(bibleReachable: false, videoAvailable: true), RescueContent.video);
    });
    test('neither -> the offline rescue content on the SOS screen', () {
      expect(chooseRescueContent(bibleReachable: false, videoAvailable: false), RescueContent.offline);
    });
  });

  group('session completion', () {
    final end = DateTime(2026, 10, 29, 12, 0, 0);
    test('clock ran out = completed', () {
      expect(sosRanToCompletion(end, end), isTrue);
      expect(sosRanToCompletion(end, end.add(const Duration(minutes: 1))), isTrue);
    });
    test('a couple of seconds early still counts (tick slack)', () {
      expect(sosRanToCompletion(end, end.subtract(const Duration(seconds: 2))), isTrue);
    });
    test('ending with time left is NOT completed', () {
      expect(sosRanToCompletion(end, end.subtract(const Duration(minutes: 2))), isFalse);
    });
  });

  group('honest end message', () {
    test('completed, apps were blocked', () {
      final m = sosEndedMessage(completed: true, appsWereBlocked: true, websitesStillOn: false);
      expect(m, contains('complete'));
      expect(m, contains('app blocking from this session has stopped'));
      expect(m, isNot(contains('Website protection')));
    });
    test('ended early, nothing was blocked: does not claim apps were blocked', () {
      final m = sosEndedMessage(completed: false, appsWereBlocked: false, websitesStillOn: false);
      expect(m, contains('ended'));
      expect(m, contains('No apps were being blocked'));
      expect(m, isNot(contains('has stopped')));
    });
    test('says website protection is separate and still on when it is', () {
      final m = sosEndedMessage(completed: true, appsWereBlocked: true, websitesStillOn: true);
      expect(m, contains('Website protection'));
      expect(m, contains('still on'));
    });
  });

  group('SosStatus', () {
    test('reads the phone\'s answer', () {
      final s = SosStatus.fromMap({
        'overlayGranted': false,
        'buttonEnabled': true,
        'buttonRunning': false,
        'hiddenUntilMs': 0,
        'lastError': 'overlay_permission',
      });
      expect(s.buttonNeedsPermission, isTrue); // wanted, but Android has not allowed it
      expect(s.hidden, isFalse);
      expect(s.hiddenUntil, isNull);
      expect(s.lastError, 'overlay_permission');
    });
    test('hidden only while the time is in the future', () {
      final future = DateTime.now().add(const Duration(minutes: 30)).millisecondsSinceEpoch;
      final past = DateTime.now().subtract(const Duration(minutes: 30)).millisecondsSinceEpoch;
      expect(SosStatus.fromMap({'hiddenUntilMs': future}).hidden, isTrue);
      expect(SosStatus.fromMap({'hiddenUntilMs': past}).hidden, isFalse);
    });
    test('unsupported platform: everything off, nothing needs permission', () {
      expect(SosStatus.unsupported.buttonEnabled, isFalse);
      expect(SosStatus.unsupported.buttonNeedsPermission, isFalse);
    });
  });
}
