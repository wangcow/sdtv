import 'package:flutter_test/flutter_test.dart';
import 'package:sdtv_player/sdtv_player.dart';

void main() {
  // Checked against mpv 0.42: `set` refuses JSON numbers ("invalid
  // parameter") and accepts the same values as text.
  test('set values go to mpv as text', () {
    expect(ExternalMpvLauncher.ipcArgs(['set', 'sub-delay', 0.3]), [
      'set',
      'sub-delay',
      '0.3',
    ]);
    expect(
      ExternalMpvLauncher.ipcArgs(['set', 'sub-delay', 0.1 + 0.2]), // drift
      ['set', 'sub-delay', '0.3'],
    );
    expect(ExternalMpvLauncher.ipcArgs(['set', 'sid', 2]), ['set', 'sid', '2']);
    expect(ExternalMpvLauncher.ipcArgs(['set', 'pause', true]), [
      'set',
      'pause',
      'yes',
    ]);
    expect(ExternalMpvLauncher.ipcArgs(['set', 'sid', 'no']), [
      'set',
      'sid',
      'no',
    ]);
  });

  test('other commands keep their numbers', () {
    expect(ExternalMpvLauncher.ipcArgs(['add', 'volume', 5]), [
      'add',
      'volume',
      5,
    ]);
    expect(ExternalMpvLauncher.ipcArgs(['seek', -10, 'relative']), [
      'seek',
      -10,
      'relative',
    ]);
  });
}
