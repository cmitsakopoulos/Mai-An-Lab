import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/app_visibility.dart';

void main() {
  late List<String> said;
  late AppVisibility v;

  Future<void> go(WidgetTester t, AppLifecycleState s) async {
    // Through the channel, as Android sends it: Flutter fills in the states
    // between, and that is where "shown" went missing.
    await t.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/lifecycle',
      const StringCodec().encodeMessage('$s'),
      (_) {},
    );
  }

  AppVisibility make({required bool visible}) => AppVisibility(
    visible: visible,
    onShown: () => said.add('shown'),
    onHidden: () => said.add('hidden'),
  );

  setUp(() => said = []);

  testWidgets('leaving and coming back are told once each', (t) async {
    await go(t, AppLifecycleState.resumed);
    v = make(visible: true);
    await go(t, AppLifecycleState.inactive);
    await go(t, AppLifecycleState.resumed);
    expect(said, isEmpty);
    await go(t, AppLifecycleState.paused);
    expect(said, ['hidden']);
    await go(t, AppLifecycleState.resumed);
    expect(said, ['hidden', 'shown']);
    v.dispose();
  });

  testWidgets('the screen closed, the app kept alive, a new screen: shown', (
    t,
  ) async {
    await go(t, AppLifecycleState.resumed);
    var onShow = 0;
    final plain = AppLifecycleListener(onShow: () => onShow++);
    v = make(visible: true);
    await go(t, AppLifecycleState.paused);
    await go(t, AppLifecycleState.detached);
    expect(said, ['hidden']);
    await go(t, AppLifecycleState.resumed);
    expect(said, ['hidden', 'shown']);
    expect(onShow, 0, reason: 'what Mai-An used to rely on');
    plain.dispose();
    expect(v.visible, isTrue);
    v.dispose();
  });

  testWidgets('started with no screen, then opened: shown', (t) async {
    await go(t, AppLifecycleState.detached);
    v = make(visible: false);
    await go(t, AppLifecycleState.resumed);
    expect(said, ['shown']);
    v.dispose();
  });
}
