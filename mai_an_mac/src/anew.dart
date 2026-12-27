/// Runs [work] until it comes through, anew after each failure [again] says
/// yes to; any other failure is the caller's.
///
/// On its own, without imports, because of a fault in Dart's compiler (seen
/// in 3.12.2): in a compiled build only, a `catch` inside a loop that asks
/// for the error's type and then reads something that changed meanwhile
/// (`on Dropped { if (done.isCompleted) rethrow; }`) can see the old value.
/// Asking a function, as here, reads it afresh. `dart test` doesn't compile,
/// so test/anew_test.dart does, and runs what comes out.
Future<T> anew<T>(
  Future<T> Function() work, {
  required bool Function(Object error) again,
}) async {
  while (true) {
    try {
      return await work();
    } catch (e) {
      if (!again(e)) rethrow;
    }
  }
}
