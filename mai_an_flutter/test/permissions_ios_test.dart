// Settings → Permissions on iPhone: the four statuses iOS has, and a tap
// that asks for a permission never asked, or opens Settings otherwise.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/settings/groups.dart';
import 'package:mai_an_lab/ui/tokens.dart';

void main() {
  testWidgets('lists the iPhone statuses and asks only when never asked', (
    tester,
  ) async {
    final asked = <String>[];
    var settings = 0;
    final apple = ApplePermissions(
      read: () async => {
        'notifications': 'notDetermined',
        'microphone': 'granted',
        'camera': 'denied',
        'localNetwork': 'granted',
      },
      request: (name) async {
        asked.add(name);
        return 'granted';
      },
      openSettings: () async => settings++,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(body: PermissionsGroup(apple: apple)),
      ),
    );
    await tester.pumpAndSettle();

    for (final label in [
      'Notifications',
      'Microphone',
      'Camera',
      'Local Network',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('Managed by the system'), findsNothing);
    expect(find.text('Not Asked'), findsOneWidget);
    expect(find.text('Allowed'), findsNWidgets(2));
    expect(find.text('Not Allowed'), findsOneWidget);

    await tester.tap(find.text('Notifications'));
    await tester.pumpAndSettle();
    expect(asked, ['notifications']);
    expect(find.text('Allowed'), findsNWidgets(3));
    expect(settings, 0);

    // Refused once: only the Settings app can change it.
    await tester.tap(find.text('Camera'));
    await tester.pumpAndSettle();
    expect(asked, ['notifications']);
    expect(settings, 1);
  });
}
