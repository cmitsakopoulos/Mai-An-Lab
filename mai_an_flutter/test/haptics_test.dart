import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/haptics.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const hapticsChannel = MethodChannel('mai_an/haptics');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(hapticsChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  test('Haptics.play sends pattern steps and strength to mai_an/haptics', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(hapticsChannel, (call) async {
          calls.add(call);
          return true;
        });

    final haptics = Haptics(
      const HapticsConfig(strength: 0.7),
      useNative: true,
    );
    await haptics.trigger('download_done');

    expect(calls, hasLength(1));
    expect(calls.single.method, 'play');
    expect(calls.single.arguments, {
      'steps': [
        ['slow_rise', 0.6, 0],
        ['click', 1.0, 30],
      ],
      'strength': 0.7,
    });
  });

  test('Haptics.play falls back to SystemChannels when native returns false', () async {
    var nativeCalls = 0;
    final legacyCalls = <Object?>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(hapticsChannel, (call) async {
          nativeCalls++;
          return false;
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'HapticFeedback.vibrate') {
            legacyCalls.add(call.arguments);
          }
          return null;
        });

    final haptics = Haptics(const HapticsConfig(), useNative: true);
    await haptics.play(HapticPattern.byId('thud')!);
    await haptics.play(HapticPattern.byId('click')!);

    expect(nativeCalls, 1, reason: 'disables native after returning false');
    expect(legacyCalls, [
      'HapticFeedbackType.heavyImpact',
      'HapticFeedbackType.lightImpact',
    ]);
  });

  test('Haptics.trigger respects enabled=false while play still samples', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(hapticsChannel, (call) async {
          calls.add(call);
          return true;
        });

    final haptics = Haptics(
      const HapticsConfig(enabled: false, strength: 0.5),
      useNative: true,
    );
    await haptics.trigger('long_press');
    expect(calls, isEmpty);

    await haptics.play(HapticPattern.byId('spin')!, strength: 0.8);
    expect(calls, hasLength(1));
    expect(calls.single.arguments, {
      'steps': [
        ['spin', 1.0, 0],
      ],
      'strength': 0.8,
    });
  });
}
