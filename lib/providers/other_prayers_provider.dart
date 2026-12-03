import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/prayer.dart';
import '../repositories/prayer_repository.dart';
import '../services/prayer_vault.dart';
import 'remaining_providers.dart' show prayerRepositoryProvider;

/// The prayers I keep for OTHER people.
///
/// autoDispose on purpose: when the "Other people’s prayers" screens are closed
/// the list is dropped from memory, so nothing stays around after the vault locks.
/// Loading needs the Website Protection Key to have been entered (see [PrayerVault]).
final otherPrayerListProvider =
    StateNotifierProvider.autoDispose<OtherPrayerListNotifier, AsyncValue<List<Prayer>>>((ref) {
  return OtherPrayerListNotifier(ref.read(prayerRepositoryProvider));
});

class OtherPrayerListNotifier extends StateNotifier<AsyncValue<List<Prayer>>> {
  final PrayerRepository _repo;

  OtherPrayerListNotifier(this._repo)
      : super(PrayerVault.instance.isOpen ? const AsyncValue.loading() : const AsyncValue.error(PrayersLocked(), StackTrace.empty)) {
    if (PrayerVault.instance.isOpen) load();
  }

  /// Loads (or reloads) the list. When the vault is locked the state becomes a
  /// [PrayersLocked] error, which the screen shows as the key prompt.
  Future<void> load() async {
    if (!PrayerVault.instance.isOpen) {
      if (mounted) state = const AsyncValue.error(PrayersLocked(), StackTrace.empty);
      return;
    }
    // Keep showing the old list while refreshing, so the page does not flash.
    if (!state.hasValue) state = const AsyncValue.loading();
    try {
      final list = await _repo.getList(prayerFor: 'other');
      if (mounted) state = AsyncValue.data(list);
    } catch (e, st) {
      if (mounted) state = AsyncValue.error(e, st);
    }
  }

  /// Called right after the key was accepted.
  Future<void> unlocked() async {
    state = const AsyncValue.loading();
    await load();
  }

  /// Locks the vault now and clears the list from memory.
  void lockNow() {
    PrayerVault.instance.lock();
    if (mounted) state = const AsyncValue.error(PrayersLocked(), StackTrace.empty);
  }

  Future<void> markAnswered(int id, {String note = ''}) async {
    await _repo.markAnswered(id, note: note);
    await load();
  }

  Future<void> reopen(int id) async {
    await _repo.reopen(id);
    await load();
  }

  Future<void> delete(int id) async {
    await _repo.delete(id);
    await load();
  }
}
