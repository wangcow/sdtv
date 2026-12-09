import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sdtv/services/settings_store.dart';
import 'package:sdtv/services/sleep_watcher.dart';
import 'package:sdtv/state/session_controller.dart';
import 'package:sdtv_player/sdtv_player.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Stand-in for logind: hands out a sleep "delay" lock and can announce
/// sleep / wake.
class _FakeLogind extends DBusObject {
  _FakeLogind() : super(DBusObjectPath('/org/freedesktop/login1'));

  final inhibits = <String>[];
  final _pipes = <Pipe>[];

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    if (call.interface != 'org.freedesktop.login1.Manager' ||
        call.name != 'Inhibit') {
      return DBusMethodErrorResponse.unknownMethod();
    }
    inhibits.add(call.values.map((v) => v.asString()).join(' '));
    final pipe = await Pipe.create();
    _pipes.add(pipe);
    return DBusMethodSuccessResponse([
      DBusUnixFd(ResourceHandle.fromReadPipe(pipe.read)),
    ]);
  }

  Future<void> announce(bool sleeping) => emitSignal(
    'org.freedesktop.login1.Manager',
    'PrepareForSleep',
    [DBusBoolean(sleeping)],
  );
}

/// Records IPC commands instead of talking to mpv.
class _CommandMpv extends ExternalMpvLauncher {
  final commands = <List<Object?>>[];

  @override
  bool get isRunning => true;

  @override
  Future<bool> sendCommand(List<Object?> command) async {
    commands.add(command);
    return true;
  }
}

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 40 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

void main() {
  Process? daemon;
  String? address;

  setUpAll(() async {
    try {
      daemon = await Process.start('dbus-daemon', [
        '--session',
        '--nofork',
        '--print-address',
      ]);
      address =
          (await daemon!.stdout.transform(const SystemEncoding().decoder).first)
              .trim();
    } on ProcessException {
      address = null; // no dbus-daemon on this machine
    }
  });

  tearDownAll(() => daemon?.kill());

  DBusClient connect() => DBusClient(DBusAddress(address!));

  test(
    'holds a delay lock, lets go for sleep, takes it again on wake',
    () async {
      if (address == null) return markTestSkipped('dbus-daemon not installed');
      final server = connect();
      final logind = _FakeLogind();
      await server.requestName('org.freedesktop.login1');
      await server.registerObject(logind);

      final seen = <bool>[];
      final watcher = DBusSleepWatcher(connect: connect)
        ..onSleep = (s) async => seen.add(s);
      await _until(() => watcher.holdsLock);
      expect(logind.inhibits, ['sleep sdtv Pause video before sleep delay']);

      await logind.announce(true);
      await _until(() => !watcher.holdsLock);
      expect(seen, [true]);
      expect(watcher.holdsLock, isFalse); // sleep may go ahead

      await logind.announce(false);
      await _until(() => watcher.holdsLock);
      expect(seen, [true, false]);
      expect(logind.inhibits, hasLength(2));

      await watcher.dispose();
      await server.close();
    },
  );

  test('sleep pauses playback; waking leaves it paused', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = await SettingsStore.open();
    final mpv = _CommandMpv();
    final session = SessionController(settings: settings, externalMpv: mpv);

    await session.onSystemSleep(true);
    expect(mpv.commands, [
      ['set', 'pause', 'yes'],
    ]);
    await session.onSystemSleep(false);
    expect(mpv.commands.last, ['set', 'pause', 'yes']);
    // Nothing resumed or reloaded on its own.
    expect(mpv.commands.any((c) => c.contains('no')), isFalse);
    expect(mpv.commands.any((c) => c.contains('loadfile')), isFalse);
    session.dispose();
  });

  test('TV off without sleep (picture back on the Deck) pauses', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = await SettingsStore.open();
    final mpv = _CommandMpv();
    final session = SessionController(settings: settings, externalMpv: mpv);

    await session.onDisplayChanged(1280, 800); // undocked at launch
    await session.onDisplayChanged(1920, 1080); // docked: keeps playing
    expect(mpv.commands, isEmpty);

    await session.onDisplayChanged(1280, 800); // TV off, Deck screen on
    expect(mpv.commands, [
      ['set', 'pause', 'yes'],
    ]);

    // A desktop window made smaller doesn't pause.
    await session.onDisplayChanged(1600, 900);
    await session.onDisplayChanged(1200, 700);
    expect(mpv.commands, hasLength(1));
    session.dispose();
  });
}
