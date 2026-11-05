/// One quiet status line about shared links that are still waiting to be saved.
///
/// The share handler used to pop a snackbar every time it retried (on start, on resume, on every network
/// change), which covered whatever the person was doing. Now retries are silent. The handler only records WHY
/// the links are still waiting here, and the Notifications screen shows it ONCE, the first time the person
/// opens it after Godfident went online (or after the app started). It is shown again only after the
/// phone goes offline and online again AND something is still waiting.
class ShareNotice {
  ShareNotice._();
  static final ShareNotice instance = ShareNotice._();

  String? _message;
  bool _shown = false;

  /// A pass could not save the waiting links. Replaces the older reason.
  void report(String message) => _message = message;

  /// Everything waiting was saved: nothing to tell.
  void clear() => _message = null;

  /// Internet came back: the next visit to Notifications may show the line once more (if still needed).
  void onlineAgain() => _shown = false;

  /// Returns the line to show, at most once until [onlineAgain]. Null when there is nothing (new) to say.
  String? consume() {
    final m = _message;
    if (m == null || _shown) return null;
    _shown = true;
    return m;
  }
}
