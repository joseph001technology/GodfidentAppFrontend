/// Stops blocked-page redirects from piling players on top of each other.
///
/// Each time a blocked website or word is closed, Android brings Godfident to the front with a
/// "show a video" request. Several blocks in a row (or one block reported twice) used to open a new
/// player each time, so Back had to be pressed once per player. Now a request is accepted only if
///  - no video player is open already, and
///  - no player was requested a moment ago and may still be opening.
class BlockedRedirectGuard {
  BlockedRedirectGuard._();

  static int _open = 0; // players currently on screen
  static DateTime? _requestedAt;

  /// How long a request keeps further ones out while its player is still opening.
  static const _opening = Duration(seconds: 3);

  /// Call SYNCHRONOUSLY (before any await) when a redirect wants to open a player.
  /// true = go ahead and open one; false = one is open or opening, do nothing.
  static bool tryBegin() {
    if (_open > 0) return false;
    final now = DateTime.now();
    final t = _requestedAt;
    if (t != null && now.difference(t) < _opening) return false;
    _requestedAt = now;
    return true;
  }

  /// The request could not open a player after all (an error): allow the next one at once.
  static void cancelBegin() => _requestedAt = null;

  /// The player screen reports itself.
  static void playerOpened() => _open++;
  static void playerClosed() {
    if (_open > 0) _open--;
  }
}
