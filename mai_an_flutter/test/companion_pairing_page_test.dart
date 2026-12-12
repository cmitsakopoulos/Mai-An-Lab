import 'dart:io';
import 'dart:convert';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/sources/source_config.dart';
import 'support/fake_soulseek_platform.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/soulseek/companion_lab_engine.dart';
import 'package:mai_an_lab/soulseek/companion_lab_page.dart';
import 'package:mai_an_lab/ui/tokens.dart';

void main() {
  testWidgets(
    'large-text pairing remains scrollable above the keyboard',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const channel = MethodChannel('mai_an/app');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final session = SoulseekSession(
        platform: FakePlatform(),
        config: () => const SoulseekConfig(),
        engineFor: (_) => null,
      );
      final pairing = CompanionLabPairing(
        companionLabHost,
        base64Decode(companionLabCertificate),
      );
      final library = LibraryController(() async => throw UnimplementedError());
      addTearDown(session.dispose);
      addTearDown(pairing.dispose);
      addTearDown(library.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(2)),
            child: child!,
          ),
          home: CompanionLabPage(
            music: () async => Directory.systemTemp,
            session: session,
            library: library,
            pairing: pairing,
            play: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      final field = find.widgetWithText(TextField, 'Companion PIN');
      await tester.scrollUntilVisible(
        field,
        80,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(field);
      await tester.enterText(field, '12');
      tester.view.viewInsets = const FakeViewPadding(bottom: 190);
      await tester.pumpAndSettle();
      final button = find.widgetWithText(FilledButton, 'Pair iPhone');
      await tester.ensureVisible(button);
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
      await tester.enterText(field, '1234');
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
      final licenses = find.text('Soulseek.NET licenses and additional terms');
      await tester.ensureVisible(licenses);
      expect(licenses.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    skip: !companionLabConfigured,
  );
}
