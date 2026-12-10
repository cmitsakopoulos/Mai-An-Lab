import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

void main() {
  test('roles parse from the wire, unknown is a Companion', () {
    expect(DeviceRole.parse('server'), DeviceRole.server);
    expect(DeviceRole.parse('companion'), DeviceRole.companion);
    expect(DeviceRole.parse('phone'), DeviceRole.phone);
    expect(DeviceRole.parse(null), DeviceRole.companion);
    expect(DeviceRole.parse('hub'), DeviceRole.companion);
    expect(
      DeviceRole.parse(null, fallback: DeviceRole.server),
      DeviceRole.server,
    );
    for (final r in DeviceRole.values) {
      expect(DeviceRole.parse(r.name), r);
    }
  });

  test('nothing plays on a server', () {
    expect(DeviceRole.server.plays, isFalse);
    expect(DeviceRole.companion.plays, isTrue);
    expect(DeviceRole.phone.plays, isTrue);
    expect(DeviceRole.server.label, 'Server');
    expect(DeviceRole.companion.label, 'Companion');
  });
}
